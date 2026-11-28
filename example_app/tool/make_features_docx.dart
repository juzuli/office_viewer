// Generates example_app/assets/sample_features.docx: a four-page document with
// a clickable contents page (internal hyperlinks to bookmarks), headings for
// the outline, external links and a word ("needle") to search for.
//
//   cd example_app && dart run tool/make_features_docx.dart
//
// The document is synthetic (no third-party content).

import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:archive/archive.dart';

const _w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const _r =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _pr = 'http://schemas.openxmlformats.org/package/2006/relationships';
const _ct = 'http://schemas.openxmlformats.org/package/2006/content-types';
const _decl = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';

String _p(String text, {String? style, String? bookmark, int id = 0}) =>
    '<w:p>${style == null ? '' : '<w:pPr><w:pStyle w:val="$style"/></w:pPr>'}'
    '${bookmark == null ? '' : '<w:bookmarkStart w:id="$id" w:name="$bookmark"/>'}'
    '<w:r><w:t xml:space="preserve">$text</w:t></w:r>'
    '${bookmark == null ? '' : '<w:bookmarkEnd w:id="$id"/>'}</w:p>';

String _link(String text, {String? anchor, String? rid}) =>
    '<w:p><w:hyperlink ${anchor != null ? 'w:anchor="$anchor"' : 'r:id="$rid"'}>'
    '<w:r><w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr>'
    '<w:t xml:space="preserve">$text</w:t></w:r></w:hyperlink></w:p>';

const _pageBreak = '<w:p><w:r><w:br w:type="page"/></w:r></w:p>';

const _lorem =
    'Lorem ipsum dolor sit amet, consectetur adipiscing elit. The needle in '
    'this paragraph is easy to find with the search bar, and the paragraph '
    'is long enough to wrap onto several lines so that matches across line '
    'breaks can be tried as well.';

void main() {
  final body = StringBuffer()
    ..write(_p('Feature tour', style: 'Title'))
    ..write(_p('Contents', style: 'Heading1'))
    ..write(_link('1. Introduction', anchor: '_Toc1'))
    ..write(_link('2. Details', anchor: '_Toc2'))
    ..write(_link('3. Appendix', anchor: '_Toc3'))
    ..write(_pageBreak)
    ..write(_p('Introduction', style: 'Heading1', bookmark: '_Toc1', id: 1))
    ..write(_p(_lorem))
    ..write(_link('Visit the project site', rid: 'rId10'))
    ..write(_link('Write to the maintainers', rid: 'rId11'))
    ..write(_p(_lorem))
    ..write(_pageBreak)
    ..write(_p('Details', style: 'Heading1', bookmark: '_Toc2', id: 2))
    ..write(_p('Searching', style: 'Heading2'))
    ..write(_p(_lorem))
    ..write(_p('Selecting and copying', style: 'Heading2'))
    ..write(_p(_lorem))
    ..write(_pageBreak)
    ..write(_p('Appendix', style: 'Heading1', bookmark: '_Toc3', id: 3))
    ..write(_p('Last needle on the last page.'));

  const sect =
      '<w:sectPr><w:pgSz w:w="12240" w:h="15840"/>'
      '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" '
      'w:header="720" w:footer="720"/></w:sectPr>';

  const styles =
      '$_decl<w:styles xmlns:w="$_w">'
      '<w:docDefaults><w:rPrDefault><w:rPr><w:sz w:val="24"/></w:rPr></w:rPrDefault>'
      '<w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>'
      '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>'
      '<w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/>'
      '<w:pPr><w:spacing w:after="240"/></w:pPr><w:rPr><w:b/><w:sz w:val="56"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/>'
      '<w:pPr><w:spacing w:before="240" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="36"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/>'
      '<w:pPr><w:spacing w:before="160" w:after="80"/><w:outlineLvl w:val="1"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="28"/></w:rPr></w:style>'
      '</w:styles>';

  String rel(String id, String type, String target, {bool external = false}) =>
      '<Relationship Id="$id" Type="$_r/$type" Target="$target"'
      '${external ? ' TargetMode="External"' : ''}/>';

  final files = <String, String>{
    '[Content_Types].xml':
        '$_decl<Types xmlns="$_ct">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '</Types>',
    '_rels/.rels':
        '$_decl<Relationships xmlns="$_pr">'
        '${rel('rId1', 'officeDocument', 'word/document.xml')}</Relationships>',
    'word/_rels/document.xml.rels':
        '$_decl<Relationships xmlns="$_pr">'
        '${rel('rId1', 'styles', 'styles.xml')}'
        '${rel('rId10', 'hyperlink', 'https://example.com/office_viewer', external: true)}'
        '${rel('rId11', 'hyperlink', 'mailto:maintainers@example.com', external: true)}'
        '</Relationships>',
    'word/styles.xml': styles,
    'word/document.xml':
        '$_decl<w:document xmlns:w="$_w" xmlns:r="$_r"><w:body>$body$sect</w:body></w:document>',
  };

  final archive = Archive();
  for (final e in files.entries) {
    final data = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, data.length, data));
  }
  final bytes = ZipEncoder().encode(archive);
  File('assets/sample_features.docx').writeAsBytesSync(bytes);
  stdout.writeln('wrote assets/sample_features.docx (${bytes.length} bytes)');
}
