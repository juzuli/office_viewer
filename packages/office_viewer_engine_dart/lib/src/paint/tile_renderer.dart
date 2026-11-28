import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:office_viewer/office_viewer.dart';

import '../model/display_list.dart';
import 'display_list_painter.dart';

class TileRenderer {
  TileRenderer({int maxImageCacheBytes = 64 * 1024 * 1024})
    : _imageCache = _BytesImageCache(maxImageCacheBytes);

  final _BytesImageCache _imageCache;

  /// Decoded images currently cached (for diagnostics and tests).
  int get cachedImageCount => _imageCache.length;

  /// Disposes every cached image. The renderer stays usable (the cache refills).
  void dispose() => _imageCache.clear();

  Future<RenderedTile> render(
    DisplayList list,
    ui.Rect region,
    double scale,
  ) async {
    final pinned = <_ImageEntry>[];
    try {
      return await _renderResolved(list, region, scale, pinned);
    } finally {
      for (final e in pinned) {
        _imageCache.unpin(e);
      }
    }
  }

  Future<RenderedTile> _renderResolved(
    DisplayList list,
    ui.Rect region,
    double scale,
    List<_ImageEntry> pinned,
  ) async {
    final resolved = await _resolveImageBytes(list, pinned);
    final s = scale.clamp(0.05, 4.0);
    final w = math.max(1, (region.width * s).ceil());
    final h = math.max(1, (region.height * s).ceil());

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    );
    canvas.scale(s);
    canvas.translate(-region.left, -region.top);
    DisplayListPainter.paint(canvas, resolved);

    final picture = recorder.endRecording();
    ui.Image? image;
    try {
      image = await picture.toImage(w, h);
      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (byteData == null) {
        return RenderedTile(rgba: _emptyRgba, width: 1, height: 1);
      }
      final straight = byteData.buffer.asUint8List();
      final premul = _straightToPremul(straight);
      return RenderedTile(rgba: premul, width: w, height: h);
    } finally {
      picture.dispose();
      image?.dispose();
    }
  }

  static Uint8List _straightToPremul(Uint8List rgba) {
    final out = Uint8List(rgba.length);
    for (var i = 0; i < rgba.length; i += 4) {
      final a = rgba[i + 3];
      if (a == 255) {
        out[i] = rgba[i];
        out[i + 1] = rgba[i + 1];
        out[i + 2] = rgba[i + 2];
        out[i + 3] = 255;
      } else if (a == 0) {
        out[i] = 0;
        out[i + 1] = 0;
        out[i + 2] = 0;
        out[i + 3] = 0;
      } else {
        final af = a / 255.0;
        out[i] = (rgba[i] * af).round().clamp(0, 255);
        out[i + 1] = (rgba[i + 1] * af).round().clamp(0, 255);
        out[i + 2] = (rgba[i + 2] * af).round().clamp(0, 255);
        out[i + 3] = a;
      }
    }
    return out;
  }

  Future<DisplayList> _resolveImageBytes(
    DisplayList list,
    List<_ImageEntry> pinned,
  ) async {
    var changed = false;
    final ops = <DisplayOp>[];
    for (final op in list.ops) {
      if (op is DrawImageBytesOp) {
        changed = true;
        final entry = await _imageCache.resolve(op.bytes);
        if (entry != null) pinned.add(entry);
        final image = entry?.image;
        if (image != null) {
          ops.add(DrawImageOp(op.rect, image, opacity: op.opacity));
        } else {
          ops.add(FillRectOp(op.rect, const ui.Color(0xFFE0E0E0)));
        }
      } else {
        ops.add(op);
      }
    }
    if (!changed) return list;
    return DisplayList(ops: ops, size: list.size);
  }

  static final Uint8List _emptyRgba = Uint8List.fromList([255, 255, 255, 255]);
}

class _ImageEntry {
  _ImageEntry(this.image) : bytes = image.width * image.height * 4;

  final ui.Image image;
  final int bytes;
  int pins = 0;
  bool evicted = false;
}

/// LRU of decoded images keyed by the *identity* of the encoded bytes (the
/// display list keeps one `Uint8List` per embedded image), bounded by decoded
/// size. Evicted images are disposed once no in-flight render still uses them.
class _BytesImageCache {
  _BytesImageCache(this.maxBytes);

  final int maxBytes;
  // Insertion order == recency order (re-inserted on every hit).
  final _entries = LinkedHashMap<Uint8List, _ImageEntry>.identity();
  int _used = 0;

  int get length => _entries.length;

  /// Returns a pinned entry (caller must [unpin]) or null if undecodable.
  Future<_ImageEntry?> resolve(Uint8List bytes) async {
    var entry = _entries.remove(bytes);
    if (entry == null) {
      final image = await _decode(bytes);
      if (image == null) return null;
      // A concurrent render may have decoded the same bytes meanwhile.
      entry = _entries.remove(bytes);
      if (entry != null) {
        image.dispose();
      } else {
        entry = _ImageEntry(image);
        _used += entry.bytes;
      }
    }
    entry.pins++;
    _entries[bytes] = entry;
    _evict(keep: entry);
    return entry;
  }

  Future<ui.Image?> _decode(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } catch (_) {
      return null;
    }
  }

  void unpin(_ImageEntry entry) {
    entry.pins--;
    if (entry.evicted && entry.pins <= 0) entry.image.dispose();
  }

  void _evict({required _ImageEntry keep}) {
    while (_used > maxBytes && _entries.length > 1) {
      final key = _entries.keys.first;
      final e = _entries[key]!;
      if (identical(e, keep)) break;
      _entries.remove(key);
      _used -= e.bytes;
      e.evicted = true;
      if (e.pins <= 0) e.image.dispose();
    }
  }

  void clear() {
    for (final e in _entries.values) {
      e.evicted = true;
      if (e.pins <= 0) e.image.dispose();
    }
    _entries.clear();
    _used = 0;
  }
}
