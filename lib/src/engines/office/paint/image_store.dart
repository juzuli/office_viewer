import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;

import '../../../support/isolate_runner.dart';
import '../container/zip_index.dart';
import '../fonts/font_registry.dart';
import '../limits.dart';
import '../metafile/metafile.dart';
import '../metafile/metafile_renderer.dart';
import '../model/display_list.dart';

/// A decoded image on loan from the [ImageStore]. [release] it when the tile
/// that draws it is recorded; the store disposes evicted images only once no
/// lease is outstanding.
class ImageLease {
  ImageLease._(this._entry, this._store);

  final _Entry _entry;
  final ImageStore _store;
  bool _released = false;

  /// The decoded image, or null for a placeholder (TIFF, PICT, corrupt or
  /// over-budget images): draw a grey box instead.
  ui.Image? get image => _entry.image;

  void release() {
    if (_released) return;
    _released = true;
    _store._unpin(_entry);
  }
}

class _Entry {
  _Entry(this.image, this.bytes, this.decodeWidth);

  ui.Image? image;
  final int bytes;

  /// The target width this entry was decoded for (the source width when it
  /// was not downscaled).
  final int decodeWidth;
  int pins = 0;
  bool evicted = false;

  void disposeImage() {
    image?.dispose();
    image = null;
  }
}

/// Decoded images of **one open document** (so equal part paths in two
/// documents never collide): bytes are read lazily from the zip, decoded at
/// the size a tile needs through `ImageDescriptor` (never larger than the
/// source), bounded by `ResourceLimits.imageCacheBytes` with an LRU, and
/// disposed on [dispose].
///
/// EMF and WMF pictures (also gzip-compressed `.emz` / `.wmz`) are parsed in
/// pure Dart and rendered at the bucketed target width (see
/// `metafile/metafile_renderer.dart`); the parsed model is cached so zooming
/// re-renders without re-parsing. TIFF and PICT (which Flutter cannot
/// decode) and corrupt images are placeholders ([ImageLease.image] is null).
class ImageStore {
  /// [useImageDescriptor] picks the decode path: `ImageDescriptor.encoded`
  /// (reads the source size without decoding) or `instantiateImageCodec`.
  /// It defaults to the codec path on the web, where `ImageDescriptor.encoded`
  /// cannot report `width`/`height` (the getters throw `UnsupportedError`).
  /// [fonts] resolves the typefaces metafile text names.
  ImageStore({
    required ZipIndex zip,
    ResourceLimits? limits,
    bool? useImageDescriptor,
    FontRegistry? fonts,
  }) : _zip = zip,
       limits = limits ?? zip.limits,
       _useDescriptor = useImageDescriptor ?? !kIsWeb,
       _fonts = fonts ?? FontRegistry.instance;

  final ZipIndex _zip;
  final ResourceLimits limits;
  final bool _useDescriptor;
  final FontRegistry _fonts;

  // path -> entries, most recent last (insertion order == recency).
  final LinkedHashMap<String, _Entry> _entries = LinkedHashMap();
  final Map<String, Future<_Entry>> _inFlight = {};
  final Set<String> _placeholders = {};
  int _used = 0;
  bool _disposed = false;

  // Parsed metafiles by path, most recent last.
  final LinkedHashMap<String, Metafile> _metafiles = LinkedHashMap();
  int _metafileBytes = 0;

  /// Largest raw compressed entry inflated on the UI isolate; bigger ones go
  /// to a worker so a large photo never stalls a frame.
  static const int _inlineInflateLimit = 96 * 1024;

  /// Largest metafile parsed on the UI isolate; bigger ones are parsed on a
  /// worker (inline on the web, which has no isolates).
  static const int _inlineMetafileLimit = 128 * 1024;

  /// Parsed metafile models kept (count and approximate bytes).
  static const int _metafileCacheEntries = 8;
  static const int _metafileCacheBytes = 32 * 1024 * 1024;

  /// Decoded bytes currently held.
  int get usedBytes => _used;

  /// Decoded images currently cached (diagnostics and tests).
  int get cachedCount => _entries.length;

  /// How many images were ever decoded (tests: "decoded once"); a metafile
  /// render counts as a decode.
  int decodeCount = 0;

  /// How many metafiles were parsed (tests: "parsed once").
  int metafileParseCount = 0;

  bool get isDisposed => _disposed;

  /// Whether [path] is a format nothing here can decode (TIFF, PICT): a
  /// placeholder.
  static bool isUnsupportedFormat(String path, [Uint8List? head]) {
    final p = path.toLowerCase();
    if (p.endsWith('.tif') ||
        p.endsWith('.tiff') ||
        p.endsWith('.pict') ||
        p.endsWith('.pct')) {
      return true;
    }
    if (head != null && head.length >= 4) {
      // TIFF magic, little-endian "II*\0" or big-endian "MM\0*".
      if ((head[0] == 0x49 &&
              head[1] == 0x49 &&
              head[2] == 0x2A &&
              head[3] == 0) ||
          (head[0] == 0x4D &&
              head[1] == 0x4D &&
              head[2] == 0 &&
              head[3] == 0x2A)) {
        return true;
      }
    }
    return false;
  }

  /// Whether [path] (or the bytes [head]) is an EMF / WMF picture, plain or
  /// gzip-compressed (`.emz` / `.wmz`).
  static bool isMetafile(String path, [Uint8List? head]) {
    final p = path.toLowerCase();
    if (p.endsWith('.emf') ||
        p.endsWith('.wmf') ||
        p.endsWith('.emz') ||
        p.endsWith('.wmz')) {
      return true;
    }
    return head != null && sniffMetafile(head) != null;
  }

  /// Resolves [ref] decoded for a destination about [targetWidthPx] wide.
  ///
  /// A cached decode that is at least that wide is reused; otherwise the
  /// image is decoded again at the (power-of-two bucketed) size.
  Future<ImageLease> resolve(ImageRef ref, int targetWidthPx) async {
    if (_disposed) return ImageLease._(_Entry(null, 0, 0)..pins = 1, this);
    final path = ref.path;
    if (_placeholders.contains(path)) {
      return ImageLease._(_Entry(null, 0, 0)..pins = 1, this);
    }
    final want = _bucket(targetWidthPx);
    final cached = _entries[path];
    if (cached != null &&
        (cached.decodeWidth >= want || cached.decodeWidth == 0)) {
      _entries.remove(path);
      _entries[path] = cached;
      cached.pins++;
      return ImageLease._(cached, this);
    }
    final key = '$path@$want';
    final pending = _inFlight[key] ??= _decode(path, want).whenComplete(() {
      _inFlight.remove(key);
    });
    final entry = await pending;
    if (entry.image == null) {
      return ImageLease._(entry..pins = 1, this);
    }
    entry.pins++;
    return ImageLease._(entry, this);
  }

  static int _bucket(int px) {
    final clamped = px.clamp(16, 8192);
    return 1 << (math.log(clamped - 1) / math.ln2).floor() + 1;
  }

  Future<_Entry> _decode(String path, int width) async {
    final parsed = _metafiles[path];
    if (parsed != null) {
      _metafiles.remove(path);
      _metafiles[path] = parsed;
      return _renderMetafile(path, parsed, width);
    }
    final Uint8List data;
    try {
      final raw = _zip.rawEntry(path);
      if (raw == null) {
        _placeholders.add(path);
        return _Entry(null, 0, 0);
      }
      final (info, slice) = raw;
      if (info.method == 8 && info.compressedSize > _inlineInflateLimit) {
        final copy = Uint8List.fromList(slice);
        final lim = limits;
        data = await runOffUiIsolate(
          () => ZipIndex.decodeEntry(info, copy, lim),
        );
      } else {
        data = ZipIndex.decodeEntry(info, slice, limits);
      }
    } catch (_) {
      _placeholders.add(path);
      return _Entry(null, 0, 0);
    }
    if (_disposed) return _Entry(null, 0, 0);
    if (isMetafile(path, data)) return _decodeMetafile(path, data, width);
    if (isUnsupportedFormat(path, data)) {
      _placeholders.add(path);
      return _Entry(null, 0, 0);
    }

    if (!_useDescriptor) return _decodeWithCodec(path, data, width);

    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(data);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final int srcW;
      final int srcH;
      try {
        srcW = descriptor.width;
        srcH = descriptor.height;
      } on UnsupportedError {
        // A platform whose descriptor cannot report the size: decode with a
        // codec instead of failing to a placeholder.
        return await _decodeWithCodec(path, data, width);
      }
      // Never upscale; fit the decoded size in the whole cache budget.
      var w = math.min(width, srcW);
      var h = (srcH * w / math.max(1, srcW)).ceil();
      while (w * h * 4 > limits.imageCacheBytes && w > 1) {
        w = (w * 0.7).floor();
        h = (srcH * w / math.max(1, srcW)).ceil();
      }
      codec = await descriptor.instantiateCodec(
        targetWidth: w < srcW ? w : null,
      );
      final frame = await codec.getNextFrame();
      decodeCount++;
      final image = frame.image;
      if (_disposed) {
        image.dispose();
        return _Entry(null, 0, 0);
      }
      // A full-resolution decode satisfies every later request.
      final entry = _Entry(
        image,
        image.width * image.height * 4,
        w >= srcW ? 1 << 30 : w,
      );
      _store(path, entry);
      return entry;
    } catch (_) {
      _placeholders.add(path);
      return _Entry(null, 0, 0);
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  /// Decodes without reading the source size first (the web path): decode at
  /// [width] without upscaling, then shrink until it fits the cache budget.
  Future<_Entry> _decodeWithCodec(
    String path,
    Uint8List data,
    int width,
  ) async {
    var target = width;
    try {
      while (true) {
        final codec = await ui.instantiateImageCodec(
          data,
          targetWidth: target,
          allowUpscaling: false,
        );
        final ui.FrameInfo frame;
        try {
          frame = await codec.getNextFrame();
        } finally {
          codec.dispose();
        }
        decodeCount++;
        final image = frame.image;
        final bytes = image.width * image.height * 4;
        if (bytes > limits.imageCacheBytes && image.width > 1) {
          // Over budget: retry smaller than what came back.
          target = math.max(1, (image.width * 0.7).floor());
          image.dispose();
          continue;
        }
        if (_disposed) {
          image.dispose();
          return _Entry(null, 0, 0);
        }
        // Narrower than asked means the source itself was narrower (no
        // upscaling), i.e. full resolution, which satisfies every request.
        final entry = _Entry(
          image,
          bytes,
          image.width < target ? 1 << 30 : target,
        );
        _store(path, entry);
        return entry;
      }
    } catch (_) {
      _placeholders.add(path);
      return _Entry(null, 0, 0);
    }
  }

  /// Parses an EMF / WMF (on a worker when it is large), caches the model
  /// and renders it.
  Future<_Entry> _decodeMetafile(String path, Uint8List data, int width) async {
    final p = path.toLowerCase();
    final gzip = p.endsWith('.emz') || p.endsWith('.wmz') || isGzip(data);
    final lim = limits;
    Metafile? mf;
    try {
      if (data.length > _inlineMetafileLimit) {
        final copy = Uint8List.fromList(data);
        mf = await runOffUiIsolate(
          () => readMetafile(copy, limits: lim, gzip: gzip),
        );
      } else {
        mf = readMetafile(data, limits: lim, gzip: gzip);
      }
    } catch (_) {
      mf = null;
    }
    metafileParseCount++;
    if (_disposed) return _Entry(null, 0, 0);
    if (mf == null) {
      _placeholders.add(path);
      return _Entry(null, 0, 0);
    }
    _rememberMetafile(path, mf);
    return _renderMetafile(path, mf, width);
  }

  void _rememberMetafile(String path, Metafile mf) {
    final old = _metafiles.remove(path);
    if (old != null) _metafileBytes -= old.byteSize;
    _metafiles[path] = mf;
    _metafileBytes += mf.byteSize;
    while (_metafiles.length > 1 &&
        (_metafiles.length > _metafileCacheEntries ||
            _metafileBytes > _metafileCacheBytes)) {
      final key = _metafiles.keys.first;
      _metafileBytes -= _metafiles.remove(key)!.byteSize;
    }
  }

  /// Renders [mf] [want] pixels wide (capped at [maxMetafileRenderSide] and
  /// shrunk until it fits the cache budget), height from its aspect.
  Future<_Entry> _renderMetafile(String path, Metafile mf, int want) async {
    final aspect = mf.aspect;
    var w = math.min(want, maxMetafileRenderSide);
    var h = math.max(1, (w * aspect).round());
    if (h > maxMetafileRenderSide) {
      h = maxMetafileRenderSide;
      w = math.max(1, (h / aspect).round());
    }
    while (w * h * 4 > limits.imageCacheBytes && w > 1) {
      w = (w * 0.7).floor();
      h = math.max(1, (w * aspect).round());
    }
    final image = await renderMetafile(mf, width: w, height: h, fonts: _fonts);
    decodeCount++;
    if (image == null) {
      _placeholders.add(path);
      return _Entry(null, 0, 0);
    }
    if (_disposed) {
      image.dispose();
      return _Entry(null, 0, 0);
    }
    // A vector picture renders sharper when asked wider, so the entry keeps
    // the width it was rendered at. A render capped below the request (size
    // cap or budget) cannot get sharper and satisfies every request.
    final entry = _Entry(
      image,
      image.width * image.height * 4,
      w < want ? 1 << 30 : w,
    );
    _store(path, entry);
    return entry;
  }

  void _store(String path, _Entry entry) {
    final old = _entries.remove(path);
    if (old != null) _retire(old);
    _entries[path] = entry;
    _used += entry.bytes;
    // Evict least recently used, but never the entry just stored.
    while (_used > limits.imageCacheBytes && _entries.length > 1) {
      final key = _entries.keys.first;
      if (key == path) break;
      _retire(_entries.remove(key)!);
    }
  }

  void _retire(_Entry e) {
    _used -= e.bytes;
    e.evicted = true;
    if (e.pins <= 0) e.disposeImage();
  }

  void _unpin(_Entry e) {
    e.pins--;
    if (e.evicted && e.pins <= 0) e.disposeImage();
  }

  /// Drops decoded images no lease holds and the parsed metafiles (memory
  /// pressure).
  void trim() {
    _metafiles.clear();
    _metafileBytes = 0;
    for (final path in _entries.keys.toList()) {
      final e = _entries[path]!;
      if (e.pins <= 0) {
        _entries.remove(path);
        _retire(e);
      }
    }
  }

  /// Disposes everything. Images a render still holds are disposed when its
  /// lease is released.
  void dispose() {
    _disposed = true;
    for (final e in _entries.values) {
      e.evicted = true;
      if (e.pins <= 0) e.disposeImage();
    }
    _entries.clear();
    _used = 0;
    _metafiles.clear();
    _metafileBytes = 0;
  }
}
