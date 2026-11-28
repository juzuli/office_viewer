import 'dart:async';
import 'dart:typed_data';

import '../../../api/cancellation.dart';
import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/text.dart';
import '../../../errors.dart';
import 'pdf_worker.dart';
import 'pdf_worker_host.dart';

/// A [PdfWorker] that runs the Dart PDF layer on the calling isolate, one
/// request per event-loop turn. The web implementation (there are no
/// isolates there); native platforms use it only in tests.
///
/// Takes bytes only: a path cannot be read without `dart:io`.
final class InlinePdfWorker implements PdfWorker {
  InlinePdfWorker(PdfWorkerInput input) {
    _opened.future.ignore();
    unawaited(_start(input));
  }

  final Completer<bool> _probe = Completer<bool>();
  final Completer<DartPdfOpenResult> _opened = Completer<DartPdfOpenResult>();
  PdfWorkerHost? _host;
  bool _closed = false;

  @override
  Future<bool> get mayBeEncrypted => _probe.future;

  @override
  Future<DartPdfOpenResult> get opened => _opened.future;

  Future<void> _start(PdfWorkerInput input) async {
    try {
      // Let the caller attach to the futures before CPU work starts.
      await Future<void>.delayed(Duration.zero);
      final bytes = input.bytes;
      if (bytes == null) {
        throw const CorruptDocumentError(
          'The inline PDF worker needs the document bytes.',
        );
      }
      final max = input.maxBytes;
      if (max != null && bytes.length > max) {
        throw ResourceLimitError(
          'Document exceeds maxBytes (${bytes.length} > $max).',
          limit: 'maxBytes',
          actual: bytes.length,
          max: max,
        );
      }
      _probe.complete(pdfMentionsEncrypt(bytes));
      await Future<void>.delayed(Duration.zero);
      if (_closed) throw const OperationCancelledException();
      final host = PdfWorkerHost.open(input, bytes);
      _host = host;
      _opened.complete(host.describe());
    } catch (e, st) {
      if (!_probe.isCompleted) _probe.complete(true);
      _opened.completeError(decodePdfWorkerError(encodePdfWorkerError(e, st)));
    }
  }

  Future<T> _request<T>(
    PdfWorkerOp op, {
    int arg = 0,
    String? name,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    await _opened.future;
    // One request per turn, so a cancel that arrives meanwhile is seen.
    await Future<void>.delayed(Duration.zero);
    cancel?.throwIfCancelled();
    final host = _host;
    if (_closed || host == null) throw const OperationCancelledException();
    try {
      return host.handle(op, arg: arg, name: name) as T;
    } catch (e, st) {
      throw decodePdfWorkerError(encodePdfWorkerError(e, st));
    }
  }

  @override
  Future<PartText> text(int page, {CancellationToken? cancel}) =>
      _request<PartText>(PdfWorkerOp.text, arg: page, cancel: cancel);

  @override
  Future<List<PartLink>> links(int page, {CancellationToken? cancel}) =>
      _request<List<PartLink>>(PdfWorkerOp.links, arg: page, cancel: cancel);

  @override
  Future<List<OutlineNode>> outline({CancellationToken? cancel}) =>
      _request<List<OutlineNode>>(PdfWorkerOp.outline, cancel: cancel);

  @override
  Future<PartTarget?> resolveNamed(String name, {CancellationToken? cancel}) =>
      _request<PartTarget?>(PdfWorkerOp.named, name: name, cancel: cancel);

  @override
  Future<Uint8List> decryptedBytes({CancellationToken? cancel}) =>
      _request<Uint8List>(PdfWorkerOp.decrypt, cancel: cancel);

  @override
  void trimMemory() {
    if (_closed) return;
    _host?.handle(PdfWorkerOp.trim);
  }

  @override
  Future<void> close() async {
    _closed = true;
    _host = null;
  }
}
