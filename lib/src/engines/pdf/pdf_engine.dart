// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

import '../../api/cancellation.dart';
import '../../api/engine.dart';
import '../../api/handle.dart';
import '../../api/open_options.dart';
import '../../api/parts.dart';
import '../../errors.dart';
import '../../format.dart';
import '../../io/source_reader.dart';
import '../../source.dart';
import 'backend/default_backend.dart';
import 'backend/pdf_backend.dart';
import 'dart_pdf_structure.dart';
import 'pdf_handle.dart';
import 'pdf_structure.dart';

/// The built-in PDF engine.
///
/// The operating system draws the pages (Android `PdfRenderer`, Apple
/// CoreGraphics, `Windows.Data.Pdf`; pdf.js on the web) behind a
/// [PdfRenderBackend]; no PDF renderer ships in the mobile packages. Structure (text, links, outline, page labels, passwords) comes
/// from the pure-Dart PDF layer behind a [PdfStructureProvider], which parses
/// the file in a worker isolate while the backend opens it.
///
/// Open flow:
///
/// * The Dart layer starts first. It verifies passwords before any native
///   open: a missing password is a [PasswordRequiredError], a wrong one an
///   [IncorrectPasswordError], public-key and unknown security handlers an
///   [EncryptionUnsupportedError]. Owner-only (permissions) PDFs open without
///   a prompt.
/// * A file that does not look encrypted is opened natively at once, in
///   parallel with the parse. An encrypted one waits for the verdict.
/// * Where the backend cannot take a password
///   ([PdfBackendCapabilities.supportsNativePassword] is false: Android
///   before 11, or 11-14 without SDK extension 13) an encrypted document is
///   decrypted and rewritten by the Dart layer and the plain copy is opened
///   instead. If the rewrite fails the result is a [PasswordRequiredError]
///   saying the PDF cannot be unlocked on this Android version. Where native
///   passwords exist the password is passed on; should the OS then disagree
///   with the Dart verifier the rewrite is tried as well.
/// * A file the backend rejects as corrupt that the Dart layer could repair
///   and parse is opened from the rewritten copy. On a renderer without
///   password support (old Android) a file whose cross-reference table the
///   Dart layer had to rebuild goes to the rewrite first, and the native open
///   waits for the Dart verdict: a failed open there can corrupt PDFium for
///   the rest of the process.
/// * Page counts are cross-checked: the backend's count rules rendering, and
///   text and links are switched off for pages the Dart page tree does not
///   match (a different count, or a different page size).
/// * If the Dart parse fails (or there is no provider) the document opens
///   render-only: no text, links, outline or labels, and the capabilities say
///   so.
///
/// Other behaviour:
///
/// * `renderTile` after the handle was closed (a late tile request from a
///   disposed view) returns a 1x1 transparent tile instead of an error.
/// * A tile whose side would exceed [pdfMaxTilePixels] is rendered at a lower
///   scale, so a returned tile can be smaller than `region * scale`; callers
///   size it by its own width and height.
/// * Tiles are premultiplied [PixelTile]s (RGBA on Android, BGRA on Apple and
///   Windows) or, on the web, [ImageTile]s from pdf.js.
class PdfEngine extends OfficeEngine {
  /// [backend] and [structure] are injectable for tests; the defaults are the
  /// native backend and the Dart PDF layer. Pass [PdfStructureProvider.none]
  /// for a render-only engine.
  PdfEngine({PdfRenderBackend? backend, PdfStructureProvider? structure})
    : _backend = backend,
      _structure = structure ?? DartPdfStructureProvider();

  PdfRenderBackend? _backend;
  final PdfStructureProvider _structure;

  PdfRenderBackend get _native => _backend ??= createDefaultPdfBackend();

  @override
  String get id => 'pdf';

  @override
  Set<OfficeFormat> get formats => const {OfficeFormat.pdf};

  /// True where a render backend exists: Android, iOS, macOS and Windows (the
  /// OS renderer) and the web (pdf.js). Linux has none (Q18): the engine is
  /// unavailable there and the registry reports a PDF as an
  /// [EngineUnavailableError].
  @override
  bool get isAvailable => _backend != null || platformHasBackend();

  /// Whether the platform has a built-in render backend. [platform] and [web]
  /// default to the running platform; tests pass their own.
  @visibleForTesting
  static bool platformHasBackend({
    TargetPlatform? platform,
    bool web = kIsWeb,
  }) {
    if (web) return true;
    return switch (platform ?? defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      TargetPlatform.linux || TargetPlatform.fuchsia => false,
    };
  }

  @override
  String? get unavailableReason =>
      'PDF rendering is not available on '
      '${defaultTargetPlatform == TargetPlatform.linux ? 'Linux' : 'this platform'}';

  @override
  Future<void> warmUp() async {
    try {
      await _native.capabilities();
    } catch (e) {
      debugPrint('PdfEngine: warmUp failed: $e');
    }
  }

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    options.cancel.throwIfCancelled();
    final backend = _native;

    // Typed errors for missing, empty, oversized or unreadable input.
    String? path;
    Uint8List? bytes;
    switch (source) {
      case FileSource(path: final p):
        await readSourceHead(source, length: 8, options: options);
        path = p;
      case BytesSource():
        bytes = await readSourceBytes(source, options: options);
    }

    // The Dart parse starts now, in its own isolate, while the backend is
    // probed and opened.
    final session = _structure.start(
      source,
      bytes: bytes,
      path: path,
      password: options.password,
      options: options,
    );
    final stopOnCancel = options.cancel.addListener(() {
      if (session != null) unawaited(session.discard());
    });
    try {
      return await _open(
        backend,
        session,
        path: path,
        bytes: bytes,
        options: options,
      );
    } catch (_) {
      await session?.discard();
      rethrow;
    } finally {
      stopOnCancel();
    }
  }

  Future<OfficeDocumentHandle> _open(
    PdfRenderBackend backend,
    PdfStructureSession? session, {
    required String? path,
    required Uint8List? bytes,
    required OpenOptions options,
  }) async {
    final PdfBackendCapabilities caps;
    try {
      caps = await backend.capabilities();
    } on PdfBackendException catch (e, st) {
      throw _mapOpenError(e, st, hasPassword: options.password != null);
    }
    options.cancel.throwIfCancelled();

    Future<PdfOpenedDocument> nativeOpen() => backend.openDocument(
      path: path,
      bytes: bytes,
      password: options.password,
      maxBytes: options.maxBytes,
    );

    // A file that does not look encrypted needs no verdict first: open it
    // natively while the Dart layer parses.
    final encryptedLooking = session == null
        ? false
        : await session.looksEncrypted;
    options.cancel.throwIfCancelled();
    // Not on a renderer without password support (Android before 11): there a
    // constructor that fails on a damaged file corrupts PDFium for the rest of
    // the process, so a file the Dart layer could repair must never be offered
    // to it first.
    final speculative =
        session != null && !encryptedLooking && caps.supportsNativePassword
        ? nativeOpen()
        : null;
    speculative?.ignore();

    // The Dart layer's verdict decides password questions before anything
    // else surfaces.
    PdfStructure? structure;
    try {
      structure = await session?.structure;
    } on PasswordRequiredError {
      await _discardSpeculative(backend, speculative);
      rethrow;
    } on EncryptionUnsupportedError {
      await _discardSpeculative(backend, speculative);
      rethrow;
    } on OperationCancelledException {
      await _discardSpeculative(backend, speculative);
      rethrow;
    } catch (e, st) {
      // Structure must never stop a document from rendering.
      debugPrint('PdfEngine: Dart PDF layer failed, render-only: $e\n$st');
    }
    if (options.cancel.isCancelled) {
      await _discardSpeculative(backend, speculative);
      throw const OperationCancelledException();
    }

    final dartOk = structure != null;
    // Without native password support the Dart layer's rewrite is the way in
    // for encrypted files, and also for files whose cross-reference table it
    // had to rebuild (the old renderer may choke on those).
    final preferRewrite =
        dartOk &&
        (structure.isEncrypted || structure.wasRepaired) &&
        !caps.supportsNativePassword;

    PdfOpenedDocument? opened;
    PdfBackendException? nativeError;
    StackTrace? nativeStack;
    if (speculative != null || !preferRewrite) {
      try {
        opened = await (speculative ?? nativeOpen());
      } on PdfBackendException catch (e, st) {
        nativeError = e;
        nativeStack = st;
      }
    }
    if (opened == null) {
      final e = nativeError;
      if (e == null) {
        // Not attempted: the Dart layer decrypts first.
        opened = await _openRewritten(
          backend,
          structure!,
          caps,
          options,
          null,
          null,
        );
      } else if (dartOk &&
          (_isPasswordError(e) ||
              (e.code == PdfBackendErrorCode.corrupt &&
                  caps.supportsNativePassword))) {
        // The OS disagrees with the Dart verifier, or cannot read a file the
        // Dart layer could: hand it a clean rewrite. (Not after a failed open
        // on a renderer without password support: see above.)
        opened = await _openRewritten(
          backend,
          structure,
          caps,
          options,
          e,
          nativeStack,
        );
      } else if (e.code == PdfBackendErrorCode.passwordRequired &&
          !caps.supportsNativePassword) {
        // No Dart layer to decrypt: only a prompt (or a plain "cannot") is
        // left.
        if (options.password == null) throw const PasswordRequiredError();
        throw EncryptionUnsupportedError(
          'This device cannot open password-protected PDFs yet: the '
          'operating system renderer has no password support here.',
          cause: e,
          stackTrace: nativeStack,
        );
      } else {
        throw _mapOpenError(
          e,
          nativeStack ?? StackTrace.current,
          hasPassword: options.password != null,
        );
      }
    }

    if (options.cancel.isCancelled) {
      await _discard(backend, opened.docId);
      throw const OperationCancelledException();
    }

    final nativeParts = <PartInfo>[
      for (var i = 0; i < opened.pageSizes.length; i++)
        PartInfo(index: i, kind: PartKind.page, size: opened.pageSizes[i]),
    ];
    final (:parts, :enabled) = _reconcile(nativeParts, structure);

    return PdfDocumentHandle(
      backend: backend,
      docId: opened.docId,
      parts: parts,
      maxConcurrentRenders: caps.maxConcurrentRenders,
      structure: structure,
      structurePages: enabled,
    );
  }

  /// Opens the Dart layer's decrypted rewrite of the document.
  ///
  /// [original] is the native failure that led here, if any: for a failed
  /// rescue of a corrupt file it is the error to report.
  Future<PdfOpenedDocument> _openRewritten(
    PdfRenderBackend backend,
    PdfStructure structure,
    PdfBackendCapabilities caps,
    OpenOptions options,
    PdfBackendException? original,
    StackTrace? originalStack,
  ) async {
    final passwordCase = original == null || _isPasswordError(original);
    OfficeError failure() {
      if (!passwordCase) {
        return _mapOpenError(
          original,
          originalStack ?? StackTrace.current,
          hasPassword: options.password != null,
        );
      }
      return PasswordRequiredError(
        caps.supportsNativePassword
            ? 'This PDF cannot be unlocked.'
            : "This PDF can't be unlocked on this Android version.",
      );
    }

    final Uint8List plain;
    try {
      plain = await structure.decryptedBytes(cancel: options.cancel);
    } on OperationCancelledException {
      rethrow;
    } catch (e) {
      debugPrint('PdfEngine: decrypt-and-rewrite failed: $e');
      throw failure();
    }
    try {
      return await backend.openDocument(bytes: plain);
    } on PdfBackendException catch (e) {
      debugPrint('PdfEngine: the rewritten PDF did not open: $e');
      throw failure();
    }
  }

  static bool _isPasswordError(PdfBackendException e) =>
      e.code == PdfBackendErrorCode.passwordRequired ||
      e.code == PdfBackendErrorCode.incorrectPassword;

  /// Cross-checks the Dart pages with the backend's. The backend's count and
  /// sizes rule rendering; the Dart layer contributes labels, and text and
  /// links only for pages that match (same index, same size).
  static ({List<PartInfo> parts, List<bool>? enabled}) _reconcile(
    List<PartInfo> nativeParts,
    PdfStructure? structure,
  ) {
    if (structure == null) return (parts: nativeParts, enabled: null);
    final dartCount = structure.pageCount;
    if (dartCount != nativeParts.length) {
      debugPrint(
        'PdfEngine: the PDF page tree has $dartCount pages, the renderer '
        '${nativeParts.length}; text and links only for the pages that '
        'match.',
      );
    }
    final sizes = structure.pageSizes;
    final labels = structure.labels;
    final enabled = List<bool>.filled(nativeParts.length, false);
    var sizeMismatches = 0;
    final parts = <PartInfo>[];
    for (var i = 0; i < nativeParts.length; i++) {
      final n = nativeParts[i];
      var ok = i < dartCount && i < sizes.length;
      if (ok && !_sizesMatch(sizes[i], n.size)) {
        ok = false;
        sizeMismatches++;
      }
      enabled[i] = ok;
      parts.add(
        ok && i < labels.length
            ? PartInfo(
                index: n.index,
                kind: n.kind,
                size: n.size,
                label: labels[i],
              )
            : n,
      );
    }
    if (sizeMismatches > 0) {
      debugPrint(
        'PdfEngine: $sizeMismatches page sizes differ between the PDF '
        'structure and the renderer; text and links are off for them.',
      );
    }
    return (parts: List.unmodifiable(parts), enabled: enabled);
  }

  /// Android reports whole points: allow a rounding step (or 1%).
  static bool _sizesMatch(Size dart, Size native) {
    bool near(double a, double b) =>
        (a - b).abs() <= math.max(2.0, 0.01 * math.max(a, b));
    return near(dart.width, native.width) && near(dart.height, native.height);
  }

  static Future<void> _discardSpeculative(
    PdfRenderBackend backend,
    Future<PdfOpenedDocument>? speculative,
  ) async {
    if (speculative == null) return;
    try {
      await _discard(backend, (await speculative).docId);
    } catch (_) {
      // It failed on its own: nothing is open.
    }
  }

  static Future<void> _discard(PdfRenderBackend backend, int docId) async {
    try {
      await backend.closeDocument(docId);
    } catch (_) {
      // Nothing more to do for a document nobody holds.
    }
  }

  static OfficeError _mapOpenError(
    PdfBackendException e,
    StackTrace st, {
    required bool hasPassword,
  }) {
    switch (e.code) {
      case PdfBackendErrorCode.passwordRequired:
        return hasPassword
            ? const IncorrectPasswordError(
                'The password is incorrect. Document is password protected.',
              )
            : const PasswordRequiredError();
      case PdfBackendErrorCode.incorrectPassword:
        return const IncorrectPasswordError(
          'The password is incorrect. Document is password protected.',
        );
      case PdfBackendErrorCode.limit:
        return ResourceLimitError(
          e.message,
          limit: 'maxBytes',
          cause: e,
          stackTrace: st,
        );
      case PdfBackendErrorCode.unsupported:
        return UnsupportedFormatError(e.message, cause: e, stackTrace: st);
      case PdfBackendErrorCode.unavailable:
        return EngineUnavailableError(e.message, cause: e, stackTrace: st);
      case PdfBackendErrorCode.cancelled:
        return CorruptDocumentError(
          'PDF open was cancelled by the renderer.',
          cause: e,
          stackTrace: st,
        );
      case PdfBackendErrorCode.corrupt:
      case PdfBackendErrorCode.notFound:
      case PdfBackendErrorCode.closed:
      case PdfBackendErrorCode.badArgument:
      case PdfBackendErrorCode.outOfMemory:
      case PdfBackendErrorCode.unknown:
        return CorruptDocumentError(
          'PDF open failed: ${e.message}',
          cause: e,
          stackTrace: st,
        );
    }
  }
}
