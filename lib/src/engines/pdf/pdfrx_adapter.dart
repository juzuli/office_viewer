import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../api/cancellation.dart';
import '../../api/engine.dart';
import '../../api/handle.dart';
import '../../api/open_options.dart';
import '../../api/parts.dart';
import '../../api/tiles.dart';
import '../../errors.dart';
import '../../format.dart';
import '../../io/source_reader.dart';
import '../../source.dart';

/// The built-in PDF engine.
///
/// **Temporary.** This adapter renders with pdfrx/PDFium behind the final
/// engine API so `0.1.0-dev.1` works end to end. It is replaced in P4 by the
/// OS-renderer backends plus the pure-Dart PDF layer, and the `pdfrx`
/// dependency is removed with it.
///
/// Behaviour notes:
///
/// * A missing password is a [PasswordRequiredError]; a supplied password
///   that does not unlock the file is an [IncorrectPasswordError].
/// * `renderTile` after the handle was closed (a late tile request from a
///   disposed view) returns a 1x1 transparent tile instead of an error.
/// * Tile `scale` is clamped to 0.05..4.0 and each side of a tile bitmap to
///   2048 px, so the returned tile can be smaller than `region * scale`;
///   callers should size it by its own width/height.
/// * Tiles are [PixelTile]s in BGRA premultiplied order (what PDFium
///   produces), uploaded without any per-pixel work.
class PdfEngine extends OfficeEngine {
  static Future<void>? _initialized;

  /// Initialises pdfrx (cache directory, asset loader, PDFium) once, lazily,
  /// before the first open. Concurrent opens share one initialisation.
  ///
  /// A failed initialisation (for example an embedder without the
  /// `path_provider` plugin) is logged and not cached: opening still works
  /// because pdfrx's engine initialises PDFium itself, and the next open
  /// retries.
  static Future<void> _ensureInitialized() {
    return _initialized ??= pdfrxFlutterInitialize().catchError((Object e) {
      _initialized = null;
      debugPrint('PdfEngine: pdfrxFlutterInitialize failed: $e');
    });
  }

  @override
  String get id => 'pdf';

  @override
  Set<OfficeFormat> get formats => const {OfficeFormat.pdf};

  @override
  bool get isAvailable => !kIsWeb;

  @override
  Future<void> warmUp() => _ensureInitialized();

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    try {
      await _ensureInitialized();
      options.cancel.throwIfCancelled();
      final PdfDocument doc;
      // Passwords are tried exactly once: pdfrx re-asks the provider until it
      // returns null, so a rejected password must not be offered again.
      final provider = createSimplePasswordProvider(options.password);
      switch (source) {
        case FileSource(:final path):
          // Validates the path, size and readability with typed errors.
          await readSourceHead(source, length: 8, options: options);
          final len = await File(path).length();
          if (len > options.maxBytes) {
            throw ResourceLimitError(
              'Document exceeds maxBytes ($len > ${options.maxBytes}).',
              limit: 'maxBytes',
              actual: len,
              max: options.maxBytes,
            );
          }
          doc = await PdfDocument.openFile(
            path,
            passwordProvider: provider,
            firstAttemptByEmptyPassword: options.password == null,
          );
        case BytesSource(:final bytes, :final fileName):
          // Enforces maxBytes and rejects empty input with typed errors.
          await readSourceBytes(source, options: options);
          doc = await PdfDocument.openData(
            bytes,
            passwordProvider: provider,
            firstAttemptByEmptyPassword: options.password == null,
            sourceName: fileName ?? 'document.pdf',
          );
      }

      final handle = PdfDocumentHandle._(
        doc: doc,
        parts: [
          for (var i = 0; i < doc.pages.length; i++)
            PartInfo(
              index: i,
              kind: PartKind.page,
              name: 'Page ${i + 1}',
              size: ui.Size(doc.pages[i].width, doc.pages[i].height),
            ),
        ],
      );
      if (options.cancel.isCancelled) {
        await handle.close();
        throw const OperationCancelledException();
      }
      return handle;
    } on OfficeError {
      rethrow;
    } on OperationCancelledException {
      rethrow;
    } on PdfPasswordException catch (e, st) {
      throw _passwordError(options, e, st);
    } catch (e, st) {
      // Fallback for pdfrx versions/backends that report password problems
      // with a plain message instead of PdfPasswordException.
      if (e is! PdfException &&
          e.toString().toLowerCase().contains('password')) {
        throw _passwordError(options, e, st);
      }
      throw CorruptDocumentError(
        'PDF open failed: $e',
        cause: e,
        stackTrace: st,
      );
    }
  }
}

OfficeError _passwordError(OpenOptions options, Object cause, StackTrace st) =>
    options.password == null
    ? const PasswordRequiredError()
    : const IncorrectPasswordError(
        'The password is incorrect. Document is password protected.',
      );

/// An opened PDF (pdfrx document).
class PdfDocumentHandle extends OfficeDocumentHandle {
  PdfDocumentHandle._({required this.doc, required this.parts});

  final PdfDocument doc;
  bool _closed = false;

  @override
  OfficeFormat get format => OfficeFormat.pdf;

  @override
  final List<PartInfo> parts;

  @override
  Set<OfficeCapability> get capabilities => const {
    OfficeCapability.cancellation,
    OfficeCapability.renderPriority,
  };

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
    if (request.partIndex < 0 || request.partIndex >= doc.pages.length) {
      throw CorruptDocumentError('Bad page index ${request.partIndex}');
    }

    final page = doc.pages[request.partIndex];
    final scale = request.scale.clamp(0.05, 4.0);
    final fullW = math.max(1.0, page.width * scale);
    final fullH = math.max(1.0, page.height * scale);

    var x = (request.region.left * scale).floor();
    var y = (request.region.top * scale).floor();
    var w = (request.region.width * scale).ceil().clamp(1, 2048);
    var h = (request.region.height * scale).ceil().clamp(1, 2048);

    if (x < 0) {
      w += x;
      x = 0;
    }
    if (y < 0) {
      h += y;
      y = 0;
    }
    if (x >= fullW || y >= fullH || w <= 0 || h <= 0) {
      return _transparentTile();
    }
    w = math.min(w, (fullW - x).ceil());
    h = math.min(h, (fullH - y).ceil());

    final token = page.createCancellationToken();
    final removeListener = cancel?.addListener(token.cancel);
    try {
      final image = await page.render(
        x: x,
        y: y,
        width: w,
        height: h,
        fullWidth: fullW,
        fullHeight: fullH,
        flags: PdfPageRenderFlags.premultipliedAlpha,
        cancellationToken: token,
        priority: switch (request.priority) {
          TilePriority.visible => PdfPageRenderPriority.high,
          TilePriority.nearby => PdfPageRenderPriority.normal,
          TilePriority.prefetch ||
          TilePriority.thumbnail => PdfPageRenderPriority.low,
        },
      );
      if (image == null) {
        // pdfrx returns null when the render was cancelled or the document was
        // disposed meanwhile (close() raced with this request).
        cancel?.throwIfCancelled();
        if (_closed) return _transparentTile();
        throw const CorruptDocumentError('PDF render returned null');
      }
      try {
        // The pixel buffer can be native memory freed by dispose(): copy it
        // (one memcpy), no per-pixel loop.
        final pixels = Uint8List.fromList(image.pixels);
        if (cancel?.isCancelled ?? false) cancel!.throwIfCancelled();
        return PixelTile(
          pixels: pixels,
          width: image.width,
          height: image.height,
          format: TilePixelFormat.bgra8888,
        );
      } finally {
        image.dispose();
      }
    } finally {
      removeListener?.call();
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await doc.dispose();
  }

  static final Uint8List _emptyPixel = Uint8List(4);

  static RenderedTile _transparentTile() =>
      PixelTile(pixels: _emptyPixel, width: 1, height: 1);
}
