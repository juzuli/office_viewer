// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../api/cancellation.dart';
import '../../api/handle.dart';
import '../../api/links.dart';
import '../../api/outline.dart';
import '../../api/parts.dart';
import '../../api/text.dart';
import '../../api/tiles.dart';
import '../../errors.dart';
import '../../format.dart';
import '../../viewer_limits.dart';
import 'backend/pdf_backend.dart';
import 'pdf_structure.dart';
import 'render_scheduler.dart';

/// Source of request ids: unique per process, so unique per backend.
int _nextRequestId = 1;

/// Longest side of one rendered tile in device pixels. Larger requests are
/// rendered at a lower scale so the tile stays this size.
const int pdfMaxTilePixels = 2048;

/// How many times an out-of-memory tile is retried at half the scale.
const int _oomRetries = 2;

/// An opened PDF: pages drawn by the OS renderer behind a [PdfRenderBackend],
/// structure (text, links, outline) from an optional [PdfStructure].
///
/// Tiles are queued per document by [TilePriority] and handed to the native
/// side only when a render slot is free, so a request that is cancelled while
/// it waits costs nothing.
class PdfDocumentHandle extends OfficeDocumentHandle {
  PdfDocumentHandle({
    required PdfRenderBackend backend,
    required int docId,
    required List<PartInfo> parts,
    required int maxConcurrentRenders,
    PdfStructure? structure,
    List<bool>? structurePages,
  }) : _backend = backend,
       _docId = docId,
       _structure = structure,
       _structurePages = structurePages,
       _maxConcurrentRenders = maxConcurrentRenders,
       parts = List.unmodifiable(parts),
       _scheduler = RenderScheduler(maxConcurrent: maxConcurrentRenders);

  final PdfRenderBackend _backend;
  final int _docId;
  final PdfStructure? _structure;

  /// Per page: whether the Dart structure matches the renderer's page (same
  /// index and size). Null: every page matches (or there is no structure).
  final List<bool>? _structurePages;
  final int _maxConcurrentRenders;
  final RenderScheduler _scheduler;

  bool _closed = false;
  Future<void>? _closing;

  @override
  OfficeFormat get format => OfficeFormat.pdf;

  @override
  final List<PartInfo> parts;

  @override
  Set<OfficeCapability> get capabilities => {
    OfficeCapability.cancellation,
    OfficeCapability.renderPriority,
    ...?_structure?.capabilities,
  };

  @override
  int get maxConcurrentRenders => _maxConcurrentRenders;

  /// False when the PDF's permission bits forbid copying text. Text is still
  /// extracted (search and highlighting work); the copy action of the viewer
  /// must honour this flag. True for documents without restrictions and for
  /// render-only documents (there is no text to copy then).
  @override
  bool get canCopyText => _structure?.canCopyText ?? true;

  /// Whether the Dart layer provides `text`, `links` and `outline` for this
  /// document. False means render-only (the Dart parse failed or is absent).
  bool get hasStructure => _structure != null;

  bool _matches(int part) {
    final pages = _structurePages;
    if (pages == null) return part >= 0;
    return part >= 0 && part < pages.length && pages[part];
  }

  /// Drops targets that point at pages the renderer does not have.
  LinkTarget? _checkedTarget(LinkTarget? t) {
    if (t is PartTarget && (t.part < 0 || t.part >= parts.length)) return null;
    return t;
  }

  @override
  bool get isClosed => _closed;

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    // A late request after close (view disposed, document replaced) is not an
    // error: answer with an invisible tile.
    if (_closed) return _transparentTile();
    final index = request.partIndex;
    if (index < 0 || index >= parts.length) {
      throw CorruptDocumentError('Bad page index $index');
    }

    final region = clipTileRegionToPart(request.region, parts[index].size);
    if (region.isEmpty || !request.scale.isFinite || request.scale <= 0) {
      return _transparentTile();
    }
    // Never ask for more pixels than a tile may hold: render sharper only up
    // to the cap, the caller sizes the tile by its own width and height.
    final scale = math.min(
      request.scale,
      pdfMaxTilePixels / math.max(region.width, region.height),
    );
    final requestId = _nextRequestId++;

    try {
      return await _scheduler.submit<RenderedTile>(
        rank: RenderScheduler.rankOf(
          request.priority,
          background: request.background,
        ),
        cancel: cancel,
        abortRunning: () => unawaited(_cancelNative(requestId)),
        task: () => _render(index, region, scale, requestId, cancel),
      );
    } on _DocumentClosed {
      return _transparentTile();
    }
  }

  Future<RenderedTile> _render(
    int page,
    ui.Rect region,
    double scale,
    int requestId,
    CancellationToken? cancel,
  ) async {
    var attempt = 0;
    while (true) {
      if (_closed) throw const _DocumentClosed();
      if (cancel?.isCancelled ?? false) {
        throw const OperationCancelledException();
      }
      try {
        return await _backend.renderTile(
          docId: _docId,
          page: page,
          region: region,
          scale: scale,
          requestId: requestId,
        );
      } on PdfBackendException catch (e) {
        switch (e.code) {
          case PdfBackendErrorCode.closed:
            throw const _DocumentClosed();
          case PdfBackendErrorCode.cancelled:
            if (_closed) throw const _DocumentClosed();
            throw const OperationCancelledException();
          case PdfBackendErrorCode.outOfMemory:
            if (attempt++ >= _oomRetries) {
              throw ResourceLimitError(
                'Not enough memory to render a PDF tile.',
                limit: 'tileMemory',
                cause: e,
              );
            }
            // Lower level of detail: half the pixels per side, after
            // dropping the backend's pooled bitmaps.
            scale /= 2;
            try {
              await _backend.trimMemory();
            } catch (_) {
              // Best effort.
            }
          case PdfBackendErrorCode.badArgument:
            throw CorruptDocumentError(
              'PDF tile request rejected: ${e.message}',
              cause: e,
            );
          default:
            throw CorruptDocumentError(
              'PDF tile render failed: ${e.message}',
              cause: e,
            );
        }
      }
    }
  }

  Future<void> _cancelNative(int requestId) async {
    try {
      await _backend.cancel(requestId);
    } catch (_) {
      // The request may already have finished.
    }
  }

  @override
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async {
    final s = _structure;
    if (s == null || _closed || !_matches(part)) return null;
    return s.loadText(part, cancel: cancel);
  }

  @override
  Future<List<PartLink>> loadLinks(int part) async {
    final s = _structure;
    if (s == null || _closed || !_matches(part)) return const [];
    final links = await s.loadLinks(part);
    return [
      for (final l in links)
        if (_checkedTarget(l.target) != null) l,
    ];
  }

  @override
  Future<List<OutlineNode>> loadOutline() async {
    final s = _structure;
    if (s == null || _closed) return const [];
    return _checkedOutline(await s.loadOutline());
  }

  List<OutlineNode> _checkedOutline(List<OutlineNode> nodes) {
    return [
      for (final n in nodes)
        OutlineNode(
          title: n.title,
          target: _checkedTarget(n.target),
          children: _checkedOutline(n.children),
        ),
    ];
  }

  @override
  Future<PartTarget?> resolveNamedTarget(String name) async {
    final s = _structure;
    if (s == null || _closed) return null;
    final t = await s.resolveNamedTarget(name);
    return _checkedTarget(t) as PartTarget?;
  }

  @override
  void trimMemory({bool aggressive = false}) {
    if (_closed) return;
    _structure?.trimMemory(aggressive: aggressive);
    unawaited(
      _backend.trimMemory().catchError((Object e) {
        debugPrint('PdfDocumentHandle: trimMemory failed: $e');
      }),
    );
  }

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    // Waiting requests get a benign tile; running ones fail with `closed`
    // from the backend and are answered the same way.
    _scheduler.drain(const _DocumentClosed());
    try {
      await _backend.closeDocument(_docId);
    } catch (e) {
      debugPrint('PdfDocumentHandle: closeDocument failed: $e');
    }
    try {
      await _structure?.dispose();
    } catch (e) {
      debugPrint('PdfDocumentHandle: structure dispose failed: $e');
    }
  }

  static final Uint8List _emptyPixel = Uint8List(4);

  static RenderedTile _transparentTile() =>
      PixelTile(pixels: _emptyPixel, width: 1, height: 1);
}

/// Internal signal: the document was closed under a request.
final class _DocumentClosed implements Exception {
  const _DocumentClosed();
}
