// P9a: DOC fidelity: tab stops, bidi paragraphs, run formatting, columns,
// section break types and even-page headers.
import 'dart:ui' show Color, TextAlign;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/style.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';

import 'doc_test_util.dart';
import 'doc_writer.dart';

/// `sprmPChgTabs` adding [stops] (twips, jc, tlc) and deleting none.
List<int> addTabs(List<(int, int, int)> stops) => sprmVar(0xC615, [
  0, // itbdDelMax
  stops.length,
  for (final s in stops) ...u16le(s.$1),
  for (final s in stops) (s.$2 & 7) | ((s.$3 & 7) << 3),
]);

DocParagraph first(DocWriter w) => paragraphs(readDoc(w).document.body).first;

void main() {
  group('tab stops', () {
    test('sprmPChgTabs gives alignment, leader and position', () {
      final w = DocWriter();
      w.main.para(
        'a\tb',
        papx: addTabs([(2880, 0, 0), (9000, 2, 1), (5000, 3, 2)]),
      );
      final tabs = first(w).paraStyle.tabs;
      expect(tabs.map((t) => t.posPt), [144, 250, 450]);
      expect(tabs.map((t) => t.align), [
        TabAlign.left,
        TabAlign.decimal,
        TabAlign.right,
      ]);
      expect(tabs.map((t) => t.leader), [
        TabLeader.none,
        TabLeader.hyphen,
        TabLeader.dot,
      ]);
    });

    test('a style tab stop is inherited and the paragraph can delete it', () {
      final w = DocWriter();
      w.styles.add(StyleSpec('Toc', papx: addTabs([(4320, 1, 0)])));
      w.main
        ..para('plain', istd: 1)
        ..para(
          'cleared',
          istd: 1,
          papx: sprmVar(0xC615, [1, ...u16le(4320), 0, 0]),
        );
      final ps = paragraphs(readDoc(w).document.body);
      expect(ps[0].paraStyle.tabs.single.posPt, 216);
      expect(ps[0].paraStyle.tabs.single.align, TabAlign.center);
      expect(ps[1].paraStyle.tabs, isEmpty);
    });

    test('a bar tab is not a stop', () {
      final w = DocWriter();
      w.main.para('x', papx: addTabs([(1000, 4, 0)]));
      expect(first(w).paraStyle.tabs, isEmpty);
    });
  });

  group('bidi', () {
    test(
      'sprmPFBiDi makes the paragraph rtl, mirroring alignment and indents',
      () {
        final w = DocWriter();
        w.main
          ..para(
            'a',
            papx: grp([sprm8(0x2441, 1), indentLeft(720), indentRight(360)]),
          )
          ..para('b', papx: grp([sprm8(0x2441, 1), justify(2)]))
          ..para('c');
        final ps = paragraphs(readDoc(w).document.body);
        expect(ps[0].paraStyle.rtl, isTrue);
        expect(ps[0].paraStyle.alignment, TextAlign.right);
        expect(ps[0].paraStyle.indentLeftPt, 18);
        expect(ps[0].paraStyle.indentRightPt, 36);
        expect(ps[1].paraStyle.alignment, TextAlign.left);
        expect(ps[2].paraStyle.rtl, isFalse);
        expect(ps[2].paraStyle.alignment, TextAlign.left);
      },
    );
  });

  group('run formatting', () {
    ComputedRunStyle style(List<int> chpx) {
      final w = DocWriter();
      w.main.para('x', chpx: chpx);
      return first(w).runs.first.style;
    }

    test('superscript and subscript are baseline shifts, not smaller text', () {
      final base = style(fontSize(24));
      final sup = style(grp([fontSize(24), superscript()]));
      expect(sup.vertAlign, VertAlign.superscript);
      expect(sup.fontSizePt, base.fontSizePt);
      expect(style(subscript()).vertAlign, VertAlign.subscript);
    });

    test('highlight, small caps, double strike and character spacing', () {
      expect(style(highlight(7)).highlight, const Color(0xFFFFFF00));
      expect(style(highlight(0)).highlight, isNull);
      expect(style(sprm8(0x083A, 1)).smallCaps, isTrue);
      expect(style(sprm8(0x2A53, 1)).doubleStrike, isTrue);
      expect(style(sprm16(0x8840, 60)).letterSpacingPt, 3);
      expect(style(sprm16(0x8840, 0xFFEC)).letterSpacingPt, -1);
    });
  });

  group('sections', () {
    test('columns, break type and title page reach the section', () {
      final w = DocWriter();
      w.main.para('one');
      w.sectionBreak(grp([sprm16(0x500B, 2), sprm16(0x900C, 360)]));
      w.main.para('two');
      w.lastSectionSprms = grp([sprm8(0x3009, 0), sprm8(0x300A, 1)]);
      final doc = readDoc(w).document;
      expect(doc.sections[0].columns.effectiveCount, 3);
      expect(doc.sections[0].columns.spacingPt, 18);
      expect(doc.sections[0].breakType, DocSectionType.nextPage);
      expect(doc.sections[1].breakType, DocSectionType.continuous);
      expect(doc.sections[1].titlePage, isTrue);
      expect(doc.sections[1].columns.effectiveCount, 1);
    });

    test('even-page headers switch even and odd pages on', () {
      final w = DocWriter();
      w.main.para('body');
      w.header(0, HeaderKind.defaultHeader, (s) => s.para('Odd'));
      w.header(0, HeaderKind.evenHeader, (s) => s.para('Even'));
      final doc = readDoc(w).document;
      final s = doc.sections.single;
      expect(s.evenAndOdd, isTrue);
      expect(texts(doc.headers[s.evenHeaderRelId]!.blocks), ['Even']);
    });

    test('without even stories even and odd pages are the same', () {
      final w = DocWriter();
      w.main.para('body');
      w.header(0, HeaderKind.defaultHeader, (s) => s.para('Only'));
      final s = readDoc(w).document.sections.single;
      expect(s.evenAndOdd, isFalse);
      expect(s.evenHeaderRelId, isNull);
    });
  });
}
