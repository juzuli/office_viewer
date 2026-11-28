// A tiny OpenDocument package writer for tests: the XML parts are supplied as
// strings, the zip is written with `mimetype` first and stored (as ODF
// requires), so format detection sees it in the file head.
import 'dart:convert';
import 'dart:typed_data';

import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_media.dart'
    show buildStoredZip;

const odfNs =
    'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
    'xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" '
    'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
    'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" '
    'xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" '
    'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" '
    'xmlns:xlink="http://www.w3.org/1999/xlink" '
    'xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" '
    'xmlns:presentation="urn:oasis:names:tc:opendocument:xmlns:presentation:1.0" '
    'xmlns:number="urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0" '
    'office:version="1.2"';

const odtMime = 'application/vnd.oasis.opendocument.text';
const odsMime = 'application/vnd.oasis.opendocument.spreadsheet';
const odpMime = 'application/vnd.oasis.opendocument.presentation';

String _xml(String root, String inner) =>
    '<?xml version="1.0" encoding="UTF-8"?><$root $odfNs>$inner</$root>';

/// `content.xml`: [body] is the content of `office:body`, [automatic] the
/// automatic styles, [fonts] the font declarations.
String contentXml(String body, {String automatic = '', String fonts = ''}) =>
    _xml(
      'office:document-content',
      '<office:font-face-decls>$fonts</office:font-face-decls>'
          '<office:automatic-styles>$automatic</office:automatic-styles>'
          '<office:body>$body</office:body>',
    );

/// `styles.xml`.
String stylesXml({
  String fonts = '',
  String common = '',
  String automatic = '',
  String master = '',
}) => _xml(
  'office:document-styles',
  '<office:font-face-decls>$fonts</office:font-face-decls>'
      '<office:styles>$common</office:styles>'
      '<office:automatic-styles>$automatic</office:automatic-styles>'
      '<office:master-styles>$master</office:master-styles>',
);

/// A page layout and a master page, A4 portrait by default.
String pageLayout(
  String name, {
  String width = '21cm',
  String height = '29.7cm',
  String margin = '2cm',
  String extra = '',
}) =>
    '<style:page-layout style:name="$name">'
    '<style:page-layout-properties fo:page-width="$width" '
    'fo:page-height="$height" fo:margin-top="$margin" '
    'fo:margin-bottom="$margin" fo:margin-left="$margin" '
    'fo:margin-right="$margin"/>$extra</style:page-layout>';

/// The package bytes. [manifestExtra] goes into the manifest (for example an
/// `encryption-data` entry).
Uint8List odfPackage(
  String mime, {
  required String content,
  String? styles,
  Map<String, Uint8List> files = const {},
  String manifestExtra = '',
  bool manifest = true,
  bool withContent = true,
}) {
  final parts = <String, Uint8List>{
    'mimetype': Uint8List.fromList(ascii.encode(mime)),
    if (withContent) 'content.xml': Uint8List.fromList(utf8.encode(content)),
    'styles.xml': ?(styles == null
        ? null
        : Uint8List.fromList(utf8.encode(styles))),
    if (manifest)
      'META-INF/manifest.xml': Uint8List.fromList(
        utf8.encode(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">'
          '<manifest:file-entry manifest:full-path="/" manifest:media-type="$mime"/>'
          '<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>'
          '$manifestExtra</manifest:manifest>',
        ),
      ),
    ...files,
  };
  return buildStoredZip(parts);
}
