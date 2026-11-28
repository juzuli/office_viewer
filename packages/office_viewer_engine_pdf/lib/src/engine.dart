import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:pdfrx/pdfrx.dart';

/// PDFium (pdfrx) engine — register first so Office engines never open PDFs
/// (avoids hard UNO asserts that abort the process).
///
/// Behaviour notes:
///
/// * A missing password and a rejected password both surface as
///   [PasswordRequiredError]; the message says "incorrect" when a password was
///   supplied in [OpenOptions.password] but did not unlock the file.
/// * `renderTile` after the handle was closed (a late tile request from a
///   disposed view) returns a 1x1 transparent tile instead of an error.
/// * Tile `scale` is clamped to 0.05..4.0 and each side of a tile bitmap to
///   2048 px, so the returned [RenderedTile] can be smaller than
///   `region * scale`; callers should size it by its own width/height.
class PdfOfficeEngine implements OfficeEngine {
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
      debugPrint('PdfOfficeEngine: pdfrxFlutterInitialize failed: $e');
    });
  }

  @override
  String get id => 'pdf';

  @override
  bool supports(OfficeFormat format) {
    if (kIsWeb) return false;
    return format == OfficeFormat.pdf;
  }

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    try {
      await _ensureInitialized();
      final PdfDocument doc;
      switch (source) {
        case FileSource(:final path):
          final f = File(path);
          if (!await f.exists()) {
            throw CorruptDocumentError('File not found: $path');
          }
          final len = await f.length();
          if (len > options.maxBytes) {
            throw ResourceLimitError(
              'File exceeds maxBytes ($len > ${options.maxBytes})',
            );
          }
          doc = await PdfDocument.openFile(
            path,
            passwordProvider: createSimplePasswordProvider(options.password),
            firstAttemptByEmptyPassword: options.password == null,
          );
        case BytesSource(:final bytes, :final fileName):
          if (bytes.length > options.maxBytes) {
            throw ResourceLimitError(
              'Bytes exceed maxBytes (${bytes.length} > ${options.maxBytes})',
            );
          }
          doc = await PdfDocument.openData(
            bytes,
            passwordProvider: createSimplePasswordProvider(options.password),
            firstAttemptByEmptyPassword: options.password == null,
            sourceName: fileName ?? 'document.pdf',
          );
      }

      final parts = <PartInfo>[
        for (var i = 0; i < doc.pages.length; i++)
          PartInfo(
            index: i,
            kind: PartKind.page,
            name: 'Page ${i + 1}',
            size: ui.Size(doc.pages[i].width, doc.pages[i].height),
          ),
      ];

      return _PdfDocumentHandle(doc: doc, parts: parts);
    } on OfficeError {
      rethrow;
    } on PdfPasswordException {
      throw _passwordError(options);
    } catch (e) {
      // Fallback for pdfrx versions/backends that report password problems
      // with a plain message instead of PdfPasswordException.
      if (e is! PdfException &&
          e.toString().toLowerCase().contains('password')) {
        throw _passwordError(options);
      }
      throw CorruptDocumentError('PDF open failed: $e');
    }
  }
}

PasswordRequiredError _passwordError(OpenOptions options) =>
    options.password == null
    ? const PasswordRequiredError()
    : const PasswordRequiredError(
        'The password is incorrect. Document is password protected.',
      );

class _PdfDocumentHandle implements OfficeDocumentHandle {
  _PdfDocumentHandle({required this.doc, required this.parts});

  final PdfDocument doc;
  bool _closed = false;

  @override
  OfficeFormat get format => OfficeFormat.pdf;

  @override
  final List<PartInfo> parts;

  @override
  Future<RenderedTile> renderTile(TileRequest request) async {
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

    final image = await page.render(
      x: x,
      y: y,
      width: w,
      height: h,
      fullWidth: fullW,
      fullHeight: fullH,
    );
    if (image == null) {
      // pdfrx returns null when the render was cancelled or the document was
      // disposed meanwhile (close() raced with this request).
      if (_closed) return _transparentTile();
      throw const CorruptDocumentError('PDF render returned null');
    }
    try {
      // pdfrx ≥2 always exposes BGRA8888 buffers.
      final rgba = _bgraToRgba(image.pixels);
      return RenderedTile(rgba: rgba, width: image.width, height: image.height);
    } finally {
      image.dispose();
    }
  }

  @override
  Future<List<SearchHit>> search(String query) async => const [];

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await doc.dispose();
  }

  static final Uint8List _emptyRgba = Uint8List(4);

  static RenderedTile _transparentTile() =>
      RenderedTile(rgba: _emptyRgba, width: 1, height: 1);

  static Uint8List _bgraToRgba(Uint8List bgra) {
    final out = Uint8List(bgra.length);
    for (var i = 0; i < bgra.length; i += 4) {
      out[i] = bgra[i + 2];
      out[i + 1] = bgra[i + 1];
      out[i + 2] = bgra[i];
      out[i + 3] = bgra[i + 3];
    }
    return out;
  }
}
