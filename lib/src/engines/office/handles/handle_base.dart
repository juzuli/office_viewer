import 'dart:async';

import 'package:meta/meta.dart';

import '../../../api/cancellation.dart';
import '../../../api/handle.dart';
import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/text.dart';
import '../../../api/tiles.dart';
import '../../../errors.dart';
import '../../../format.dart';
import '../../../support/lru.dart';
import '../container/zip_index.dart';
import '../extract/link_targets.dart';
import '../extract/text_extractor.dart';
import '../fonts/font_registry.dart';
import '../limits.dart';
import '../paint/image_store.dart';
import '../paint/prepared_part_cache.dart';
import '../paint/tile_renderer.dart';

/// Shared base of the Office handles (DOCX, PPTX, XLSX): the per-document
/// [ImageStore], the [PreparedPartCache], the [TileRenderer] (at most two
/// renders at once), render tracking and a close that waits for renders in
/// flight before disposing native objects.
abstract class OfficeSuiteHandle extends OfficeDocumentHandle {
  OfficeSuiteHandle({
    required this.format,
    required this.zip,
    required this.limits,
    required this.fonts,
    this.warnings = const [],
    TileRenderer? renderer,
  }) : images = ImageStore(zip: zip, limits: limits, fonts: fonts),
       preparedParts = PreparedPartCache(
         maxBytes: limits.displayListCacheBytes,
       ),
       renderer = renderer ?? TileRenderer(maxConcurrent: 2);

  @override
  final OfficeFormat format;

  final ZipIndex zip;
  final ResourceLimits limits;

  /// Non-fatal findings from reading the document (skipped features, a CSV
  /// cut at the cell limit, ...). Plain text for logs or a host's UI.
  final List<String> warnings;
  final FontRegistry fonts;

  /// Decoded images of this document only.
  final ImageStore images;

  /// Native Path/Paragraph state of recently used parts.
  final PreparedPartCache preparedParts;

  final TileRenderer renderer;

  final Set<Future<void>> _inFlight = {};
  bool _closed = false;

  // Extracted text and links of recent parts (extraction lays out every text
  // block, so a search over a long document must not redo it per query).
  final ByteBudgetLru<int, ExtractedPart> _extractCache = ByteBudgetLru(
    maxBytes: 16 * 1024 * 1024,
  );
  final Map<int, Future<ExtractedPart?>> _extracting = {};

  @override
  Set<OfficeCapability> get capabilities => const {
    OfficeCapability.cancellation,
    OfficeCapability.text,
    OfficeCapability.links,
    OfficeCapability.outline,
  };

  /// Extracts the text and raw links of part [index]; implemented per
  /// format. Called at most once at a time per part.
  @protected
  Future<ExtractedPart?> extractPart(int index);

  /// Turns a raw link string of part [index] into a target. The default
  /// understands URLs, `#name` and `#slide:N`.
  @protected
  LinkTarget? resolveLink(String raw, int index) => linkTargetFromRaw(raw);

  /// Drops the cached extraction of [index] (its content changed).
  @protected
  void invalidateExtracted(int index) => _extractCache.remove(index);

  Future<ExtractedPart?> _extractedFor(int index) {
    if (_closed || index < 0 || index >= parts.length) {
      return Future.value(null);
    }
    final hit = _extractCache.get(index);
    if (hit != null) return Future.value(hit);
    return _extracting[index] ??= () async {
      try {
        final out = await extractPart(index);
        if (out != null && !_closed) {
          _extractCache.put(index, out, out.byteSize);
        }
        return out;
      } finally {
        _extracting.remove(index);
      }
    }();
  }

  @override
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async {
    cancel?.throwIfCancelled();
    final out = await _extractedFor(part);
    cancel?.throwIfCancelled();
    return out?.text;
  }

  @override
  Future<List<PartLink>> loadLinks(int part) async {
    final out = await _extractedFor(part);
    if (out == null) return const [];
    final links = <PartLink>[];
    for (final raw in out.links) {
      final target = resolveLink(raw.target, part);
      if (target == null || raw.rects.isEmpty) continue;
      links.add(PartLink(partIndex: part, rects: raw.rects, target: target));
    }
    return links;
  }

  @override
  Future<List<OutlineNode>> loadOutline() async => const [];

  @override
  int get maxConcurrentRenders => renderer.maxConcurrent;

  @override
  bool get isClosed => _closed;

  /// Renders [request] as an [ImageTile]; implemented per format.
  @protected
  Future<ImageTile> renderPart(TileRequest request, CancellationToken? cancel);

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) async {
    if (_closed) {
      throw const CorruptDocumentError('Document already closed');
    }
    cancel?.throwIfCancelled();
    if (request.partIndex < 0 || request.partIndex >= parts.length) {
      throw CorruptDocumentError('Bad part index ${request.partIndex}');
    }
    final render = renderPart(request, cancel);
    // Track the render so close() can wait before disposing what it draws.
    final done = render.then<void>((_) {}, onError: (_) {});
    _inFlight.add(done);
    done.whenComplete(() => _inFlight.remove(done));
    return render;
  }

  @override
  void trimMemory({bool aggressive = false}) {
    preparedParts.clear();
    if (aggressive) {
      images.trim();
      _extractCache.clear();
    }
  }

  /// Subclasses release their own state here (after renders finished).
  @protected
  void disposeContent() {}

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    onClosing();
    if (_inFlight.isNotEmpty) {
      await Future.wait(_inFlight.toList());
    }
    preparedParts.clear();
    _extractCache.clear();
    disposeContent();
    images.dispose();
  }

  /// Called synchronously when [close] starts (stop background work).
  @protected
  void onClosing() {}
}
