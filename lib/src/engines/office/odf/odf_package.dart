import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../../../errors.dart';
import '../../../format.dart';
import '../container/zip_index.dart';
import '../limits.dart';
import '../ooxml/xml/guarded_parse.dart';
import 'odf_common.dart';

/// What an OpenDocument package holds.
enum OdfKind {
  text(OfficeFormat.odt),
  spreadsheet(OfficeFormat.ods),
  presentation(OfficeFormat.odp);

  const OdfKind(this.format);

  final OfficeFormat format;
}

/// An OpenDocument package (ODF 1.2 / 1.3 `.odt`, `.ods`, `.odp`) read through
/// a [ZipIndex].
///
/// * `mimetype` names the type (`application/vnd.oasis.opendocument.text`,
///   `...spreadsheet`, `...presentation`, and their `-template` forms); the
///   file name is the fallback. Drawings, charts, formulas and databases are
///   [UnsupportedFormatError].
/// * `META-INF/manifest.xml` is read for encryption: any entry with an
///   `encryption-data` element makes the package [EncryptionUnsupportedError]
///   (ODF's password scheme is not implemented).
/// * `content.xml` and `styles.xml` are parsed once (depth and element
///   guarded). A package without `content.xml` is corrupt.
class OdfPackage {
  OdfPackage._(this.zip, this.limits, this.kind, this.content, this.styles);

  final ZipIndex zip;
  final ResourceLimits limits;
  final OdfKind kind;

  /// `office:document-content`.
  final XmlDocument content;

  /// `office:document-styles`, or null when the package has none.
  final XmlDocument? styles;

  final List<String> warnings = [];

  /// Opens [zip]. [fileName] only decides when `mimetype` is missing.
  static OdfPackage open(
    ZipIndex zip, {
    required ResourceLimits limits,
    String? fileName,
  }) {
    final kind = _kindOf(zip, fileName);
    _rejectEncryption(zip, limits);
    final contentBytes = zip.read('content.xml');
    if (contentBytes == null) {
      throw const CorruptDocumentError(
        'The OpenDocument package has no content.xml.',
      );
    }
    final content = _parse(contentBytes, limits, 'content.xml');
    final stylesBytes = zip.read('styles.xml');
    final styles = stylesBytes == null
        ? null
        : _parse(stylesBytes, limits, 'styles.xml');
    return OdfPackage._(zip, limits, kind, content, styles);
  }

  /// Whether [zip] looks like an OpenDocument package: the first entry is a
  /// `mimetype` file (the ODF rule) or the entry exists with an ODF value.
  static bool looksLikeOdf(ZipIndex zip) {
    if (!zip.contains('mimetype')) return false;
    final info = zip.info('mimetype');
    if (info == null || info.size > 256) return false;
    try {
      final text = utf8.decode(zip.read('mimetype') ?? Uint8List(0));
      return text.trim().startsWith('application/vnd.oasis.opendocument.');
    } on Object {
      return false;
    }
  }

  static OdfKind _kindOf(ZipIndex zip, String? fileName) {
    String? mime;
    if (zip.contains('mimetype')) {
      final bytes = zip.read('mimetype');
      if (bytes != null && bytes.length <= 256) {
        mime = utf8.decode(bytes, allowMalformed: true).trim();
      }
    }
    if (mime != null &&
        mime.startsWith('application/vnd.oasis.opendocument.')) {
      final t = mime.substring('application/vnd.oasis.opendocument.'.length);
      if (t == 'text' || t == 'text-template') return OdfKind.text;
      if (t == 'spreadsheet' || t == 'spreadsheet-template') {
        return OdfKind.spreadsheet;
      }
      if (t == 'presentation' || t == 'presentation-template') {
        return OdfKind.presentation;
      }
      throw UnsupportedFormatError(
        'OpenDocument ${t.split('-').first} files are not supported.',
      );
    }
    switch (OfficeFormat.fromName(fileName)) {
      case OfficeFormat.odt:
        return OdfKind.text;
      case OfficeFormat.ods:
        return OdfKind.spreadsheet;
      case OfficeFormat.odp:
        return OdfKind.presentation;
      default:
        throw const UnsupportedFormatError(
          'The package is not an OpenDocument file (no valid mimetype).',
        );
    }
  }

  static void _rejectEncryption(ZipIndex zip, ResourceLimits limits) {
    final bytes = zip.read('META-INF/manifest.xml');
    if (bytes == null) return;
    final XmlDocument doc;
    try {
      doc = _parse(bytes, limits, 'META-INF/manifest.xml');
    } on CorruptDocumentError {
      return; // a broken manifest is not a reason to refuse the document
    }
    for (final e in doc.descendants.whereType<XmlElement>()) {
      if (e.name.local == 'encryption-data') {
        throw const EncryptionUnsupportedError(
          'Encrypted OpenDocument files are not supported.',
        );
      }
    }
  }

  static XmlDocument _parse(
    Uint8List bytes,
    ResourceLimits limits,
    String name,
  ) {
    try {
      return parseXmlGuarded(bytes, limits, name: name);
    } on XmlException catch (e) {
      throw CorruptDocumentError('$name is not valid XML.', cause: e);
    }
  }

  /// The root element of `office:document-content`.
  XmlElement get contentRoot => content.rootElement;

  /// `office:body/office:<type>` of the content part.
  XmlElement? get bodyElement {
    final body = oKid(contentRoot, 'body');
    return body == null ? null : oKids(body).firstOrNull;
  }
}
