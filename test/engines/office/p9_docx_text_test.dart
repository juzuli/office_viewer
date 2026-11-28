// P9a: DOCX paragraph and run properties that reach the text layout: tab
// stops, bidi paragraphs, highlight, character spacing, small caps, baseline
// shift and double strike.
import 'dart:typed_data';
import 'dart:ui' show Color, TextAlign;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/style.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';

import 'helpers/ooxml_zip.dart';

DocxDocument _doc(String body, {Map<String, Object> extra = const {}}) {
  final Uint8List bytes = docxOf(body: body, extra: extra);
  return const DocxParser().parse(PackageReader.open(bytes));
}

DocParagraph _p(DocxDocument d, [int i = 0]) =>
    d.body.whereType<DocParagraph>().elementAt(i);

void main() {
  group('tabs', () {
    test('w:tabs become sorted stops with alignment and leader', () {
      final d = _doc(
        '<w:p><w:pPr><w:tabs>'
        '<w:tab w:val="right" w:leader="dot" w:pos="9000"/>'
        '<w:tab w:val="center" w:pos="4320"/>'
        '<w:tab w:val="decimal" w:leader="hyphen" w:pos="6000"/>'
        '<w:tab w:val="left" w:leader="underscore" w:pos="1000"/>'
        '</w:tabs></w:pPr><w:r><w:t>x</w:t></w:r></w:p>',
      );
      final tabs = _p(d).paraStyle.tabs;
      expect(tabs.map((t) => t.posPt), [50, 216, 300, 450]);
      expect(tabs.map((t) => t.align), [
        TabAlign.left,
        TabAlign.center,
        TabAlign.decimal,
        TabAlign.right,
      ]);
      expect(tabs.map((t) => t.leader), [
        TabLeader.underscore,
        TabLeader.none,
        TabLeader.hyphen,
        TabLeader.dot,
      ]);
    });

    test('tabs inherit from the style and clear removes a stop', () {
      final d = _doc(
        '<w:p><w:pPr><w:pStyle w:val="Toc"/><w:tabs>'
        '<w:tab w:val="clear" w:pos="4320"/><w:tab w:val="left" w:pos="1440"/>'
        '</w:tabs></w:pPr><w:r><w:t>x</w:t></w:r></w:p>',
        extra: {
          'word/styles.xml':
              '<w:styles xmlns:w="$wNs"><w:style w:type="paragraph" '
              'w:styleId="Toc"><w:pPr><w:tabs>'
              '<w:tab w:val="center" w:pos="4320"/>'
              '<w:tab w:val="right" w:leader="dot" w:pos="9360"/>'
              '</w:tabs></w:pPr></w:style></w:styles>',
        },
      );
      final tabs = _p(d).paraStyle.tabs;
      expect(tabs.map((t) => t.posPt), [72, 468]);
      expect(tabs.last.leader, TabLeader.dot);
    });

    test('w:defaultTabStop sets the default grid', () {
      final d = _doc(
        '<w:p><w:r><w:t>x</w:t></w:r></w:p>',
        extra: {
          'word/settings.xml':
              '<w:settings xmlns:w="$wNs"><w:defaultTabStop w:val="1440"/>'
              '</w:settings>',
        },
      );
      expect(_p(d).paraStyle.defaultTabPt, 72);
    });
  });

  group('bidi', () {
    test('a bidi paragraph is rtl and its alignment is mirrored', () {
      final d = _doc(
        '<w:p><w:pPr><w:bidi/></w:pPr><w:r><w:t>a</w:t></w:r></w:p>'
        '<w:p><w:pPr><w:bidi/><w:jc w:val="right"/></w:pPr>'
        '<w:r><w:t>b</w:t></w:r></w:p>'
        '<w:p><w:pPr><w:bidi/><w:jc w:val="center"/></w:pPr>'
        '<w:r><w:t>c</w:t></w:r></w:p>'
        '<w:p><w:r><w:t>d</w:t></w:r></w:p>',
      );
      expect(_p(d, 0).paraStyle.rtl, isTrue);
      // `left` (the default) means start, which is the right edge.
      expect(_p(d, 0).paraStyle.alignment, TextAlign.right);
      expect(_p(d, 1).paraStyle.alignment, TextAlign.left);
      expect(_p(d, 2).paraStyle.alignment, TextAlign.center);
      expect(_p(d, 3).paraStyle.rtl, isFalse);
      expect(_p(d, 3).paraStyle.alignment, TextAlign.left);
    });

    test('left and right indents swap in a bidi paragraph', () {
      final d = _doc(
        '<w:p><w:pPr><w:bidi/><w:ind w:left="720" w:right="360"/></w:pPr>'
        '<w:r><w:t>a</w:t></w:r></w:p>',
      );
      final s = _p(d).paraStyle;
      expect(s.indentLeftPt, 18);
      expect(s.indentRightPt, 36);
    });
  });

  group('run formatting', () {
    ComputedRunStyle run(String rPr) {
      final d = _doc('<w:p><w:r><w:rPr>$rPr</w:rPr><w:t>x</w:t></w:r></w:p>');
      return _p(d).runs.first.style;
    }

    test('highlight (named) and run shading', () {
      expect(
        run('<w:highlight w:val="yellow"/>').highlight,
        const Color(0xFFFFFF00),
      );
      expect(
        run('<w:highlight w:val="darkGreen"/>').highlight,
        const Color(0xFF008000),
      );
      expect(
        run('<w:shd w:val="clear" w:fill="FFCC00"/>').highlight,
        const Color(0xFFFFCC00),
      );
      expect(run('<w:highlight w:val="none"/>').highlight, isNull);
    });

    test('character spacing is in twentieths of a point', () {
      expect(run('<w:spacing w:val="60"/>').letterSpacingPt, 3);
      expect(run('<w:spacing w:val="-20"/>').letterSpacingPt, -1);
    });

    test('small caps, double strike and vertical alignment', () {
      expect(run('<w:smallCaps/>').smallCaps, isTrue);
      expect(run('<w:smallCaps w:val="0"/>').smallCaps, isFalse);
      expect(run('<w:dstrike/>').doubleStrike, isTrue);
      expect(
        run('<w:vertAlign w:val="superscript"/>').vertAlign,
        VertAlign.superscript,
      );
      expect(
        run('<w:vertAlign w:val="subscript"/>').vertAlign,
        VertAlign.subscript,
      );
      expect(run('').vertAlign, VertAlign.baseline);
    });

    test('run properties inherit from a character style', () {
      final d = _doc(
        '<w:p><w:r><w:rPr><w:rStyle w:val="Mark"/></w:rPr><w:t>x</w:t></w:r></w:p>',
        extra: {
          'word/styles.xml':
              '<w:styles xmlns:w="$wNs"><w:style w:type="character" '
              'w:styleId="Mark"><w:rPr><w:highlight w:val="cyan"/>'
              '<w:vertAlign w:val="subscript"/></w:rPr></w:style></w:styles>',
        },
      );
      final s = _p(d).runs.first.style;
      expect(s.highlight, const Color(0xFF00FFFF));
      expect(s.vertAlign, VertAlign.subscript);
    });
  });
}
