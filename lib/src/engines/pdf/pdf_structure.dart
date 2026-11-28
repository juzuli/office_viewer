import 'dart:typed_data';

import '../../api/cancellation.dart';
import '../../api/handle.dart';
import '../../api/links.dart';
import '../../api/outline.dart';
import '../../api/parts.dart';
import '../../api/text.dart';
import '../../api/open_options.dart';
import '../../source.dart';

/// The seam between the OS render backend and the pure-Dart PDF layer.
///
/// The backend draws pixels and knows the page count and sizes. Everything
/// else a PDF holds (page labels, outline, link annotations, named
/// destinations, text, and the password machinery needed where the OS
/// renderer cannot unlock a file itself) belongs to a [PdfStructureProvider].
/// The engine ships without one ([PdfStructureProvider.none]), which makes
/// every PDF *render-only*: tiles work, and the handle's capabilities exclude
/// `text`, `links` and `outline`. The Dart layer (`lib/src/engines/pdf/dartpdf/`)
/// plugs in by passing a provider to `PdfEngine`.
///
/// Extend this class (do not implement it) so members added later get
/// defaults.
abstract class PdfStructureProvider {
  const PdfStructureProvider();

  /// A provider with no structure layer: PDFs open render-only.
  static const PdfStructureProvider none = _NoStructure();

  /// Android (and any backend without `supportsNativePassword`): turns a
  /// password-protected document into a plain PDF the OS renderer can open,
  /// by decrypting every object and rewriting the file without `/Encrypt`.
  ///
  /// Called when the backend reports that the document may need a password.
  /// [password] is what the user typed, or `''` on the first attempt (so
  /// documents whose user password is empty, "owner-only" files, open without
  /// a prompt). The backend's probe can be a false positive: for a file that
  /// is not encrypted, return the original bytes. Return the plain PDF bytes (the engine hands
  /// them to the backend, which keeps them in a private temp file that is
  /// deleted when the document closes), or null when this provider cannot
  /// unlock the file.
  ///
  /// Throws `IncorrectPasswordError` when [password] does not unlock the
  /// document (for `''` the engine turns it into `PasswordRequiredError`), and `EncryptionUnsupportedError` for security handlers it does
  /// not implement. Read the source with `readSourceBytes` from
  /// `engine_support.dart`.
  Future<Uint8List?> decryptToPlainPdf(
    DocumentSource source,
    String password, {
    CancellationToken cancel = CancellationToken.none,
  }) async => null;

  /// Parses the structure of a document the backend has already opened.
  ///
  /// [nativeParts] are the backend's pages (sizes in points, rotated): the
  /// native page count is authoritative for rendering, so a provider whose
  /// page tree disagrees must disable features for the unmatched pages.
  /// [password] is the password the document was opened with, if any;
  /// [plainBytes] is set when the file was decrypted and rewritten (the
  /// provider must then read those bytes, not the encrypted source).
  ///
  /// Return null to stay render-only (for instance when the xref cannot be
  /// repaired). A thrown non-cancellation error is logged and also means
  /// render-only: structure must never stop a document from rendering.
  Future<PdfStructure?> open(
    DocumentSource source,
    List<PartInfo> nativeParts, {
    String? password,
    Uint8List? plainBytes,
    OpenOptions options = const OpenOptions(),
  }) async => null;
}

final class _NoStructure extends PdfStructureProvider {
  const _NoStructure();
}

/// The parsed structure of one open PDF, owned by its handle.
///
/// Every method has the contract of the handle method of the same name.
abstract class PdfStructure {
  const PdfStructure();

  /// The features this structure provides: any of `text`, `links`,
  /// `outline`.
  Set<OfficeCapability> get capabilities => const {};

  /// Adds what only the PDF knows (page labels, exact fractional sizes, ...)
  /// to the native pages. Must return the same number of parts in the same
  /// order.
  List<PartInfo> refineParts(List<PartInfo> nativeParts) => nativeParts;

  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async =>
      null;

  Future<List<PartLink>> loadLinks(int part) async => const [];

  Future<List<OutlineNode>> loadOutline() async => const [];

  Future<PartTarget?> resolveNamedTarget(String name) async => null;

  void trimMemory({bool aggressive = false}) {}

  /// Releases caches and worker isolates. Idempotent.
  Future<void> dispose() async {}
}
