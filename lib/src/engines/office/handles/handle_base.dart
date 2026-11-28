import 'dart:async';

import 'package:meta/meta.dart';

import '../../../api/cancellation.dart';
import '../../../api/handle.dart';
import '../../../api/tiles.dart';
import '../../../errors.dart';
import '../../../format.dart';
import '../container/zip_index.dart';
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
  }) : images = ImageStore(zip: zip, limits: limits),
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

  @override
  Set<OfficeCapability> get capabilities => const {
    OfficeCapability.cancellation,
  };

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
    if (aggressive) images.trim();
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
    disposeContent();
    images.dispose();
  }

  /// Called synchronously when [close] starts (stop background work).
  @protected
  void onClosing() {}
}
