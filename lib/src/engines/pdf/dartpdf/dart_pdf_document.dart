import 'dart:typed_data';
import 'dart:ui' show Size;

import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/text.dart';
import '../../../errors.dart';
import 'file.dart';
import 'filters/flate.dart';
import 'objects.dart';
import 'structure/annotations.dart';
import 'structure/names.dart';
import 'structure/outline.dart';
import 'structure/page_labels.dart';
import 'structure/page_tree.dart';
import 'text/interpreter.dart';
import 'text/layout.dart';
import 'writer/pdf_writer.dart';

export 'objects.dart' show PdfLimits;

/// Geometry and labelling of one page, in part points (top-left origin,
/// after `/Rotate`; `/UserUnit` is reported in [userUnit] but does not scale
/// the size). Plain data: safe to send across isolates.
final class DartPdfPageInfo {
  const DartPdfPageInfo({
    required this.index,
    required this.width,
    required this.height,
    required this.rotation,
    required this.mediaBox,
    required this.visibleBox,
    required this.userUnit,
    required this.label,
    required this.partMatrix,
  });

  final int index;
  final double width;
  final double height;

  /// 0, 90, 180 or 270.
  final int rotation;

  /// `[x0, y0, x1, y1]` in default user space.
  final List<double> mediaBox;

  /// CropBox clipped to the MediaBox (or the MediaBox).
  final List<double> visibleBox;
  final double userUnit;

  /// The page label (`"iv"`, `"A-3"`), or the 1-based number when the
  /// document has no labels.
  final String label;

  /// Affine matrix `[a, b, c, d, e, f]` from default user space to part
  /// points: `x' = a*x + c*y + e`, `y' = b*x + d*y + f`.
  final List<double> partMatrix;

  Size get size => Size(width, height);
}

/// A parsed PDF with structure, links, outline, text and decrypt-rewrite.
///
/// Create it inside the isolate that uses it (the instance is not sendable);
/// everything it returns is plain data and can be sent back.
final class DartPdfDocument {
  DartPdfDocument._(this._file, this._pages, this._labels);

  final PdfFile _file;
  final List<PdfPage> _pages;
  final PageLabels _labels;
  final FontCache _fonts = FontCache();
  Destinations? _dests;
  List<OutlineNode>? _outline;
  List<DartPdfPageInfo>? _infos;
  final Map<int, PartText> _textCache = {};
  final Map<int, List<PartLink>> _linkCache = {};

  /// Opens [bytes]. Throws only [OfficeError]s: [CorruptDocumentError],
  /// [PasswordRequiredError], [IncorrectPasswordError],
  /// [EncryptionUnsupportedError] or [ResourceLimitError].
  static DartPdfDocument open(
    Uint8List bytes, {
    String? password,
    PdfLimits limits = PdfLimits.defaults,
  }) {
    final file = PdfFile.open(bytes, password: password, limits: limits);
    try {
      final pages = readPages(file);
      if (pages.isEmpty) {
        throw const CorruptDocumentError('The PDF has no readable pages.');
      }
      final labels = PageLabels.read(file);
      return DartPdfDocument._(file, pages, labels);
    } on OfficeError {
      rethrow;
    } on PdfLimitException catch (e) {
      throw ResourceLimitError(e.message, cause: e);
    } on Object catch (e, s) {
      throw CorruptDocumentError(
        'Could not read the PDF page tree.',
        cause: e,
        stackTrace: s,
      );
    }
  }

  int get pageCount => _pages.length;

  /// Whether the file was encrypted (it was opened transparently or with
  /// the password).
  bool get isEncrypted => _file.isEncrypted;

  /// Whether the cross-reference table had to be rebuilt by scanning.
  bool get wasRepaired => _file.wasRepaired;

  /// False when the file's permission bits forbid copying text.
  bool get canCopyText => _file.security?.canCopy ?? true;

  /// Document information (`/Info`: Title, Author, ...) as decoded text.
  Map<String, String> get info {
    final d = _file.dictOf(_file.trailer['Info']);
    if (d == null) return const {};
    final out = <String, String>{};
    for (final k in const [
      'Title',
      'Author',
      'Subject',
      'Keywords',
      'Creator',
      'Producer',
    ]) {
      final v = _file.textOf(d[k]);
      if (v != null) out[k] = v;
    }
    return out;
  }

  /// The `/P` permission value of an encrypted file, else null.
  int? get permissions => _file.security?.permissions;

  List<DartPdfPageInfo> get pages => _infos ??= [
    for (final p in _pages)
      DartPdfPageInfo(
        index: p.index,
        width: p.width,
        height: p.height,
        rotation: p.rotation,
        mediaBox: p.mediaBox,
        visibleBox: p.box,
        userUnit: p.userUnit,
        label: _labels.labelFor(p.index),
        partMatrix: p.toPartMatrix,
      ),
  ];

  List<Size> get pageSizes => [for (final p in _pages) Size(p.width, p.height)];

  List<String> get labels => [for (final p in pages) p.label];

  Destinations get _destinations => _dests ??= Destinations(_file, _pages);

  /// The outline tree (empty when the document has none).
  List<OutlineNode> get outline {
    final cached = _outline;
    if (cached != null) return cached;
    final r = _guard<List<OutlineNode>>(
      () => readOutline(_file, _destinations),
      const <OutlineNode>[],
    );
    _outline = r;
    return r;
  }

  /// Link annotations of page [index] (part points).
  List<PartLink> links(int index) {
    if (index < 0 || index >= _pages.length) return const [];
    return _linkCache[index] ??= _guard<List<PartLink>>(
      () => readLinks(_file, _pages[index], _destinations),
      const <PartLink>[],
    );
  }

  /// Resolves the named destination [name] (the `/Dests` name tree or the
  /// legacy catalog dictionary) to a position, or null when it is unknown or
  /// does not point at a page of this document.
  PartTarget? resolveNamed(String name) => _guard<PartTarget?>(() {
    final v = _destinations.lookup(name);
    if (v == null) return null;
    final t = _destinations.resolveDest(v);
    return t is PartTarget ? t : null;
  }, null);

  /// Drops the text and link caches (memory pressure).
  void trimCaches() {
    _textCache.clear();
    _linkCache.clear();
  }

  /// The text of page [index] with per-character boxes (part points).
  /// Pages without text (scans) give an empty [PartText]. Cached (small LRU).
  PartText text(int index) {
    if (index < 0 || index >= _pages.length) return PartText.empty(index);
    final hit = _textCache.remove(index);
    if (hit != null) {
      _textCache[index] = hit;
      return hit;
    }
    final t = _guard(
      () => layoutText(index, extractGlyphs(_file, _pages[index], _fonts)),
      PartText.empty(index),
    );
    _textCache[index] = t;
    while (_textCache.length > 8) {
      _textCache.remove(_textCache.keys.first);
    }
    return t;
  }

  /// The document rewritten without encryption (all objects decrypted,
  /// object streams expanded, a fresh xref). Throws [CorruptDocumentError]
  /// if rewriting fails.
  Uint8List decryptedBytes() {
    try {
      return writeDecrypted(_file);
    } on OfficeError {
      rethrow;
    } on PdfLimitException catch (e) {
      throw ResourceLimitError(e.message, cause: e);
    } on Object catch (e, s) {
      throw CorruptDocumentError(
        'Could not rewrite the PDF.',
        cause: e,
        stackTrace: s,
      );
    }
  }

  T _guard<T>(T Function() body, T fallback) {
    try {
      return body();
    } on PdfLimitException catch (e) {
      throw ResourceLimitError(e.message, cause: e);
    } on OfficeError {
      rethrow;
    } on Object {
      // Damaged page content or structure: soft-fail to "nothing".
      return fallback;
    }
  }
}
