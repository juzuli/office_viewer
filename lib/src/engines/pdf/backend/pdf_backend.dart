import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../../api/tiles.dart';

/// Why a backend call failed. Mirrors the `code`s of the Pigeon channel (see
/// `pigeons/pdf_api.dart`).
enum PdfBackendErrorCode {
  /// The document is encrypted and needs a (different) password.
  passwordRequired,

  /// A password was given but it does not unlock the document.
  incorrectPassword,

  /// Not a PDF, damaged, or no pages.
  corrupt,

  /// The file does not exist or cannot be read.
  notFound,

  /// The file is larger than the `maxBytes` the caller allowed.
  limit,

  /// The platform renderer cannot handle this document.
  unsupported,

  /// The tile did not fit in memory; retry smaller.
  outOfMemory,

  /// The request was cancelled before or while it rendered.
  cancelled,

  /// The document was closed while the request was queued or running.
  closed,

  /// Bad arguments (page index out of range, unknown document id).
  badArgument,

  /// There is no native backend on this platform (plugin not registered).
  unavailable,

  /// Anything else.
  unknown,
}

/// A failed backend call.
final class PdfBackendException implements Exception {
  const PdfBackendException(this.code, this.message);

  final PdfBackendErrorCode code;
  final String message;

  @override
  String toString() => 'PdfBackendException(${code.name}): $message';
}

/// What a backend can do on this device.
final class PdfBackendCapabilities {
  const PdfBackendCapabilities({
    required this.supportsNativePassword,
    required this.maxConcurrentRenders,
    required this.pixelFormat,
    this.platform = 'unknown',
  });

  /// True when [PdfRenderBackend.openDocument] can unlock encrypted PDFs with
  /// a password. False on Android before 11 (and on 11-14 without SDK
  /// extension 13): there the Dart layer must decrypt and rewrite the file.
  final bool supportsNativePassword;

  /// Tiles the backend renders in parallel (2 on Android and web, 3 on Apple).
  final int maxConcurrentRenders;

  /// Byte order of the `PixelTile`s: RGBA on Android, BGRA on Apple and
  /// Windows (ignored by backends that return image tiles).
  final TilePixelFormat pixelFormat;

  /// A short name for logs, e.g. `android-pdfrenderer`.
  final String platform;
}

/// An opened native document.
final class PdfOpenedDocument {
  const PdfOpenedDocument({
    required this.docId,
    required this.pageSizes,
    required this.pageRotations,
  });

  /// Handle for the other calls.
  final int docId;

  /// Page sizes in points after rotation (so a landscape page is wider than
  /// tall). Android reports whole points (the OS API returns integers).
  final List<ui.Size> pageSizes;

  /// Each page's own `/Rotate` (0, 90, 180, 270), or 0 where the OS does not
  /// report it (Android).
  final List<int> pageRotations;
}

/// The OS-level page renderer behind the PDF engine.
///
/// Implementations draw pixels only: Android `PdfRenderer`, Apple
/// CoreGraphics, `Windows.Data.Pdf` and, on the web, pdf.js (which returns
/// an `ImageTile`; the others a `PixelTile`). Structure, text,
/// links and decryption come from the pure-Dart layer. All geometry is in
/// part points: 1/72 inch, top-left origin, after the page rotation.
abstract interface class PdfRenderBackend {
  /// What this backend can do. Cheap after the first call.
  Future<PdfBackendCapabilities> capabilities();

  /// Opens a document from [path] (no copy) or [bytes]. Throws a
  /// [PdfBackendException] with [PdfBackendErrorCode.passwordRequired] or
  /// [PdfBackendErrorCode.incorrectPassword] for protected documents.
  ///
  /// Where [PdfBackendCapabilities.supportsNativePassword] is false, an
  /// encrypted document that needs a password is always reported as
  /// `passwordRequired`, whatever [password] is.
  Future<PdfOpenedDocument> openDocument({
    Uint8List? bytes,
    String? path,
    String? password,
    int? maxBytes,
  });

  /// Renders [region] (part points) of [page] at [scale] device pixels per
  /// point. The result is `ceil(region.width * scale)` by
  /// `ceil(region.height * scale)` premultiplied pixels. [requestId] names the
  /// request for [cancel]; callers pick ids that are unique per backend.
  Future<RenderedTile> renderTile({
    required int docId,
    required int page,
    required ui.Rect region,
    required double scale,
    required int requestId,
  });

  /// Cancels the request if it has not started rendering. It completes with
  /// [PdfBackendErrorCode.cancelled]. Unknown ids are ignored.
  Future<void> cancel(int requestId);

  /// Releases the document. Requests still queued fail with
  /// [PdfBackendErrorCode.closed]. Idempotent.
  Future<void> closeDocument(int docId);

  /// Drops pooled bitmaps and other caches (memory pressure).
  Future<void> trimMemory();
}
