import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import '../api/cancellation.dart';
import '../api/engine.dart';
import '../api/handle.dart';
import '../api/links.dart';
import '../api/open_options.dart';
import '../api/outline.dart';
import '../api/parts.dart';
import '../api/text.dart';
import '../api/tiles.dart';
import '../errors.dart';
import '../format.dart';
import '../source.dart';

/// In-memory engine for host tests and for developing UI before a real engine
/// exists. Renders a visible grid so tile placement can be checked and can be
/// configured to exercise every engine behaviour the viewer reacts to.
class FakeOfficeEngine extends OfficeEngine {
  FakeOfficeEngine({
    this.engineId = 'fake',
    Set<OfficeFormat>? formats,
    this.partCount = 3,
    this.kind = PartKind.page,
    this.partSize = const Size(612, 792),
    this.partSizes = const [],
    this.partKinds = const [],
    this.partTexts = const [],
    this.links = const {},
    this.outline = const [],
    this.canCopyText = true,
    this.progressiveInitialParts,
    this.maxConcurrentRenders = 2,
    this.openDelay = Duration.zero,
    this.tileDelay = Duration.zero,
    this.requiredPassword,
    this.openError,
    this.tileError,
    this.tileFailuresPerRequest = 0,
    this.stickyRows = 0,
    this.stickyCols = 0,
  }) : formats =
           formats ??
           {
             for (final f in OfficeFormat.values)
               if (f != OfficeFormat.unknown) f,
           };

  final String engineId;

  @override
  final Set<OfficeFormat> formats;

  /// Number of parts. With [progressiveInitialParts] the handle starts with
  /// that many and grows to this count through [FakeDocumentHandle.appendParts].
  final int partCount;

  final PartKind kind;

  /// The size of every part; [partSizes] overrides it per part index.
  final Size partSize;
  final List<Size> partSizes;

  /// Per-part kinds, overriding [kind] (parts beyond its length use [kind]).
  final List<PartKind> partKinds;

  /// The text of each part (one entry per part). Enables the `text`
  /// capability, search and selection. `\n` starts a new line/paragraph.
  final List<String> partTexts;

  /// Links per part index. Enables the `links` capability.
  final Map<int, List<PartLink>> links;

  /// The outline. Enables the `outline` capability.
  final List<OutlineNode> outline;

  /// What the handles report as `canCopyText` (false simulates a PDF with the
  /// no-copy permission).
  final bool canCopyText;

  /// Start with this many parts and report `partsFinal == false` until
  /// [FakeDocumentHandle.appendParts] is called with `isFinal: true`.
  final int? progressiveInitialParts;

  final int maxConcurrentRenders;

  /// How long `open` takes (cancellable through `OpenOptions.cancel`).
  final Duration openDelay;

  /// How long each `renderTile` takes.
  final Duration tileDelay;

  /// When set, `open` requires exactly this password: none given throws
  /// [PasswordRequiredError], a different one [IncorrectPasswordError].
  final String? requiredPassword;

  /// Thrown by `open` when non-null (any object: use a non-[OfficeError] to
  /// test unexpected failures).
  final Object? openError;

  /// Thrown by `renderTile` when non-null.
  final Object? tileError;

  /// The first N `renderTile` calls for each distinct request throw.
  final int tileFailuresPerRequest;

  /// [PartInfo.stickyRows] / [PartInfo.stickyCols] of every sheet part.
  final double stickyRows;
  final double stickyCols;

  @override
  String get id => engineId;

  final List<TileRequest> _requestLog = [];
  final List<String?> _passwordAttempts = [];
  final List<FakeDocumentHandle> _handles = [];
  int _openCount = 0;

  /// Every [TileRequest] passed to `renderTile` on handles opened by this
  /// engine, in call order. Useful for asserting which tiles a view asks for.
  List<TileRequest> get requestLog => List.unmodifiable(_requestLog);

  /// Clears [requestLog].
  void clearRequestLog() => _requestLog.clear();

  /// The password passed to each `open` call (null when none), in order.
  List<String?> get passwordAttempts => List.unmodifiable(_passwordAttempts);

  /// How many times `open` was called (including failed and cancelled ones).
  int get openCount => _openCount;

  /// Handles successfully opened by this engine, in order.
  List<FakeDocumentHandle> get handles => List.unmodifiable(_handles);

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    _openCount++;
    _passwordAttempts.add(options.password);
    if (openDelay > Duration.zero) {
      await Future.any([
        Future<void>.delayed(openDelay),
        options.cancel.whenCancelled,
      ]);
    }
    options.cancel.throwIfCancelled();
    final error = openError;
    if (error != null) throw error;
    final required = requiredPassword;
    if (required != null) {
      if (options.password == null) throw const PasswordRequiredError();
      if (options.password != required) throw const IncorrectPasswordError();
    }
    var format = switch (source) {
      BytesSource(:final bytes) => FormatDetection.detect(
        head: bytes,
        fileName: source.fileName,
        mimeType: source.mimeType,
      ).format,
      FileSource() => OfficeFormat.fromName(source.fileName),
    };
    if (format == OfficeFormat.unknown) {
      format = OfficeFormat.fromMimeType(source.mimeType);
    }
    if (!formats.contains(format) && formats.length == 1) {
      // A single-format fake takes whatever it is routed, whatever the name.
      format = formats.single;
    }
    if (format == OfficeFormat.unknown || !formats.contains(format)) {
      throw const UnsupportedFormatError('Unknown file type.');
    }
    final handle = FakeDocumentHandle._(this, format);
    _handles.add(handle);
    return handle;
  }

  PartKind _kindOf(int i) => i < partKinds.length ? partKinds[i] : kind;

  PartInfo _part(int i) {
    final k = _kindOf(i);
    return PartInfo(
      index: i,
      kind: k,
      name: k == PartKind.sheet ? 'Sheet${i + 1}' : null,
      size: i < partSizes.length ? partSizes[i] : partSize,
      stickyRows: k == PartKind.sheet ? stickyRows : 0,
      stickyCols: k == PartKind.sheet ? stickyCols : 0,
    );
  }
}

/// The handle [FakeOfficeEngine] opens. Its parts can be grown with
/// [appendParts] to simulate progressive documents.
class FakeDocumentHandle extends OfficeDocumentHandle {
  FakeDocumentHandle._(this._engine, this.format) {
    final initial = _engine.progressiveInitialParts;
    final count = initial ?? _engine.partCount;
    _parts = [for (var i = 0; i < count; i++) _engine._part(i)];
    _final = initial == null;
  }

  final FakeOfficeEngine _engine;

  @override
  final OfficeFormat format;

  late List<PartInfo> _parts;
  late bool _final;
  bool _closed = false;
  int _closeCalls = 0;
  final StreamController<PartsUpdate> _updates = StreamController.broadcast();
  final Map<TileRequest, int> _attempts = {};

  /// How many times [close] was called.
  int get closeCalls => _closeCalls;

  @override
  Set<OfficeCapability> get capabilities => {
    OfficeCapability.cancellation,
    OfficeCapability.renderPriority,
    if (_engine.partTexts.isNotEmpty) OfficeCapability.text,
    if (_engine.links.isNotEmpty) OfficeCapability.links,
    if (_engine.outline.isNotEmpty) OfficeCapability.outline,
    if (_engine.progressiveInitialParts != null)
      OfficeCapability.progressiveParts,
  };

  @override
  bool get canCopyText => _engine.canCopyText;

  @override
  List<PartInfo> get parts => List.unmodifiable(_parts);

  @override
  bool get partsFinal => _final;

  @override
  int? get estimatedPartCount => _final ? null : _engine.partCount;

  @override
  Stream<PartsUpdate> get partsUpdates => _updates.stream;

  @override
  int get maxConcurrentRenders => _engine.maxConcurrentRenders;

  /// Appends [count] parts (up to the engine's `partCount`) and publishes a
  /// [PartsUpdate]. With [isFinal] no more updates follow.
  void appendParts(int count, {bool isFinal = false}) {
    final from = _parts.length;
    final to = (from + count).clamp(from, _engine.partCount);
    _parts = [..._parts, for (var i = from; i < to; i++) _engine._part(i)];
    _final = isFinal;
    if (!_updates.isClosed) {
      _updates.add(
        PartsUpdate(
          parts: parts,
          isFinal: _final,
          changed: {for (var i = from; i < to; i++) i},
        ),
      );
    }
  }

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) async {
    _engine._requestLog.add(request);
    if (_engine.tileDelay > Duration.zero) {
      await Future.any([
        Future<void>.delayed(_engine.tileDelay),
        ?cancel?.whenCancelled,
      ]);
    }
    cancel?.throwIfCancelled();
    final error = _engine.tileError;
    if (error != null) throw error;
    final n = _attempts.update(request, (v) => v + 1, ifAbsent: () => 1);
    if (n <= _engine.tileFailuresPerRequest) {
      throw StateError('fake tile failure #$n');
    }
    final w = (request.region.width * request.scale).round().clamp(1, 4096);
    final h = (request.region.height * request.scale).round().clamp(1, 4096);
    final data = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final edge = x == 0 || y == 0;
        final o = (y * w + x) * 4;
        final v = edge ? 160 : 255;
        data[o] = v;
        data[o + 1] = v;
        data[o + 2] = v;
        data[o + 3] = 255;
      }
    }
    return PixelTile(pixels: data, width: w, height: h);
  }

  @override
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async {
    final texts = _engine.partTexts;
    if (texts.isEmpty) return null;
    cancel?.throwIfCancelled();
    if (part < 0 || part >= texts.length) return PartText.empty(part);
    return _layoutText(part, texts[part]);
  }

  /// One fragment per `\n`-separated line: 6 pt per character, 14 pt lines,
  /// starting at (36, 36).
  PartText _layoutText(int part, String text) {
    final fragments = <TextFragment>[];
    var offset = 0;
    var line = 0;
    for (final l in text.split('\n')) {
      if (l.isNotEmpty) {
        fragments.add(
          TextFragment(
            start: offset,
            end: offset + l.length,
            bounds: Rect.fromLTWH(36, 36.0 + line * 14, l.length * 6.0, 14),
            paragraph: line,
          ),
        );
      }
      offset += l.length + 1;
      line++;
    }
    return PartText(partIndex: part, text: text, fragments: fragments);
  }

  @override
  Future<List<PartLink>> loadLinks(int part) async =>
      _engine.links[part] ?? const [];

  @override
  Future<List<OutlineNode>> loadOutline() async => _engine.outline;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> close() async {
    _closeCalls++;
    if (_closed) return;
    _closed = true;
    await _updates.close();
  }
}
