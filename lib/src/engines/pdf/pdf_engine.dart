// ignore_for_file: prefer_initializing_formals

import 'dart:async';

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
import 'backend/native_backend.dart';
import 'backend/pdf_backend.dart';
import 'pdf_handle.dart';
import 'pdf_structure.dart';

/// The built-in PDF engine.
///
/// The operating system draws the pages (Android `PdfRenderer`, Apple
/// CoreGraphics) behind a [PdfRenderBackend]; no PDF renderer ships in the
/// package. Structure (text, links, outline, page labels) comes from a
/// [PdfStructureProvider]; until the pure-Dart PDF layer is plugged in every
/// document is render-only.
///
/// Behaviour notes:
///
/// * A missing password is a [PasswordRequiredError]; a password that does
///   not unlock the file is an [IncorrectPasswordError].
/// * Where the OS renderer cannot take a password (Android before 11, or 11-14
///   without SDK extension 13) an encrypted document is opened through
///   [PdfStructureProvider.decryptToPlainPdf]. Without a provider that can do
///   it the result is an [EncryptionUnsupportedError].
/// * `renderTile` after the handle was closed (a late tile request from a
///   disposed view) returns a 1x1 transparent tile instead of an error.
/// * A tile whose side would exceed [pdfMaxTilePixels] is rendered at a lower
///   scale, so a returned tile can be smaller than `region * scale`; callers
///   size it by its own width and height.
/// * Tiles are premultiplied [PixelTile]s: RGBA on Android, BGRA on Apple.
class PdfEngine extends OfficeEngine {
  /// [backend] and [structure] are injectable for tests and for the Dart PDF
  /// layer; the defaults are the native backend and no structure.
  PdfEngine({
    PdfRenderBackend? backend,
    PdfStructureProvider structure = PdfStructureProvider.none,
  }) : _backend = backend,
       _structure = structure;

  PdfRenderBackend? _backend;
  final PdfStructureProvider _structure;

  PdfRenderBackend get _native => _backend ??= NativePdfBackend();

  @override
  String get id => 'pdf';

  @override
  Set<OfficeFormat> get formats => const {OfficeFormat.pdf};

  /// True when an OS backend exists: Android, iOS and macOS. (Windows and web
  /// backends follow; Linux has no OS renderer.)
  @override
  bool get isAvailable =>
      _backend != null ||
      (!kIsWeb &&
          const {
            TargetPlatform.android,
            TargetPlatform.iOS,
            TargetPlatform.macOS,
          }.contains(defaultTargetPlatform));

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

    final PdfBackendCapabilities caps;
    try {
      caps = await backend.capabilities();
    } on PdfBackendException catch (e, st) {
      throw _mapOpenError(e, st, hasPassword: options.password != null);
    }
    options.cancel.throwIfCancelled();

    late PdfOpenedDocument opened;
    Uint8List? plainBytes;
    try {
      try {
        opened = await backend.openDocument(
          path: path,
          bytes: bytes,
          password: options.password,
          maxBytes: options.maxBytes,
        );
      } on PdfBackendException catch (e, st) {
        // Without native password support the backend can only say "may need
        // a password" (it also says so for a file that merely mentions
        // /Encrypt, or whose user password is empty): the Dart layer decrypts
        // and rewrites the file instead. With no password given it is asked
        // to try the empty one, which opens owner-only documents silently.
        final password = options.password;
        if (e.code != PdfBackendErrorCode.passwordRequired ||
            caps.supportsNativePassword) {
          rethrow;
        }
        try {
          plainBytes = await _structure.decryptToPlainPdf(
            source,
            password ?? '',
            cancel: options.cancel,
          );
        } on IncorrectPasswordError {
          // The empty password does not unlock it: ask the user.
          if (password == null) throw const PasswordRequiredError();
          rethrow;
        }
        if (plainBytes == null) {
          if (password == null) throw const PasswordRequiredError();
          throw EncryptionUnsupportedError(
            'This device cannot open password-protected PDFs yet: the '
            'operating system renderer has no password support here.',
            cause: e,
            stackTrace: st,
          );
        }
        opened = await backend.openDocument(
          bytes: plainBytes,
          maxBytes: options.maxBytes,
        );
      }
    } on PdfBackendException catch (e, st) {
      throw _mapOpenError(e, st, hasPassword: options.password != null);
    }

    if (options.cancel.isCancelled) {
      await _discard(backend, opened.docId);
      throw const OperationCancelledException();
    }

    final nativeParts = <PartInfo>[
      for (var i = 0; i < opened.pageSizes.length; i++)
        PartInfo(index: i, kind: PartKind.page, size: opened.pageSizes[i]),
    ];

    PdfStructure? structure;
    try {
      structure = await _structure.open(
        source,
        nativeParts,
        password: options.password,
        plainBytes: plainBytes,
        options: options,
      );
    } on OperationCancelledException {
      await _discard(backend, opened.docId);
      rethrow;
    } catch (e, st) {
      // Structure must never stop a document from rendering.
      debugPrint('PdfEngine: structure layer failed, render-only: $e\n$st');
    }

    var parts = nativeParts;
    if (structure != null) {
      final refined = structure.refineParts(nativeParts);
      if (refined.length == nativeParts.length) {
        parts = refined;
      } else {
        debugPrint(
          'PdfEngine: structure reported ${refined.length} pages, the '
          'renderer ${nativeParts.length}; keeping the renderer pages.',
        );
      }
    }

    if (options.cancel.isCancelled) {
      await structure?.dispose();
      await _discard(backend, opened.docId);
      throw const OperationCancelledException();
    }

    return PdfDocumentHandle(
      backend: backend,
      docId: opened.docId,
      parts: parts,
      maxConcurrentRenders: caps.maxConcurrentRenders,
      structure: structure,
    );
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
