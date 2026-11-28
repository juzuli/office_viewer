import 'dart:typed_data';
import 'dart:ui' show Size;

import '../../api/cancellation.dart';
import '../../api/handle.dart';
import '../../api/links.dart';
import '../../api/open_options.dart';
import '../../api/outline.dart';
import '../../api/text.dart';
import '../../source.dart';

/// The seam between the OS render backend and the pure-Dart PDF layer.
///
/// The backend draws pixels and knows the page count and sizes. Everything
/// else a PDF holds (page labels, outline, link annotations, named
/// destinations, text, and the password machinery needed where the OS
/// renderer cannot unlock a file itself) belongs to a [PdfStructureProvider].
/// [PdfStructureProvider.none] makes every PDF *render-only*: tiles work, and
/// the handle's capabilities exclude `text`, `links` and `outline`. The
/// engine's default is the Dart layer (`DartPdfStructureProvider`).
///
/// Extend this class (do not implement it) so members added later get
/// defaults.
abstract class PdfStructureProvider {
  const PdfStructureProvider();

  /// A provider with no structure layer: PDFs open render-only.
  static const PdfStructureProvider none = _NoStructure();

  /// Starts parsing a document the engine is about to open, concurrently with
  /// the native open. Returns null when this provider has no structure layer.
  ///
  /// Exactly one of [bytes] and [path] is set (the engine's input, the same
  /// the backend gets); [source] is the original for providers that need to
  /// read it themselves. [password] is what the user typed, if anything.
  PdfStructureSession? start(
    DocumentSource source, {
    Uint8List? bytes,
    String? path,
    String? password,
    OpenOptions options = const OpenOptions(),
  }) => null;
}

final class _NoStructure extends PdfStructureProvider {
  const _NoStructure();
}

/// One parse in progress. The engine reads [looksEncrypted] to decide when
/// the native open may start, awaits [structure], and either hands the
/// structure to the document handle (which then owns it) or calls
/// [discard].
abstract class PdfStructureSession {
  const PdfStructureSession();

  /// Completes (early, before the parse ends) with whether the file looks
  /// encrypted. False lets the native open start at once; the parse stays
  /// the authority. Never completes with an error.
  Future<bool> get looksEncrypted;

  /// The parsed structure.
  ///
  /// Completes with an error for what must stop the open: a
  /// `PasswordRequiredError`, `IncorrectPasswordError` or
  /// `EncryptionUnsupportedError`; a cancelled open throws
  /// `OperationCancelledException`. Any other error means the structure is
  /// unavailable: the document opens render-only.
  Future<PdfStructure> get structure;

  /// Stops the parse and releases what it holds. For a session whose
  /// structure was not handed to a handle. Idempotent.
  Future<void> discard();
}

/// The parsed structure of one open PDF, owned by its handle.
///
/// Every `load*` method has the contract of the handle method of the same
/// name.
abstract class PdfStructure {
  const PdfStructure();

  /// The features this structure provides: any of `text`, `links`,
  /// `outline`.
  Set<OfficeCapability> get capabilities => const {};

  /// Pages of the PDF's own page tree.
  int get pageCount => 0;

  /// The size of each page in part points (after `/Rotate`), for the
  /// cross-check against the backend's pages.
  List<Size> get pageSizes => const [];

  /// The page label of each page (`"iv"`, `"A-3"`), or the 1-based number.
  List<String> get labels => const [];

  /// Whether the file is encrypted.
  bool get isEncrypted => false;

  /// Whether the cross-reference table had to be rebuilt by scanning.
  bool get wasRepaired => false;

  /// False when the file's permissions forbid copying text.
  bool get canCopyText => true;

  /// The document rewritten without encryption, for backends that cannot
  /// unlock a file themselves. Throws a typed error if the rewrite fails.
  Future<Uint8List> decryptedBytes({
    CancellationToken cancel = CancellationToken.none,
  }) => throw UnsupportedError('This structure cannot rewrite the document.');

  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async =>
      null;

  Future<List<PartLink>> loadLinks(int part) async => const [];

  Future<List<OutlineNode>> loadOutline() async => const [];

  Future<PartTarget?> resolveNamedTarget(String name) async => null;

  void trimMemory({bool aggressive = false}) {}

  /// Releases caches and worker isolates. Idempotent.
  Future<void> dispose() async {}
}
