import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/odf/odf_package.dart';
import 'package:office_viewer/src/engines/office/odf/odt_to_ir.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';

import '../helpers/odf_writer.dart';
import '../helpers/png.dart';

DocxDocument _convert(Uint8List bytes) {
  final zip = ZipIndex.parse(bytes);
  return OdtConverter(OdfPackage.open(zip, limits: zip.limits)).convert();
}

String _text(DocParagraph p) => p.runs.map((r) {
  if (r.tab) return '\t';
  if (r.brKind == DocBreakKind.line) return '\n';
  if (r.field != null) return '{${r.field!.instruction}}';
  return r.text;
}).join();

List<DocParagraph> _paras(List<DocBodyBlock> b) => [
  for (final x in b)
    if (x is DocParagraph) x,
];

Uint8List _odt(
  String body, {
  String automatic = '',
  String? styles,
  Map<String, Uint8List> files = const {},
}) => odfPackage(
  odtMime,
  content: contentXml(body, automatic: automatic),
  styles: styles,
  files: files,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('textutil sample (real ODT writer output)', () {
    final bytes = File('test/fixtures/odf/sample.odt').readAsBytesSync();

    test('text, styles, links, list items and the table', () {
      final doc = _convert(bytes);
      final paras = _paras(doc.body);
      expect(_text(paras.first), 'Quarterly Notes');
      expect(paras.first.runs.first.style.fontSizePt, 32);
      expect(paras.first.runs.first.style.bold, isTrue);
      final intro = paras[1];
      expect(intro.runs.any((r) => r.style.italic && r.text == 'italic'), true);
      expect(intro.runs.any((r) => r.style.underline), isTrue);
      expect(
        intro.runs.any(
          (r) => r.style.color.toARGB32() == 0xFFBE0004 && r.text == 'red',
        ),
        isTrue,
      );
      final link = intro.runs.firstWhere((r) => r.link != null);
      expect(link.link, 'https://example.com/report');
      expect(link.text, 'link to a report');
      // Whitespace: no doubled spaces (`text:s` stands for one).
      expect(_text(intro), isNot(contains('  ')));

      expect(
        paras.map(_text),
        containsAll(['Revenue grew twelve percent', 'First step']),
      );
      final centered = paras.firstWhere(
        (p) => _text(p).startsWith('A centered'),
      );
      expect(centered.paraStyle.alignment.name, 'center');
      expect(_text(centered), contains('café — and a euro sign: €5.'));

      final table = doc.body.whereType<DocTable>().single;
      expect(table.rows, hasLength(4));
      expect(table.rows.first.cells, hasLength(3));
      expect(_text(table.rows[1].cells[1].blocks.first as DocParagraph), '120');
      expect(table.columnWidthsPt, hasLength(3));
    });

    test('page layout comes from the master page', () {
      final doc = _convert(bytes);
      final s = doc.sections.single;
      expect(s.pageWidthPt, closeTo(612, 1));
      expect(s.pageHeightPt, closeTo(792, 1));
      expect(s.contentLeftPt, greaterThan(20));
    });

    test('opens through the engine as an odt handle', () async {
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(bytes, fileName: 'sample.odt'),
      );
      expect(h.format, OfficeFormat.odt);
      expect(h.parts, isNotEmpty);
      await h.close();
    });
  });

  group('structure', () {
    test('headings carry outline levels; default outline level applies', () {
      final doc = _convert(
        _odt(
          '<office:text>'
          '<text:h text:outline-level="1">Title</text:h>'
          '<text:h text:outline-level="2" text:style-name="H">Sub</text:h>'
          '<text:p>Body</text:p></office:text>',
          automatic:
              '<style:style style:name="H" style:family="paragraph">'
              '<style:text-properties fo:font-size="18pt" fo:font-weight="bold"/>'
              '</style:style>',
        ),
      );
      final p = _paras(doc.body);
      expect(p.map((x) => x.pStyleId), ['Heading1', 'Heading2', null]);
      expect(p[1].runs.first.style.fontSizePt, 18);
      expect(p[1].runs.first.style.bold, isTrue);
    });

    test('whitespace follows the ODF rules', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>  leading   and\n trailing   '
          'x<text:s text:c="3"/>y<text:tab/>z<text:line-break/>w  </text:p>'
          '</office:text>',
        ),
      );
      expect(
        _text(_paras(doc.body).single),
        'leading and trailing x   y\tz\nw',
      );
    });

    test('text styles: automatic over common, parents, transforms', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p text:style-name="P"><text:span '
          'text:style-name="Strong">bold </text:span><text:span '
          'text:style-name="T1">auto</text:span> plain</text:p></office:text>',
          automatic:
              '<style:style style:name="P" style:family="paragraph">'
              '<style:text-properties fo:font-size="14pt" fo:color="#112233"/>'
              '</style:style>'
              '<style:style style:name="T1" style:family="text" '
              'style:parent-style-name="Strong"><style:text-properties '
              'fo:font-style="italic" style:text-underline-style="solid" '
              'fo:text-transform="uppercase"/></style:style>',
          styles: stylesXml(
            fonts: '<style:font-face style:name="Lib" svg:font-family="&apos;Liberation Sans&apos;"/>',
            common:
                '<style:default-style style:family="paragraph">'
                '<style:text-properties style:font-name="Lib" fo:font-size="11pt"/>'
                '</style:default-style>'
                '<style:style style:name="Strong" style:family="text">'
                '<style:text-properties fo:font-weight="bold"/></style:style>',
          ),
        ),
      );
      final runs = _paras(doc.body).single.runs;
      expect(runs[0].style.bold, isTrue);
      expect(runs[0].style.fontSizePt, 14);
      expect(runs[0].style.fontFamily, 'Liberation Sans');
      expect(runs[0].style.color.toARGB32(), 0xFF112233);
      expect(runs[1].style.bold && runs[1].style.italic, isTrue);
      expect(runs[1].style.underline, isTrue);
      expect(runs[2].style.bold, isFalse);
      expect(runs[2].text, ' plain');
    });

    test('bullet and numbered lists, nesting, start values', () {
      final doc = _convert(
        _odt(
          '<office:text>'
          '<text:list text:style-name="Num">'
          '<text:list-item><text:p>one</text:p>'
          '<text:list><text:list-item><text:p>one-a</text:p></text:list-item>'
          '<text:list-item><text:p>one-b</text:p></text:list-item></text:list>'
          '</text:list-item>'
          '<text:list-item><text:p>two</text:p></text:list-item>'
          '<text:list-item text:start-value="7"><text:p>seven</text:p></text:list-item>'
          '</text:list>'
          '<text:list text:style-name="Bul"><text:list-item><text:p>dot</text:p>'
          '</text:list-item></text:list></office:text>',
          automatic:
              '<text:list-style style:name="Num">'
              '<text:list-level-style-number text:level="1" style:num-suffix="." '
              'style:num-format="1"><style:list-level-properties '
              'text:list-level-position-and-space-mode="label-alignment">'
              '<style:list-level-label-alignment fo:margin-left="1cm" '
              'fo:text-indent="-0.5cm"/></style:list-level-properties>'
              '</text:list-level-style-number>'
              '<text:list-level-style-number text:level="2" style:num-suffix=")" '
              'style:num-format="a"><style:list-level-properties '
              'text:list-level-position-and-space-mode="label-alignment">'
              '<style:list-level-label-alignment fo:margin-left="2cm" '
              'fo:text-indent="-0.5cm"/></style:list-level-properties>'
              '</text:list-level-style-number></text:list-style>'
              '<text:list-style style:name="Bul">'
              '<text:list-level-style-bullet text:level="1" text:bullet-char="•"/>'
              '</text:list-style>',
        ),
      );
      final p = _paras(doc.body);
      expect(p.map((x) => x.listLabel), ['1.', 'a)', 'b)', '2.', '7.', '•']);
      expect(p.every((x) => x.isList), isTrue);
      expect(p[0].ilvl, 0);
      expect(p[1].ilvl, 1);
      expect(p[0].paraStyle.indentLeftPt, closeTo(28.35, 0.1));
      expect(p[0].paraStyle.indentFirstPt, closeTo(-14.17, 0.1));
      expect(p[0].numId, p[3].numId);
      expect(p[5].numId, isNot(p[0].numId));
    });

    test('page breaks: break-before and break-after', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>a</text:p><text:p text:style-name="B">b</text:p>'
          '<text:p text:style-name="A">c</text:p><text:p>d</text:p></office:text>',
          automatic:
              '<style:style style:name="B" style:family="paragraph">'
              '<style:paragraph-properties fo:break-before="page"/></style:style>'
              '<style:style style:name="A" style:family="paragraph">'
              '<style:paragraph-properties fo:break-after="page"/></style:style>',
        ),
      );
      expect(_paras(doc.body).map((p) => p.pageBreakBefore), [
        false,
        true,
        false,
        true,
      ]);
    });

    test('master pages: sizes, margins, header/footer, section breaks', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>first</text:p>'
          '<text:p text:style-name="Land">landscape</text:p>'
          '<text:p>still landscape</text:p></office:text>',
          automatic:
              '<style:style style:name="Land" style:family="paragraph" '
              'style:master-page-name="Wide"/>',
          styles: stylesXml(
            automatic:
                pageLayout(
                  'pm1',
                  extra:
                      '<style:header-style><style:header-footer-properties '
                      'fo:min-height="1cm" fo:margin-bottom="0.2cm"/></style:header-style>',
                ) +
                pageLayout('pm2', width: '29.7cm', height: '21cm'),
            master:
                '<style:master-page style:name="Standard" '
                'style:page-layout-name="pm1"><style:header><text:p>Head '
                '<text:page-number/> of <text:page-count/></text:p></style:header>'
                '</style:master-page>'
                '<style:master-page style:name="Wide" '
                'style:page-layout-name="pm2"/>',
          ),
        ),
      );
      expect(doc.sections, hasLength(2));
      expect(doc.sections[0].pageWidthPt, closeTo(595.3, 0.5));
      expect(doc.sections[0].contentLeftPt, closeTo(56.7, 0.1));
      expect(doc.sections[0].contentTopPt, closeTo(56.7 + 28.35 + 5.67, 0.2));
      expect(doc.sections[1].pageWidthPt, closeTo(841.9, 0.5));
      expect(doc.sections[1].pageHeightPt, closeTo(595.3, 0.5));
      expect(doc.body.whereType<DocSectionBreak>(), hasLength(1));
      final header = doc.headers[doc.sections[0].headerRelId]!;
      expect(
        _text(header.blocks.first as DocParagraph),
        'Head {PAGE} of {NUMPAGES}',
      );
      expect(doc.sections[1].headerRelId, isNull);
    });

    test('tables: spans, repeated columns, fills, borders, row heights', () {
      final doc = _convert(
        _odt(
          '<office:text><table:table>'
          '<table:table-column table:style-name="C1" table:number-columns-repeated="3"/>'
          '<table:table-row table:style-name="R1">'
          '<table:table-cell table:number-columns-spanned="2" '
          'table:number-rows-spanned="2" table:style-name="Fill">'
          '<text:p>big</text:p></table:table-cell><table:covered-table-cell/>'
          '<table:table-cell><text:p>r</text:p></table:table-cell></table:table-row>'
          '<table:table-row><table:covered-table-cell table:number-columns-repeated="2"/>'
          '<table:table-cell><text:p>s</text:p></table:table-cell></table:table-row>'
          '<table:table-row><table:table-cell table:number-columns-repeated="3">'
          '<text:p>x</text:p></table:table-cell></table:table-row>'
          '</table:table></office:text>',
          automatic:
              '<style:style style:name="C1" style:family="table-column">'
              '<style:table-column-properties style:column-width="3cm"/></style:style>'
              '<style:style style:name="R1" style:family="table-row">'
              '<style:table-row-properties style:row-height="1cm"/></style:style>'
              '<style:style style:name="Fill" style:family="table-cell">'
              '<style:table-cell-properties fo:background-color="#ffcc00" '
              'fo:border="1pt solid #000000" style:vertical-align="middle"/></style:style>',
        ),
      );
      final t = doc.body.whereType<DocTable>().single;
      expect(t.columnWidthsPt, [
        closeTo(85.04, 0.1),
        closeTo(85.04, 0.1),
        closeTo(85.04, 0.1),
      ]);
      expect(t.rows, hasLength(3));
      final big = t.rows[0].cells[0];
      expect(big.gridSpan, 2);
      expect(big.vMerge, DocVMerge.restart);
      expect(big.shading!.toARGB32(), 0xFFFFCC00);
      expect(big.borders.left!.widthPt, 1);
      expect(big.verticalAlign, DocVerticalAlign.center);
      expect(t.rows[0].cells, hasLength(2));
      expect(t.rows[0].heightPt, closeTo(28.35, 0.1));
      // Row 2: the merged cell continues; then "s".
      expect(t.rows[1].cells[0].vMerge, DocVMerge.continue_);
      expect(t.rows[1].cells[0].gridSpan, 2);
      expect(_text(t.rows[1].cells[1].blocks.first as DocParagraph), 's');
      // A repeated cell becomes that many cells.
      expect(t.rows[2].cells, hasLength(3));
    });

    test('an image is read from the package; missing ones are skipped', () {
      final png = solidPng(10, 20, 30, w: 4, h: 4);
      final doc = _convert(
        _odt(
          '<office:text><text:p>pic: <draw:frame svg:width="2cm" svg:height="1cm">'
          '<draw:image xlink:href="Pictures/a.png"/></draw:frame>'
          '<draw:frame svg:width="1cm" svg:height="1cm">'
          '<draw:image xlink:href="http://example.com/x.png"/></draw:frame>'
          '</text:p></office:text>',
          files: {'Pictures/a.png': png},
        ),
      );
      final runs = _paras(doc.body).single.runs.where((r) => r.image != null);
      expect(runs, hasLength(2));
      expect(runs.first.image!.imagePath, 'Pictures/a.png');
      expect(runs.first.image!.widthPt, closeTo(56.7, 0.1));
      expect(runs.last.image!.imagePath, isNull);
      expect(doc.warnings.join(), contains('not stored in the file'));
    });

    test('text boxes follow their anchor paragraph; sections are inlined', () {
      final doc = _convert(
        _odt(
          '<office:text><text:section text:name="S"><text:p>in section</text:p>'
          '</text:section><text:p>anchor<draw:frame><draw:text-box>'
          '<text:p>boxed</text:p></draw:text-box></draw:frame></text:p>'
          '<text:table-of-content><text:index-body><text:p>toc line</text:p>'
          '</text:index-body></text:table-of-content></office:text>',
        ),
      );
      expect(_paras(doc.body).map(_text), [
        'in section',
        'anchor',
        'boxed',
        'toc line',
      ]);
    });

    test('footnotes are note references; the body is kept as a note', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>a<text:note text:note-class="footnote">'
          '<text:note-citation>1</text:note-citation><text:note-body>'
          '<text:p>note text</text:p></text:note-body></text:note>b</text:p>'
          '</office:text>',
        ),
      );
      // The mark's text is the citation; the paginator numbers it.
      expect(_text(_paras(doc.body).single), 'a1b');
      expect(doc.footnotes, hasLength(1));
      expect(doc.warnings.join(), isNot(contains('Footnotes')));
    });

    test('an empty document still has a paragraph', () {
      final doc = _convert(_odt('<office:text/>'));
      expect(doc.body, hasLength(1));
    });
  });

  group('package errors', () {
    test('encrypted entries are EncryptionUnsupportedError', () async {
      final bytes = odfPackage(
        odtMime,
        content: contentXml('<office:text/>'),
        manifestExtra:
            '<manifest:file-entry manifest:full-path="content.xml" '
            'manifest:media-type="text/xml"><manifest:encryption-data '
            'manifest:checksum-type="SHA1/1K" manifest:checksum="AA=="/>'
            '</manifest:file-entry>',
      );
      final out = await runOpenPipeline(jobForBytes(bytes, fileName: 'a.odt'));
      expect((out as OpenFailure).toError(), isA<EncryptionUnsupportedError>());
    });

    test('a package without content.xml is corrupt', () async {
      final bytes = odfPackage(odtMime, content: '', withContent: false);
      final out = await runOpenPipeline(jobForBytes(bytes, fileName: 'a.odt'));
      expect((out as OpenFailure).toError(), isA<CorruptDocumentError>());
    });

    test('invalid XML is corrupt; a drawing is unsupported', () async {
      final bad = odfPackage(odtMime, content: '<office:document-content');
      expect(
        ((await runOpenPipeline(
          jobForBytes(bad, fileName: 'a.odt'),
        )) as OpenFailure).toError(),
        isA<CorruptDocumentError>(),
      );
      final odg = odfPackage(
        'application/vnd.oasis.opendocument.graphics',
        content: contentXml('<office:drawing/>'),
      );
      expect(
        ((await runOpenPipeline(
          jobForBytes(odg, fileName: 'a.odg'),
        )) as OpenFailure).toError(),
        isA<UnsupportedFormatError>(),
      );
    });

    test('a template mimetype opens as text', () async {
      final bytes = odfPackage(
        'application/vnd.oasis.opendocument.text-template',
        content: contentXml('<office:text><text:p>t</text:p></office:text>'),
      );
      final out = await runOpenPipeline(jobForBytes(bytes, fileName: 'a.ott'));
      expect((out as OpenSuccess).format, OfficeFormat.odt);
    });

    test('table cells over the limit are a ResourceLimitError', () async {
      final cells = List.filled(
        30,
        '<table:table-cell><text:p>x</text:p></table:table-cell>',
      ).join();
      final rows = List.filled(
        10,
        '<table:table-row>$cells</table:table-row>',
      ).join();
      final bytes = _odt(
        '<office:text><table:table>$rows</table:table></office:text>',
      );
      final zip = ZipIndex.parse(bytes);
      expect(
        () => OdtConverter(
          OdfPackage.open(zip, limits: zip.limits),
          limits: const ResourceLimits(maxTableCells: 100),
        ).convert(),
        throwsA(isA<ResourceLimitError>()),
      );
    });
  });
}
