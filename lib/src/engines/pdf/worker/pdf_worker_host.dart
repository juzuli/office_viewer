import 'dart:typed_data';

import '../dartpdf/dart_pdf_document.dart';
import 'pdf_worker.dart';

/// The document-side half of a worker: owns the [DartPdfDocument] and answers
/// requests with sendable data. Used by the isolate entry point and by the
/// inline (web, test) worker.
final class PdfWorkerHost {
  PdfWorkerHost._(this._doc);

  final DartPdfDocument _doc;

  /// Opens [bytes]; throws the typed errors of [DartPdfDocument.open].
  static PdfWorkerHost open(PdfWorkerInput input, Uint8List bytes) =>
      PdfWorkerHost._(
        DartPdfDocument.open(
          bytes,
          password: input.password,
          limits: input.limits,
        ),
      );

  DartPdfOpenResult describe() {
    final sizes = Float64List(_doc.pageCount * 2);
    final pages = _doc.pages;
    for (var i = 0; i < pages.length; i++) {
      sizes[i * 2] = pages[i].width;
      sizes[i * 2 + 1] = pages[i].height;
    }
    return DartPdfOpenResult(
      pageCount: _doc.pageCount,
      pageSizes: sizes,
      labels: _doc.labels,
      isEncrypted: _doc.isEncrypted,
      canCopyText: _doc.canCopyText,
      wasRepaired: _doc.wasRepaired,
      permissions: _doc.permissions,
      info: _doc.info,
    );
  }

  /// Runs one request. [arg] is the page index (text, links) or unused;
  /// [name] is the destination name for `named`.
  Object? handle(PdfWorkerOp op, {int arg = 0, String? name}) {
    switch (op) {
      case PdfWorkerOp.text:
        return _doc.text(arg);
      case PdfWorkerOp.links:
        return _doc.links(arg);
      case PdfWorkerOp.outline:
        return _doc.outline;
      case PdfWorkerOp.named:
        return _doc.resolveNamed(name ?? '');
      case PdfWorkerOp.decrypt:
        return _doc.decryptedBytes();
      case PdfWorkerOp.trim:
        _doc.trimCaches();
        return null;
    }
  }
}
