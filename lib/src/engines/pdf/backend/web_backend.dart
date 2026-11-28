// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../../api/tiles.dart';
import 'pdf_backend.dart';

/// Why a pdf.js call failed. The interop layer maps pdf.js's exception names
/// (`PasswordException`, `InvalidPDFException`, ...) to one of these.
enum PdfJsFailure {
  /// `PasswordException` with `NEED_PASSWORD`.
  passwordRequired,

  /// `PasswordException` with `INCORRECT_PASSWORD`.
  incorrectPassword,

  /// `InvalidPDFException` and `FormatError`: not a PDF or damaged.
  invalidPdf,

  /// `RenderingCancelledException`.
  cancelled,

  /// The document (or its worker) was destroyed under the call.
  destroyed,

  /// A canvas or bitmap could not be allocated.
  outOfMemory,

  /// pdf.js or its worker could not be loaded (blocked or missing asset).
  unavailable,

  /// Anything else.
  other,
}

/// A failure inside the pdf.js layer.
final class PdfJsException implements Exception {
  const PdfJsException(this.failure, this.message);

  final PdfJsFailure failure;
  final String message;

  @override
  String toString() => 'PdfJsException(${failure.name}): $message';
}

/// One page's geometry: points after rotation, plus its own `/Rotate`.
final class PdfJsPageInfo {
  const PdfJsPageInfo({required this.size, required this.rotation});

  final ui.Size size;
  final int rotation;
}

/// A tile being rendered by pdf.js.
abstract interface class PdfJsRender {
  /// Completes with the finished tile (the caller owns the image) or fails with
  /// a [PdfJsException].
  Future<ui.Image> get image;

  /// Asks pdf.js to stop. [image] then fails with [PdfJsFailure.cancelled]
  /// (unless it already finished).
  void cancel();
}

/// An opened pdf.js document.
abstract interface class PdfJsDocument {
  int get pageCount;

  Future<PdfJsPageInfo> pageInfo(int index);

  /// Starts rendering [region] (part points, top-left origin, after the page
  /// rotation) of page [index] at [scale] device pixels per point, into
  /// `ceil(region.width * scale)` by `ceil(region.height * scale)` pixels.
  PdfJsRender render(int index, ui.Rect region, double scale);

  /// Drops cached page resources.
  Future<void> trim();

  /// Releases the document and its worker. Running renders fail with
  /// [PdfJsFailure.destroyed].
  Future<void> destroy();
}

/// What the web backend needs from pdf.js. The real implementation
/// (`pdfjs_interop.dart`) uses `dart:js_interop`; tests use a fake, so all the
/// backend's own logic runs on the VM.
abstract interface class PdfJsBridge {
  /// Loads pdf.js and its worker once. Fails with
  /// [PdfJsFailure.unavailable] naming the asset that could not be loaded.
  Future<void> ensureLoaded();

  /// Opens [bytes] (the bridge copies them: pdf.js takes ownership of what it
  /// is given). A protected document fails with
  /// [PdfJsFailure.passwordRequired] or [PdfJsFailure.incorrectPassword].
  Future<PdfJsDocument> open(Uint8List bytes, {String? password});
}

/// The web render backend: pdf.js behind [PdfJsBridge].
///
/// pdf.js draws each tile into a canvas with the tile's viewport transform;
/// the result becomes an [ImageTile] (no pixel copy through Dart). Structure
/// (text, links, outline) still comes from the Dart PDF layer, which runs
/// inline on the web.
final class WebPdfBackend implements PdfRenderBackend {
  WebPdfBackend({required PdfJsBridge bridge, this.pageInfoBatch = 16})
    : _bridge = bridge;

  final PdfJsBridge _bridge;

  /// How many page sizes are fetched concurrently while opening.
  final int pageInfoBatch;

  Future<PdfBackendCapabilities>? _capabilities;
  final Map<int, _Doc> _docs = {};
  final Map<int, _Request> _requests = {};
  int _nextDocId = 1;

  @override
  Future<PdfBackendCapabilities> capabilities() {
    final cached = _capabilities;
    if (cached != null) return cached;
    final fresh = _guard(() async {
      await _bridge.ensureLoaded();
      return const PdfBackendCapabilities(
        supportsNativePassword: true,
        maxConcurrentRenders: 2,
        pixelFormat: TilePixelFormat.rgba8888,
        platform: 'web-pdfjs',
      );
    });
    _capabilities = fresh;
    // A failure (blocked asset) must not be cached: a later open may succeed.
    fresh.then<void>((_) {}, onError: (Object _) => _capabilities = null);
    return fresh;
  }

  @override
  Future<PdfOpenedDocument> openDocument({
    Uint8List? bytes,
    String? path,
    String? password,
    int? maxBytes,
  }) {
    return _guard(() async {
      if (bytes == null) {
        throw const PdfBackendException(
          PdfBackendErrorCode.unsupported,
          'File paths are unavailable on web; use DocumentSource.bytes',
        );
      }
      if (maxBytes != null && bytes.length > maxBytes) {
        throw PdfBackendException(
          PdfBackendErrorCode.limit,
          'Document exceeds maxBytes (${bytes.length} > $maxBytes).',
        );
      }
      await capabilities();
      final document = await _bridge.open(bytes, password: password);
      try {
        final n = document.pageCount;
        if (n <= 0) {
          throw const PdfBackendException(
            PdfBackendErrorCode.corrupt,
            'The PDF has no pages.',
          );
        }
        final infos = List<PdfJsPageInfo?>.filled(n, null);
        for (var start = 0; start < n; start += pageInfoBatch) {
          final end = start + pageInfoBatch < n ? start + pageInfoBatch : n;
          await Future.wait([
            for (var i = start; i < end; i++)
              document.pageInfo(i).then((info) => infos[i] = info),
          ]);
        }
        final docId = _nextDocId++;
        _docs[docId] = _Doc(document);
        return PdfOpenedDocument(
          docId: docId,
          pageSizes: [for (final i in infos) i!.size],
          pageRotations: [for (final i in infos) i!.rotation],
        );
      } catch (_) {
        unawaited(_destroyQuietly(document));
        rethrow;
      }
    });
  }

  @override
  Future<RenderedTile> renderTile({
    required int docId,
    required int page,
    required ui.Rect region,
    required double scale,
    required int requestId,
  }) {
    // Registered synchronously, so a `cancel` issued right after finds it.
    final doc = _docs[docId];
    if (doc == null) {
      return Future.error(
        const PdfBackendException(
          PdfBackendErrorCode.closed,
          'The document is closed.',
        ),
      );
    }
    if (page < 0 || page >= doc.document.pageCount) {
      return Future.error(
        PdfBackendException(
          PdfBackendErrorCode.badArgument,
          'Page $page is out of range.',
        ),
      );
    }
    final request = _Request(docId);
    _requests[requestId] = request;
    doc.requests.add(requestId);
    return _guard(() async {
      try {
        final PdfJsRender render = doc.document.render(page, region, scale);
        request.render = render;
        if (request.cancelled) render.cancel();
        final image = await render.image;
        if (request.cancelled || !_docs.containsKey(docId)) {
          // Nobody wants it any more: free it now.
          image.dispose();
          throw PdfBackendException(
            _docs.containsKey(docId)
                ? PdfBackendErrorCode.cancelled
                : PdfBackendErrorCode.closed,
            'The request was cancelled.',
          );
        }
        return ImageTile(image);
      } finally {
        _requests.remove(requestId);
        doc.requests.remove(requestId);
      }
    });
  }

  @override
  Future<void> cancel(int requestId) async {
    final request = _requests[requestId];
    if (request == null) return;
    request.cancelled = true;
    request.render?.cancel();
  }

  @override
  Future<void> closeDocument(int docId) async {
    final doc = _docs.remove(docId);
    if (doc == null) return;
    // Running renders fail through the destroy; mark them so the failure
    // reads as `closed`.
    await _destroyQuietly(doc.document);
  }

  @override
  Future<void> trimMemory() async {
    for (final doc in _docs.values.toList()) {
      try {
        await doc.document.trim();
      } catch (_) {
        // Best effort.
      }
    }
  }

  static Future<void> _destroyQuietly(PdfJsDocument document) async {
    try {
      await document.destroy();
    } catch (_) {
      // Nothing more to do for a document nobody holds.
    }
  }

  /// Maps pdf.js failures to backend exceptions.
  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PdfJsException catch (e) {
      throw PdfBackendException(_codeOf(e.failure), e.message);
    }
  }

  static PdfBackendErrorCode _codeOf(PdfJsFailure failure) => switch (failure) {
    PdfJsFailure.passwordRequired => PdfBackendErrorCode.passwordRequired,
    PdfJsFailure.incorrectPassword => PdfBackendErrorCode.incorrectPassword,
    PdfJsFailure.invalidPdf => PdfBackendErrorCode.corrupt,
    PdfJsFailure.cancelled => PdfBackendErrorCode.cancelled,
    PdfJsFailure.destroyed => PdfBackendErrorCode.closed,
    PdfJsFailure.outOfMemory => PdfBackendErrorCode.outOfMemory,
    PdfJsFailure.unavailable => PdfBackendErrorCode.unavailable,
    PdfJsFailure.other => PdfBackendErrorCode.unknown,
  };
}

final class _Doc {
  _Doc(this.document);

  final PdfJsDocument document;
  final Set<int> requests = {};
}

final class _Request {
  _Request(this.docId);

  final int docId;
  PdfJsRender? render;
  bool cancelled = false;
}
