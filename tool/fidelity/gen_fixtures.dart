// Generates the synthetic fidelity fixtures in test/fixtures/fidelity/ (the
// features macOS textutil cannot write: tab stops, columns, sections, headers,
// footnotes, floats, table splitting). Written for this repository; run
//
//   dart run tool/fidelity/gen_fixtures.dart
//
// then `tool/fidelity/fidelity.sh refresh <name>` for the rows in corpus.yaml.
import 'dart:io';

import '../../test/engines/office/helpers/odf_writer.dart';
import '../../test/engines/office/helpers/ooxml_zip.dart';
import '../../test/engines/office/helpers/png.dart';

const _out = 'test/fixtures/fidelity';

const _lorem =
    'The quick brown fox jumps over the lazy dog while the five boxing '
    'wizards jump quickly and a pack of liquor jugs sits on the table. ';

String _p(String text, {String ppr = '', String rpr = ''}) =>
    '<w:p>${ppr.isEmpty ? '' : '<w:pPr>$ppr</w:pPr>'}<w:r>'
    '${rpr.isEmpty ? '' : '<w:rPr>$rpr</w:rPr>'}<w:t xml:space="preserve">$text</w:t></w:r></w:p>';

String _run(String text, {String rpr = ''}) =>
    '<w:r>${rpr.isEmpty ? '' : '<w:rPr>$rpr</w:rPr>'}<w:t xml:space="preserve">$text</w:t></w:r>';

String _sect(
  String inner, {
  int w = 12240,
  int h = 15840,
  String? orient,
  int margin = 1440,
  String type = '',
}) =>
    '<w:sectPr>$inner${type.isEmpty ? '' : '<w:type w:val="$type"/>'}'
    '<w:pgSz w:w="$w" w:h="$h"${orient == null ? '' : ' w:orient="$orient"'}/>'
    '<w:pgMar w:top="$margin" w:right="$margin" w:bottom="$margin" '
    'w:left="$margin" w:header="720" w:footer="720"/></w:sectPr>';

void _write(String name, List<int> bytes) {
  File('$_out/$name').writeAsBytesSync(bytes);
  stdout.writeln('wrote $_out/$name');
}

int _emu(double pt) => (pt * 12700).round();

String _anchor(
  String graphic, {
  required double w,
  required double h,
  String relH = 'margin',
  String posH = '<wp:posOffset>0</wp:posOffset>',
  String relV = 'paragraph',
  String posV = '<wp:posOffset>0</wp:posOffset>',
  String wrap = '<wp:wrapSquare wrapText="bothSides"/>',
  bool behind = false,
}) =>
    '<w:r><w:drawing><wp:anchor distT="0" distB="0" distL="114300" distR="114300" '
    'simplePos="0" relativeHeight="1" behindDoc="${behind ? 1 : 0}" locked="0" '
    'layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/>'
    '<wp:positionH relativeFrom="$relH">$posH</wp:positionH>'
    '<wp:positionV relativeFrom="$relV">$posV</wp:positionV>'
    '<wp:extent cx="${_emu(w)}" cy="${_emu(h)}"/>$wrap'
    '<wp:docPr id="1" name="Float"/>$graphic</wp:anchor></w:drawing></w:r>';

const _pic =
    '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
    '<pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="p"/><pic:cNvPicPr/></pic:nvPicPr>'
    '<pic:blipFill><a:blip r:embed="rId5"/></pic:blipFill><pic:spPr/></pic:pic>'
    '</a:graphicData></a:graphic>';

String _box(String paragraphs, String sp) =>
    '<a:graphic><a:graphicData uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape">'
    '<wps:wsp><wps:cNvSpPr txBox="1"/><wps:spPr>$sp</wps:spPr>'
    '<wps:txbx><w:txbxContent>$paragraphs</w:txbxContent></wps:txbx>'
    '<wps:bodyPr/></wps:wsp></a:graphicData></a:graphic>';

String _cell(String text, {String pr = '', int w = 2400, String bold = ''}) =>
    '<w:tc><w:tcPr><w:tcW w:w="$w" w:type="dxa"/>$pr</w:tcPr>'
    '${_p(text, rpr: bold)}</w:tc>';

String _hdr(String text) =>
    '<w:hdr xmlns:w="$wNs">${_p(text, ppr: '<w:jc w:val="center"/>')}</w:hdr>';
String _ftr(String text) =>
    '<w:ftr xmlns:w="$wNs">${_p(text, ppr: '<w:jc w:val="center"/>')}</w:ftr>';

void main() {
  Directory(_out).createSync(recursive: true);

  // --- tabs ---------------------------------------------------------------
  const toc =
      '<w:tabs><w:tab w:val="right" w:leader="dot" w:pos="9360"/></w:tabs>';
  _write(
    'tabs.docx',
    docxOf(
      body: [
        _p('Table of contents', rpr: '<w:b/><w:sz w:val="32"/>'),
        for (final (t, n) in [
          ('Introduction', 1),
          ('Methods and materials', 4),
          ('Results', 12),
          ('Discussion of the findings', 19),
          ('References', 27),
        ])
          '<w:p><w:pPr>$toc</w:pPr>${_run(t)}<w:r><w:tab/></w:r>${_run('$n')}</w:p>',
        _p(''),
        _p('Price list', rpr: '<w:b/>'),
        for (final (t, v) in [
          ('Bolts', '4.50'),
          ('Washers', '12.25'),
          ('Gaskets', '103.00'),
        ])
          '<w:p><w:pPr><w:tabs><w:tab w:val="left" w:pos="2160"/>'
              '<w:tab w:val="decimal" w:leader="hyphen" w:pos="5040"/></w:tabs></w:pPr>'
              '${_run(t)}<w:r><w:tab/></w:r>${_run('each')}<w:r><w:tab/></w:r>${_run(v)}</w:p>',
        _p(''),
        '<w:p><w:pPr><w:tabs><w:tab w:val="center" w:pos="4680"/>'
            '<w:tab w:val="right" w:pos="9360"/></w:tabs></w:pPr>'
            '${_run('Left')}<w:r><w:tab/></w:r>${_run('Centre')}<w:r><w:tab/></w:r>${_run('Right')}</w:p>',
        _p('Default stops:\talpha\tbeta\tgamma'),
      ].join(),
    ),
  );

  // --- runs ---------------------------------------------------------------
  _write(
    'runs.docx',
    docxOf(
      body: [
        _p('Run formatting', rpr: '<w:b/><w:sz w:val="32"/>'),
        '<w:p>${_run('Plain, ')}${_run('highlighted', rpr: '<w:highlight w:val="yellow"/>')}'
            '${_run(', ')}${_run('cyan', rpr: '<w:highlight w:val="cyan"/>')}'
            '${_run(', shaded', rpr: '<w:shd w:val="clear" w:fill="FFCC99"/>')}${_run('.')}</w:p>',
        '<w:p>${_run('Spaced ')}${_run('letters', rpr: '<w:spacing w:val="80"/>')}'
            '${_run(' and ')}${_run('condensed', rpr: '<w:spacing w:val="-15"/>')}${_run(' text.')}</w:p>',
        '<w:p>${_run('Small caps: ')}${_run('Quarterly Report', rpr: '<w:smallCaps/>')}${_run('.')}</w:p>',
        '<w:p>${_run('Water is H')}${_run('2', rpr: '<w:vertAlign w:val="subscript"/>')}'
            '${_run('O, area is m')}${_run('2', rpr: '<w:vertAlign w:val="superscript"/>')}'
            '${_run(', 1')}${_run('st', rpr: '<w:vertAlign w:val="superscript"/>')}${_run(' place.')}</w:p>',
        '<w:p>${_run('Struck ')}${_run('once', rpr: '<w:strike/>')}${_run(' and ')}'
            '${_run('twice', rpr: '<w:dstrike/>')}${_run('.')}</w:p>',
      ].join(),
    ),
  );

  // --- sections -----------------------------------------------------------
  _write(
    'sections.docx',
    docxOf(
      body: [
        _p('Portrait page', rpr: '<w:sz w:val="32"/>'),
        _p(_lorem * 3),
        '<w:p><w:pPr>${_sect('', margin: 1800)}</w:pPr></w:p>',
        _p('Landscape page', rpr: '<w:sz w:val="32"/>'),
        _p(_lorem * 3),
        '<w:p><w:pPr>${_sect('', w: 15840, h: 12240, orient: 'landscape', margin: 720)}</w:pPr></w:p>',
        _p('A5 page'),
        _p(_lorem),
      ].join(),
      sectPr: _sect('', w: 8400, h: 11900, margin: 1080),
    ),
  );

  // --- columns ------------------------------------------------------------
  _write(
    'columns.docx',
    docxOf(
      body: [
        _p('A title across the page', rpr: '<w:b/><w:sz w:val="36"/>'),
        '<w:p><w:pPr>${_sect('')}</w:pPr></w:p>',
        for (var i = 0; i < 14; i++) _p('Paragraph $i. $_lorem$_lorem'),
      ].join(),
      sectPr: _sect(
        '<w:cols w:num="2" w:space="720" w:sep="1"/>',
        type: 'continuous',
      ),
    ),
  );

  // --- headers and footers ------------------------------------------------
  _write(
    'headers.docx',
    docxOf(
      body: [
        for (var i = 0; i < 4; i++) ...[
          _p('Body of page ${i + 1}. $_lorem'),
          if (i < 3) '<w:p><w:r><w:br w:type="page"/></w:r></w:p>',
        ],
      ].join(),
      sectPr: _sect(
        '<w:headerReference w:type="default" r:id="rId10"/>'
        '<w:headerReference w:type="first" r:id="rId11"/>'
        '<w:headerReference w:type="even" r:id="rId12"/>'
        '<w:footerReference w:type="default" r:id="rId13"/>'
        '<w:footerReference w:type="first" r:id="rId14"/><w:titlePg/>',
      ),
      rels: [
        ('rId10', 'header', 'header1.xml'),
        ('rId11', 'header', 'header2.xml'),
        ('rId12', 'header', 'header3.xml'),
        ('rId13', 'footer', 'footer1.xml'),
        ('rId14', 'footer', 'footer2.xml'),
      ],
      extra: {
        'word/header1.xml': _hdr('Odd page header'),
        'word/header2.xml': _hdr('FIRST PAGE HEADER'),
        'word/header3.xml': _hdr('Even page header'),
        'word/footer1.xml': _ftr('Default footer'),
        'word/footer2.xml': _ftr('First page footer'),
        'word/settings.xml':
            '<w:settings xmlns:w="$wNs"><w:evenAndOddHeaders/></w:settings>',
      },
    ),
  );

  // --- footnotes ----------------------------------------------------------
  String ref(int id) =>
      '<w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:footnoteReference w:id="$id"/></w:r>';
  String note(int id, String text) =>
      '<w:footnote w:id="$id"><w:p><w:pPr><w:pStyle w:val="FootnoteText"/></w:pPr>'
      '<w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:footnoteRef/></w:r>'
      '<w:r><w:rPr><w:sz w:val="18"/></w:rPr><w:t xml:space="preserve"> $text</w:t></w:r></w:p></w:footnote>';
  _write(
    'footnotes.docx',
    docxOf(
      body: [
        _p('Footnotes and endnotes', rpr: '<w:b/><w:sz w:val="32"/>'),
        '<w:p>${_run(_lorem)}${ref(1)}${_run(' $_lorem')}${ref(2)}</w:p>',
        '<w:p>${_run(_lorem * 2)}${ref(3)}'
            '<w:r><w:endnoteReference w:id="1"/></w:r></w:p>',
        _p(_lorem * 3),
      ].join(),
      rels: [
        ('rId20', 'footnotes', 'footnotes.xml'),
        ('rId21', 'endnotes', 'endnotes.xml'),
      ],
      extra: {
        'word/footnotes.xml':
            '<w:footnotes xmlns:w="$wNs">${note(1, 'First note: the source of the claim.')}'
            '${note(2, 'Second note, which is long enough to wrap onto a second line of the page foot.')}'
            '${note(3, 'Third note.')}</w:footnotes>',
        'word/endnotes.xml':
            '<w:endnotes xmlns:w="$wNs"><w:endnote w:id="1"><w:p>'
            '<w:r><w:endnoteRef/></w:r><w:r><w:t xml:space="preserve"> An endnote at the end.</w:t></w:r>'
            '</w:p></w:endnote></w:endnotes>',
      },
    ),
  );

  // --- floats and text boxes ----------------------------------------------
  _write(
    'floats.docx',
    docxOf(
      body: [
        '<w:p>${_run('Wrapped text ')}${_anchor(_pic, w: 140, h: 100, posH: '<wp:align>right</wp:align>')}'
            '${_run(_lorem * 4)}</w:p>',
        _p(_lorem * 3),
        '<w:p>${_anchor(_box(_p('A text box with a fill and an outline.'), '<a:solidFill><a:srgbClr val="FFF2CC"/></a:solidFill>'
            '<a:ln w="19050"><a:solidFill><a:srgbClr val="C00000"/></a:solidFill></a:ln>'), w: 220, h: 54, relH: 'page', posH: '<wp:posOffset>${_emu(180)}</wp:posOffset>', relV: 'page', posV: '<wp:posOffset>${_emu(520)}</wp:posOffset>', wrap: '<wp:wrapNone/>')}'
            '${_run('Paragraph that anchors the box. $_lorem')}</w:p>',
        '<w:p>${_anchor(_pic, w: 400, h: 300, relH: 'page', posH: '<wp:align>center</wp:align>', relV: 'page', posV: '<wp:align>center</wp:align>', wrap: '<wp:wrapNone/>', behind: true)}'
            '${_run('Text over a picture behind the text. $_lorem')}</w:p>',
        '<w:p>${_anchor(_pic, w: 300, h: 70, wrap: '<wp:wrapTopAndBottom/>', posH: '<wp:align>center</wp:align>')}${_run('Top and bottom wrap.')}</w:p>',
        _p(_lorem * 2),
      ].join(),
      rels: [('rId5', 'image', 'media/i.png')],
      extra: {'word/media/i.png': solidPng(120, 160, 210, w: 40, h: 30)},
    ),
  );

  // --- tables -------------------------------------------------------------
  const border =
      '<w:tcBorders><w:top w:val="single" w:sz="12" w:color="C00000"/>'
      '<w:left w:val="single" w:sz="4" w:color="000000"/>'
      '<w:bottom w:val="single" w:sz="12" w:color="0070C0"/>'
      '<w:right w:val="single" w:sz="4" w:color="000000"/></w:tcBorders>';
  const plain =
      '<w:tcBorders><w:top w:val="single" w:sz="4"/><w:left w:val="single" w:sz="4"/>'
      '<w:bottom w:val="single" w:sz="4"/><w:right w:val="single" w:sz="4"/></w:tcBorders>';
  final nested =
      '<w:tbl><w:tblGrid><w:gridCol w:w="1100"/><w:gridCol w:w="1100"/></w:tblGrid>'
      '<w:tr>${_cell('n1', w: 1100, pr: plain)}${_cell('n2', w: 1100, pr: plain)}</w:tr></w:tbl>';
  _write(
    'tables.docx',
    docxOf(
      body: [
        _p('Table fidelity', rpr: '<w:b/><w:sz w:val="32"/>'),
        '<w:tbl><w:tblPr><w:jc w:val="center"/></w:tblPr>'
            '<w:tblGrid><w:gridCol w:w="2400"/><w:gridCol w:w="2400"/><w:gridCol w:w="2400"/></w:tblGrid>'
            '<w:tr><w:trPr><w:tblHeader/></w:trPr>${_cell('Item', pr: '$border<w:shd w:val="clear" w:fill="EEEEEE"/>', bold: '<w:b/>')}'
            '${_cell('Qty', pr: '$border<w:shd w:val="clear" w:fill="EEEEEE"/>', bold: '<w:b/>')}'
            '${_cell('Notes', pr: '$border<w:shd w:val="clear" w:fill="EEEEEE"/>', bold: '<w:b/>')}</w:tr>'
            '<w:tr><w:trPr><w:trHeight w:val="1100" w:hRule="atLeast"/></w:trPr>'
            '${_cell('Top', pr: '$plain<w:vAlign w:val="top"/>')}${_cell('Middle', pr: '$plain<w:vAlign w:val="center"/>')}'
            '${_cell('Bottom', pr: '$plain<w:vAlign w:val="bottom"/>')}</w:tr>'
            '<w:tr>${_cell('Merged', pr: '$plain<w:vMerge w:val="restart"/><w:shd w:val="clear" w:fill="FFF2CC"/>')}'
            '${_cell('A', pr: plain)}${_cell('B', pr: plain)}</w:tr>'
            '<w:tr>${_cell('', pr: '$plain<w:vMerge/>')}${_cell('C', pr: plain)}'
            '<w:tc><w:tcPr><w:tcW w:w="2400" w:type="dxa"/>$plain</w:tcPr><w:p/>$nested</w:tc></w:tr></w:tbl>',
        _p('Text after the table.'),
        '<w:tbl><w:tblGrid><w:gridCol w:w="4800"/><w:gridCol w:w="4560"/></w:tblGrid>'
            '<w:tr><w:trPr><w:tblHeader/></w:trPr>${_cell('Repeated header', w: 4800, pr: plain, bold: '<w:b/>')}${_cell('Column two', w: 4560, pr: plain, bold: '<w:b/>')}</w:tr>'
            '${[for (var i = 0; i < 60; i++) '<w:tr>${_cell('Row $i', w: 4800, pr: plain)}${_cell('Value $i', w: 4560, pr: plain)}</w:tr>'].join()}</w:tbl>',
      ].join(),
    ),
  );

  // --- ODT ---------------------------------------------------------------
  _write(
    'tabs.odt',
    odfPackage(
      odtMime,
      content: contentXml(
        '<office:text><text:p text:style-name="Toc">Introduction<text:tab/>1</text:p>'
        '<text:p text:style-name="Toc">Methods and materials<text:tab/>4</text:p>'
        '<text:p text:style-name="Toc">Results<text:tab/>12</text:p>'
        '<text:p text:style-name="Rtl">שלום עולם זו פסקה מימין לשמאל</text:p>'
        '<text:p>H<text:span text:style-name="Sub">2</text:span>O and '
        '<text:span text:style-name="Hl">highlighted</text:span> and '
        '<text:span text:style-name="Caps">small caps</text:span>'
        '<text:note text:note-class="footnote"><text:note-citation>1</text:note-citation>'
        '<text:note-body><text:p>An ODT footnote.</text:p></text:note-body></text:note>.</text:p></office:text>',
        automatic:
            '<style:style style:name="Toc" style:family="paragraph"><style:paragraph-properties>'
            '<style:tab-stops><style:tab-stop style:position="15cm" style:type="right" style:leader-text="."/>'
            '</style:tab-stops></style:paragraph-properties></style:style>'
            '<style:style style:name="Rtl" style:family="paragraph"><style:paragraph-properties style:writing-mode="rl-tb"/></style:style>'
            '<style:style style:name="Sub" style:family="text"><style:text-properties style:text-position="sub 58%"/></style:style>'
            '<style:style style:name="Hl" style:family="text"><style:text-properties fo:background-color="#ffff00"/></style:style>'
            '<style:style style:name="Caps" style:family="text"><style:text-properties fo:font-variant="small-caps"/></style:style>',
      ),
      styles: stylesXml(
        automatic: pageLayout('pm1'),
        master: '<style:master-page style:name="Standard" style:page-layout-name="pm1"/>',
      ),
    ),
  );
}
