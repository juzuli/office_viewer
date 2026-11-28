import 'dart:typed_data';

import '../../../api/cancellation.dart';
import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/text.dart';
import '../../../errors.dart';
import '../dartpdf/dart_pdf_document.dart' show PdfLimits;

/// What a worker is asked to parse: the bytes or (on native) a file path the
/// worker reads itself, so a large file never passes through the UI isolate.
final class PdfWorkerInput {
  const PdfWorkerInput({
    this.bytes,
    this.path,
    this.password,
    this.limits = PdfLimits.defaults,
    this.maxBytes,
  }) : assert(bytes != null || path != null);

  final Uint8List? bytes;
  final String? path;
  final String? password;
  final PdfLimits limits;

  /// A file larger than this is refused with `ResourceLimitError`.
  final int? maxBytes;
}

/// Plain data about an opened document. Safe to send across isolates.
final class DartPdfOpenResult {
  const DartPdfOpenResult({
    required this.pageCount,
    required this.pageSizes,
    required this.labels,
    required this.isEncrypted,
    required this.canCopyText,
    required this.wasRepaired,
    required this.permissions,
    required this.info,
  });

  final int pageCount;

  /// `width, height` per page in part points (so `pageCount * 2` numbers).
  final Float64List pageSizes;
  final List<String> labels;
  final bool isEncrypted;
  final bool canCopyText;
  final bool wasRepaired;
  final int? permissions;
  final Map<String, String> info;
}

/// Runs one `DartPdfDocument` off the UI isolate (a long-lived isolate per
/// document on native platforms, inline on the web).
///
/// Creating the worker starts the open at once. Every request returns plain,
/// sendable data. Errors are typed: the open throws [PasswordRequiredError],
/// [IncorrectPasswordError], [EncryptionUnsupportedError],
/// [CorruptDocumentError] or [ResourceLimitError]; a request that was
/// cancelled throws [OperationCancelledException] (and a request the worker
/// has not started yet is dropped without work).
abstract interface class PdfWorker {
  /// Completes early (before the parse ends) with whether the head or tail of
  /// the file mentions `/Encrypt`: false means the native renderer can start
  /// at once. Never completes with an error: a worker that fails before it
  /// could look (an unreadable file, a crash) reports true, the safe answer.
  Future<bool> get mayBeEncrypted;

  /// The parsed document, or the typed reason it could not be opened.
  Future<DartPdfOpenResult> get opened;

  Future<PartText> text(int page, {CancellationToken? cancel});

  Future<List<PartLink>> links(int page, {CancellationToken? cancel});

  Future<List<OutlineNode>> outline({CancellationToken? cancel});

  Future<PartTarget?> resolveNamed(String name, {CancellationToken? cancel});

  /// The document rewritten without encryption.
  Future<Uint8List> decryptedBytes({CancellationToken? cancel});

  void trimMemory();

  /// Stops the worker. Pending requests fail with
  /// [OperationCancelledException]. Idempotent.
  Future<void> close();
}

typedef PdfWorkerFactory = PdfWorker Function(PdfWorkerInput input);

/// The operations a worker serves, as sent over the port.
enum PdfWorkerOp { text, links, outline, named, decrypt, trim }

/// An [OfficeError] as plain data (the original `cause` may not be sendable).
List<Object?> encodePdfWorkerError(Object error, StackTrace stack) {
  return switch (error) {
    IncorrectPasswordError e => [2, e.message],
    PasswordRequiredError e => [1, e.message],
    UnsupportedFormatError e => [3, e.message],
    ResourceLimitError e => [4, e.message, e.limit, e.actual, e.max],
    CorruptDocumentError e => [0, e.message],
    OperationCancelledException() => [6, ''],
    _ => [5, '${error.runtimeType}: $error', stack.toString()],
  };
}

Object decodePdfWorkerError(List<Object?> e) {
  final message = e[1] as String;
  switch (e[0] as int) {
    case 1:
      return PasswordRequiredError(message);
    case 2:
      return IncorrectPasswordError(message);
    case 3:
      return EncryptionUnsupportedError(message);
    case 4:
      return ResourceLimitError(
        message,
        limit: e[2] as String?,
        actual: e[3] as num?,
        max: e[4] as num?,
      );
    case 6:
      return const OperationCancelledException();
    case 5:
      return UnexpectedEngineError(
        message,
        StackTrace.fromString(e.length > 2 ? e[2] as String : ''),
        engineId: 'pdf',
      );
    default:
      return CorruptDocumentError(message);
  }
}

/// True when the head or tail of [bytes] mentions `/Encrypt` (the trailer, a
/// cross-reference stream dictionary or a linearised first-page trailer).
/// A cheap probe: the real answer comes from the parser.
bool pdfMentionsEncrypt(Uint8List bytes) {
  const head = 16 * 1024;
  const tail = 128 * 1024;
  if (bytes.length <= head + tail) return _contains(bytes, 0, bytes.length);
  return _contains(bytes, 0, head) ||
      _contains(bytes, bytes.length - tail, bytes.length);
}

const List<int> _encrypt = [
  0x2F, 0x45, 0x6E, 0x63, 0x72, 0x79, 0x70, 0x74, // /Encrypt
];

bool _contains(Uint8List b, int from, int to) {
  final last = to - _encrypt.length;
  for (var i = from; i <= last; i++) {
    if (b[i] != 0x2F) continue;
    var k = 1;
    while (k < _encrypt.length && b[i + k] == _encrypt[k]) {
      k++;
    }
    if (k == _encrypt.length) return true;
  }
  return false;
}
