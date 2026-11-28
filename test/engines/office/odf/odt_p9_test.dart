// P9a: ODT fidelity: tab stops, RTL, run formatting, footnotes and endnotes,
// columns (page and section), first/left headers and table header rows.
import 'dart:typed_data';
import 'dart:ui' show Color, TextAlign;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/style.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/odf/odf_package.dart';
import 'package:office_viewer/src/engines/office/odf/odt_to_ir.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';

import '../helpers/odf_writer.dart';

DocxDocument _convert(Uint8List bytes) {
  final zip = ZipIndex.parse(bytes);
  return OdtConverter(OdfPackage.open(zip, limits: zip.limits)).convert();
}

Uint8List _odt(String body, {String automatic = '', String? styles}) =>
    odfPackage(
      odtMime,
      content: contentXml(body, automatic: automatic),
      styles: styles,
    );

List<DocParagraph> _paras(DocxDocument d) => [
  for (final b in d.body)
    if (b is DocParagraph) b,
];

DocParagraph _first(String body, {String automatic = ''}) =>
    _paras(_convert(_odt(body, automatic: automatic))).first;

void main() {
  group('tab stops', () {
    test('style:tab-stops give position, type and leader', () {
      final p = _first(
        '<office:text><text:p text:style-name="P1">a<text:tab/>b</text:p></office:text>',
        automatic:
            '<style:style style:name="P1" style:family="paragraph">'
            '<style:paragraph-properties><style:tab-stops>'
            '<style:tab-stop style:position="10cm" style:type="right" style:leader-text="."/>'
            '<style:tab-stop style:position="4cm"/>'
            '<style:tab-stop style:position="7cm" style:type="center" style:leader-style="solid"/>'
            '</style:tab-stops></style:paragraph-properties></style:style>',
      );
      final tabs = p.paraStyle.tabs;
      expect(tabs.map((t) => t.posPt.round()), [113, 198, 283]);
      expect(tabs.map((t) => t.align), [
        TabAlign.left,
        TabAlign.center,
        TabAlign.right,
      ]);
      expect(tabs.map((t) => t.leader), [
        TabLeader.none,
        TabLeader.underscore,
        TabLeader.dot,
      ]);
    });
  });

  group('rtl', () {
    String para(String props) =>
        '<style:style style:name="P1" style:family="paragraph">'
        '<style:paragraph-properties $props/></style:style>';

    test('writing-mode rl-tb makes the paragraph rtl and start = right', () {
      final p = _first(
        '<office:text><text:p text:style-name="P1">x</text:p></office:text>',
        automatic: para('style:writing-mode="rl-tb"'),
      );
      expect(p.paraStyle.rtl, isTrue);
      expect(p.paraStyle.alignment, TextAlign.right);
    });

    test('end is the left edge in an rtl paragraph; left stays left', () {
      expect(
        _first(
          '<office:text><text:p text:style-name="P1">x</text:p></office:text>',
          automatic: para('style:writing-mode="rl-tb" fo:text-align="end"'),
        ).paraStyle.alignment,
        TextAlign.left,
      );
      expect(
        _first(
          '<office:text><text:p text:style-name="P1">x</text:p></office:text>',
          automatic: para('style:writing-mode="rl-tb" fo:text-align="center"'),
        ).paraStyle.alignment,
        TextAlign.center,
      );
    });

    test('ltr paragraphs are unchanged', () {
      final p = _first('<office:text><text:p>x</text:p></office:text>');
      expect(p.paraStyle.rtl, isFalse);
      expect(p.paraStyle.alignment, TextAlign.left);
    });
  });

  group('run formatting', () {
    DocRun run(String textProps) => _first(
      '<office:text><text:p><text:span text:style-name="T1">x</text:span></text:p></office:text>',
      automatic:
          '<style:style style:name="T1" style:family="text">'
          '<style:text-properties $textProps/></style:style>',
    ).runs.first;

    test('background colour is a highlight', () {
      expect(
        run('fo:background-color="#ffff00"').style.highlight,
        const Color(0xFFFFFF00),
      );
      expect(run('fo:background-color="transparent"').style.highlight, isNull);
    });

    test('letter spacing, small caps and double strike', () {
      expect(
        run('fo:letter-spacing="0.1cm"').style.letterSpacingPt,
        closeTo(2.83, 0.05),
      );
      expect(run('fo:font-variant="small-caps"').style.smallCaps, isTrue);
      expect(
        run(
          'style:text-line-through-style="solid" style:text-line-through-type="double"',
        ).style.doubleStrike,
        isTrue,
      );
    });

    test('text-position: super, sub and signed percentages', () {
      expect(
        run('style:text-position="super 58%"').style.vertAlign,
        VertAlign.superscript,
      );
      expect(
        run('style:text-position="sub 58%"').style.vertAlign,
        VertAlign.subscript,
      );
      expect(
        run('style:text-position="33% 58%"').style.vertAlign,
        VertAlign.superscript,
      );
      expect(
        run('style:text-position="-33% 58%"').style.vertAlign,
        VertAlign.subscript,
      );
      expect(
        run('style:text-position="0% 100%"').style.vertAlign,
        VertAlign.baseline,
      );
    });
  });

  group('notes', () {
    test('footnotes and endnotes become note references and bodies', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>a<text:note text:note-class="footnote">'
          '<text:note-citation>1</text:note-citation><text:note-body>'
          '<text:p>foot text</text:p></text:note-body></text:note>b'
          '<text:note text:note-class="endnote"><text:note-citation>i</text:note-citation>'
          '<text:note-body><text:p>end text</text:p></text:note-body></text:note></text:p>'
          '</office:text>',
        ),
      );
      final p = _paras(doc).first;
      expect(p.runs.map((r) => r.footnoteId).whereType<String>(), hasLength(1));
      expect(p.runs.map((r) => r.endnoteId).whereType<String>(), hasLength(1));
      expect(doc.footnotes, hasLength(1));
      expect(doc.endnotes, hasLength(1));
      expect(
        (doc.footnotes.single.blocks.first as DocParagraph).plainText,
        'foot text',
      );
      expect(
        (doc.endnotes.single.blocks.first as DocParagraph).plainText,
        'end text',
      );
      expect(doc.warnings.join(), isNot(contains('Footnotes')));
    });

    test('an ODT footnote gets a stable note id', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>body<text:note text:note-class="footnote">'
          '<text:note-citation>1</text:note-citation><text:note-body>'
          '<text:p>the note</text:p></text:note-body></text:note></text:p></office:text>',
        ),
      );
      expect(doc.footnotes.single.id, startsWith('f'));
    });
  });

  group('sections', () {
    const master =
        '<style:master-page style:name="Standard" style:page-layout-name="pm1">'
        '<style:header><text:p>Right header</text:p></style:header>'
        '<style:header-left><text:p>Left header</text:p></style:header-left>'
        '<style:header-first><text:p>First header</text:p></style:header-first>'
        '<style:footer><text:p>Right footer</text:p></style:footer>'
        '</style:master-page>';

    test('header-first and header-left fill the first and even slots', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>x</text:p></office:text>',
          styles: stylesXml(automatic: pageLayout('pm1'), master: master),
        ),
      );
      final s = doc.sections.single;
      expect(s.titlePage, isTrue);
      expect(s.evenAndOdd, isTrue);
      String text(String? id) =>
          (doc.headers[id]!.blocks.first as DocParagraph).plainText;
      expect(text(s.headerRelId), 'Right header');
      expect(text(s.firstHeaderRelId), 'First header');
      expect(text(s.evenHeaderRelId), 'Left header');
    });

    test('page-layout columns reach the section', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>x</text:p></office:text>',
          styles: stylesXml(
            automatic: pageLayout('pm1', extra: '').replaceFirst(
              '/></style:page-layout>',
              '><style:columns fo:column-count="2" fo:column-gap="1cm"><style:column-sep/></style:columns>'
                  '</style:page-layout-properties></style:page-layout>',
            ),
            master: '<style:master-page style:name="Standard" style:page-layout-name="pm1"/>',
          ),
        ),
      );
      final c = doc.sections.single.columns;
      expect(c.count, 2);
      expect(c.spacingPt, closeTo(28.35, 0.05));
      expect(c.separator, isTrue);
    });

    test('a text:section with columns becomes a continuous section', () {
      final doc = _convert(
        _odt(
          '<office:text><text:p>before</text:p>'
          '<text:section text:style-name="Sect1" text:name="S1"><text:p>cols</text:p></text:section>'
          '<text:p>after</text:p></office:text>',
          automatic:
              '<style:style style:name="Sect1" style:family="section">'
              '<style:section-properties><style:columns fo:column-count="3" fo:column-gap="0.5cm"/>'
              '</style:section-properties></style:style>',
        ),
      );
      expect(doc.sections, hasLength(3));
      expect(doc.sections[0].columns.effectiveCount, 1);
      expect(doc.sections[1].columns.count, 3);
      expect(doc.sections[1].breakType, DocSectionType.continuous);
      expect(doc.sections[2].columns.effectiveCount, 1);
      expect(doc.sections[2].breakType, DocSectionType.continuous);
      expect(doc.body.whereType<DocSectionBreak>(), hasLength(2));
    });
  });

  group('tables', () {
    test('table-header-rows are header rows; cell padding is kept', () {
      final doc = _convert(
        _odt(
          '<office:text><table:table table:name="T">'
          '<table:table-column table:number-columns-repeated="2"/>'
          '<table:table-header-rows><table:table-row>'
          '<table:table-cell table:style-name="C1"><text:p>H1</text:p></table:table-cell>'
          '<table:table-cell><text:p>H2</text:p></table:table-cell></table:table-row></table:table-header-rows>'
          '<table:table-row><table:table-cell><text:p>a</text:p></table:table-cell>'
          '<table:table-cell><text:p>b</text:p></table:table-cell></table:table-row>'
          '</table:table></office:text>',
          automatic:
              '<style:style style:name="C1" style:family="table-cell">'
              '<style:table-cell-properties fo:padding="0.2cm"/></style:style>',
        ),
      );
      final t = doc.body.whereType<DocTable>().single;
      expect(t.rows.map((r) => r.isHeader), [true, false]);
      expect(t.rows.first.cells.first.margins!.left, closeTo(5.67, 0.05));
      expect(t.rows.last.cells.first.margins, isNull);
      expect(t.cellMargins, isNotNull);
    });
  });
}
