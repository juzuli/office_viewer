// End-to-end tests of the DOC reader on documents written by the test DOC
// writer (doc_writer.dart): text, formatting, styles, lists, fields, tables,
// sections, headers/footers, footnotes, bookmarks and pictures.
import 'dart:typed_data';
import 'dart:ui' show Color, TextAlign;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/limits.dart';
import 'package:office_viewer/src/engines/office/model/style.dart'
    show VertAlign;
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';
import 'package:office_viewer/src/errors.dart';

import '../../helpers/png.dart';
import 'doc_test_util.dart';
import 'doc_writer.dart';

void main() {
  group('text and pieces', () {
    test('paragraphs from 8-bit pieces, CP1252 special characters', () {
      final w = DocWriter();
      w.main
        ..para('Hello world')
        ..para('It’s “quoted” – café €5');
      final doc = readDoc(w).document;
      expect(texts(doc.body), ['Hello world', 'It’s “quoted” – café €5']);
    });

    test('UTF-16 pieces and non-Latin text', () {
      final w = DocWriter();
      w.main
        ..para('Привет 世界')
        ..para('plain ascii');
      final doc = readDoc(w).document;
      expect(texts(doc.body), ['Привет 世界', 'plain ascii']);
    });

    test('mixed compressed and UTF-16 pieces', () {
      final w = DocWriter(pieceChars: 7);
      w.main
        ..para('alpha beta gamma')
        ..para('Δελτα and more text here');
      final doc = readDoc(w).document;
      expect(texts(doc.body), ['alpha beta gamma', 'Δελτα and more text here']);
    });

    test('fast-saved layout: pieces stored in reverse file order', () {
      final w = DocWriter(pieceChars: 5, reversePieces: true);
      w.main
        ..run('bold part ', chpx: bold())
        ..run('normal tail')
        ..endPara()
        ..para('second paragraph', papx: justify(1));
      final doc = readDoc(w).document;
      expect(texts(doc.body), ['bold part normal tail', 'second paragraph']);
      final runs = (doc.body.first as DocParagraph).runs;
      expect(runs.first.style.bold, isTrue);
      expect(runs.last.style.bold, isFalse);
      expect(
        (doc.body[1] as DocParagraph).paraStyle.alignment,
        TextAlign.center,
      );
    });

    test('0Table and 1Table both work', () {
      for (final t1 in [true, false]) {
        final w = DocWriter(table1: t1);
        w.main.para('either table stream');
        expect(texts(readDoc(w).document.body), ['either table stream']);
      }
    });

    test('tab, line break, page break and hidden text', () {
      final w = DocWriter();
      w.main
        ..run('a\tb\x0Bc')
        ..run('\f')
        ..run('hidden', chpx: vanish())
        ..run('shown')
        ..endPara();
      final doc = readDoc(w).document;
      expect(paraText(doc.body.first as DocParagraph), 'a\tb\nc<pb>shown');
    });

    test('Prc property modifier on a piece applies to its text', () {
      final w = DocWriter(pieceChars: 6);
      w.pieceProps.addAll([null, bold()]);
      w.main.para('plain_BOLDED_x');
      final doc = readDoc(w).document;
      final p = doc.body.first as DocParagraph;
      expect(paraText(p), 'plain_BOLDED_x');
      expect(p.runs.first.style.bold, isFalse);
      expect(p.runs.any((r) => r.style.bold), isTrue);
    });

    test('empty document', () {
      final w = DocWriter();
      final doc = readDoc(w).document;
      expect(doc.body, isEmpty);
      expect(doc.sections, hasLength(1));
    });
  });

  group('character formatting', () {
    DocRun first(DocWriter w) =>
        (readDoc(w).document.body.first as DocParagraph).runs.first;

    test('bold, italic, underline, strike', () {
      final w = DocWriter();
      w.main.para('x', chpx: grp([bold(), italic(), underline(), strike()]));
      final s = first(w).style;
      expect(s.bold, isTrue);
      expect(s.italic, isTrue);
      expect(s.underline, isTrue);
      expect(s.strike, isTrue);
    });

    test('underline kinds: none, words, double, wave are all decoded', () {
      for (final (kind, expected) in [
        (0, false),
        (1, true),
        (2, true),
        (3, true),
        (11, true),
      ]) {
        final w = DocWriter();
        w.main.para('x', chpx: underline(kind));
        expect(first(w).style.underline, expected, reason: 'kind $kind');
      }
    });

    test('size and font through the font table', () {
      final w = DocWriter();
      w.main.para('x', chpx: grp([fontSize(48), fontAscii(2)]));
      final s = first(w).style;
      expect(s.fontSizePt, 24);
      expect(s.fontFamily, 'OV Mono'); // Courier New
    });

    test('colour by ico and by COLORREF', () {
      final w = DocWriter();
      w.main
        ..run('a', chpx: colorIco(6))
        ..run('b', chpx: colorRgb(0x12, 0x34, 0x56))
        ..endPara();
      final runs = (readDoc(w).document.body.first as DocParagraph).runs;
      expect(runs[0].style.color, const Color(0xFFFF0000));
      expect(runs[1].style.color, const Color(0xFF123456));
    });

    test('superscript is a baseline shift, caps upper-cases', () {
      final w = DocWriter();
      w.main
        ..run('abc', chpx: caps())
        ..run('2', chpx: superscript())
        ..endPara();
      final runs = (readDoc(w).document.body.first as DocParagraph).runs;
      expect(runs[0].text, 'ABC');
      expect(runs[1].style.vertAlign, VertAlign.superscript);
    });

    test('toggle 0x81 inverts the style value', () {
      final w = DocWriter();
      w.styles.add(StyleSpec('Strong', chpx: bold()));
      w.main.para('x', istd: 1, chpx: sprm8(0x0835, 0x81));
      expect(first(w).style.bold, isFalse);
      final w2 = DocWriter();
      w2.styles.add(StyleSpec('Strong', chpx: bold()));
      w2.main.para('x', istd: 1);
      expect(first(w2).style.bold, isTrue);
    });
  });

  group('paragraph formatting', () {
    DocParagraph para(DocWriter w, [int i = 0]) =>
        readDoc(w).document.body[i] as DocParagraph;

    test('alignment, indents, spacing', () {
      final w = DocWriter();
      w.main.para(
        'x',
        papx: grp([
          justify(2),
          indentLeft(720),
          indentRight(360),
          indentFirst(-180),
          spaceBefore(240),
          spaceAfter(120),
        ]),
      );
      final p = para(w).paraStyle;
      expect(p.alignment, TextAlign.right);
      expect(p.indentLeftPt, 36);
      expect(p.indentRightPt, 18);
      expect(p.indentFirstPt, -9);
      expect(p.spaceBeforePt, 12);
      expect(p.spaceAfterPt, 6);
    });

    test('line spacing: multiple, exact and at least', () {
      final w = DocWriter();
      w.main
        ..para('a', papx: lineSpacing(360))
        ..para('b', papx: lineSpacing(-400, multiple: false))
        ..para('c', papx: lineSpacing(300, multiple: false))
        ..para('d');
      final doc = readDoc(w).document;
      final ps = paragraphs(doc.body).map((p) => p.paraStyle).toList();
      expect(ps[0].lineSpacingMultiple, 1.5);
      expect(ps[1].lineSpacingExactPt, 20);
      expect(ps[2].lineSpacingExactPt, 15);
      expect(ps[3].lineSpacingMultiple, 1.0);
      expect(ps[3].lineSpacingExactPt, isNull);
    });

    test('page break before', () {
      final w = DocWriter();
      w.main.para('x', papx: pageBreakBefore());
      expect(para(w).pageBreakBefore, isTrue);
    });
  });

  group('styles', () {
    test('paragraph style, character style and inheritance', () {
      final w = DocWriter();
      w.styles
        ..add(
          StyleSpec(
            'heading 1',
            papx: grp([spaceBefore(240), outlineLevel(0)]),
            chpx: grp([bold(), fontSize(40)]),
          ),
        ) // istd 1
        ..add(
          StyleSpec(
            'heading 2',
            basedOn: 1,
            chpx: grp([fontSize(28), italic()]),
          ),
        ) // istd 2: bold from heading 1, 14pt, italic
        ..add(StyleSpec('Emphasis', stk: 2, chpx: colorIco(6))); // istd 3
      w.main
        ..para('Title', istd: 1)
        ..para('Sub', istd: 2)
        ..run('plain ')
        ..run('red', chpx: charStyle(3))
        ..endPara();
      final doc = readDoc(w).document;
      final ps = paragraphs(doc.body);
      expect(ps[0].pStyleId, 'Heading1');
      expect(ps[0].runs.first.style.bold, isTrue);
      expect(ps[0].runs.first.style.fontSizePt, 20);
      expect(ps[0].paraStyle.spaceBeforePt, 12);
      expect(ps[1].pStyleId, 'Heading2');
      expect(ps[1].runs.first.style.bold, isTrue);
      expect(ps[1].runs.first.style.italic, isTrue);
      expect(ps[1].runs.first.style.fontSizePt, 14);
      expect(ps[1].paraStyle.spaceBeforePt, 12); // inherited
      expect(ps[2].runs.first.style.color, const Color(0xFF000000));
      expect(ps[2].runs.last.text, 'red');
      expect(ps[2].runs.last.style.color, const Color(0xFFFF0000));
    });

    test('a style loop does not hang', () {
      final w = DocWriter();
      w.styles
        ..add(StyleSpec('a', basedOn: 2, chpx: bold()))
        ..add(StyleSpec('b', basedOn: 1, chpx: italic()));
      w.main.para('x', istd: 1);
      final p = readDoc(w).document.body.first as DocParagraph;
      expect(p.runs.first.style.bold, isTrue);
    });
  });

  group('lists', () {
    test('decimal, roman, letter and bullet labels with levels', () {
      final w = DocWriter();
      final decimal = w.addList([
        const LevelSpec(text: '%1.'),
        const LevelSpec(nfc: 4, text: '%2)'),
        const LevelSpec(nfc: 2, text: '%3.'),
      ]);
      final bullet = w.addList([const LevelSpec(nfc: 23, text: '')]);
      final a = w.addOverride(decimal);
      final b = w.addOverride(bullet);
      w.main
        ..para('one', papx: grp([ilfo(a), ilvl(0)]))
        ..para('two', papx: grp([ilfo(a), ilvl(0)]))
        ..para('two-a', papx: grp([ilfo(a), ilvl(1)]))
        ..para('two-b', papx: grp([ilfo(a), ilvl(1)]))
        ..para('two-b-i', papx: grp([ilfo(a), ilvl(2)]))
        ..para('three', papx: grp([ilfo(a), ilvl(0)]))
        ..para('three-a', papx: grp([ilfo(a), ilvl(1)]))
        ..para('bullet', papx: grp([ilfo(b), ilvl(0)]))
        ..para('none');
      final ps = paragraphs(readDoc(w).document.body);
      expect(
        [for (final p in ps) p.listLabel],
        [
          '1.',
          '2.',
          'a)',
          'b)',
          'i.',
          '3.',
          'a)', // restarts under the new parent
          '•',
          null,
        ],
      );
      expect(ps.last.isList, isFalse);
      // The level's indents applied.
      expect(ps.first.paraStyle.indentLeftPt, 36);
      expect(ps.first.paraStyle.indentFirstPt, -18);
    });

    test('start-at override and list-in-style', () {
      final w = DocWriter();
      final l = w.addList([const LevelSpec(start: 1)]);
      final o = w.addOverride(l, startAt: {0: 5});
      w.styles.add(StyleSpec('List Number', papx: grp([ilfo(o), ilvl(0)])));
      w.main
        ..para('x', istd: 1)
        ..para('y', istd: 1);
      final ps = paragraphs(readDoc(w).document.body);
      expect([for (final p in ps) p.listLabel], ['5.', '6.']);
    });

    test('a level replaced by an override uses its own format', () {
      final w = DocWriter();
      final l = w.addList([const LevelSpec()]);
      final o = w.addOverride(
        l,
        replace: {0: const LevelSpec(nfc: 3, text: '(%1)', start: 1)},
      );
      w.main.para('x', papx: grp([ilfo(o), ilvl(0)]));
      expect(paragraphs(readDoc(w).document.body).first.listLabel, '(A)');
    });
  });

  group('fields', () {
    String fieldText(String code, String result) => '\x13$code\x14$result\x15';

    test('a field shows its result, not its code', () {
      final w = DocWriter();
      w.main
        ..run('Total: ')
        ..run(fieldText(' SUM(ABOVE) ', '42'))
        ..run(' done')
        ..endPara();
      expect(texts(readDoc(w).document.body), ['Total: 42 done']);
    });

    test('HYPERLINK with a URL', () {
      final w = DocWriter();
      w.main
        ..run('see ')
        ..run(fieldText(' HYPERLINK "https://example.com/a?b=c" ', 'the site'))
        ..run(' now')
        ..endPara();
      final p = readDoc(w).document.body.first as DocParagraph;
      expect(paraText(p), 'see the site now');
      final linked = p.runs.where((r) => r.link != null).toList();
      expect(linked.map((r) => r.text).join(), 'the site');
      expect(linked.first.link, 'https://example.com/a?b=c');
    });

    test('HYPERLINK to a bookmark anchor', () {
      final w = DocWriter();
      w.main
        ..run(fieldText(r' HYPERLINK \l "_Toc42" ', 'Chapter'))
        ..endPara();
      final p = readDoc(w).document.body.first as DocParagraph;
      expect(p.runs.first.link, '#_Toc42');
    });

    test('PAGE and NUMPAGES stay live fields', () {
      final w = DocWriter();
      w.main
        ..run('Page ')
        ..run(fieldText(' PAGE ', '1'))
        ..run(' of ')
        ..run(fieldText(' NUMPAGES ', '3'))
        ..endPara();
      final p = readDoc(w).document.body.first as DocParagraph;
      final fields = p.runs.where((r) => r.field != null).toList();
      expect(fields.map((r) => r.field!.instruction), ['PAGE', 'NUMPAGES']);
      expect(fields.map((r) => r.field!.fallback), ['1', '3']);
    });

    test('nested fields and a field across paragraphs', () {
      final w = DocWriter();
      w.main
        ..run('\x13 TOC \x14')
        ..run('entry ')
        ..run(fieldText(' PAGEREF _Toc1 ', '7'))
        ..endPara()
        ..run('second entry')
        ..run('\x15')
        ..endPara()
        ..para('after');
      expect(texts(readDoc(w).document.body), [
        'entry 7',
        'second entry',
        'after',
      ]);
    });
  });

  group('tables', () {
    test('rows, cells, grid from boundaries', () {
      final w = DocWriter();
      w.main
        ..para('before')
        ..table(
          [
            ['a1', 'b1', 'c1'],
            ['a2', 'b2', 'c2'],
          ],
          boundaries: [0, 2000, 5000, 9000],
        )
        ..para('after');
      final doc = readDoc(w).document;
      expect(doc.body.map((b) => b.runtimeType.toString()), [
        'DocParagraph',
        'DocTable',
        'DocParagraph',
      ]);
      final t = doc.body[1] as DocTable;
      expect(t.rows, hasLength(2));
      expect(t.columnWidthsPt, [100, 150, 200]);
      final cellTexts = [
        for (final r in t.rows)
          [for (final c in r.cells) paraText(c.blocks.first as DocParagraph)],
      ];
      expect(cellTexts, [
        ['a1', 'b1', 'c1'],
        ['a2', 'b2', 'c2'],
      ]);
      expect(texts(doc.body), ['before', 'after']);
    });

    test('merged cells: horizontal and vertical', () {
      final w = DocWriter();
      // Row 1: cells 0 and 1 merged (span 2); row 2 has three cells.
      w.main.table(
        [
          ['wide', '', 'c'],
          ['x', 'y', 'z'],
        ],
        boundaries: [0, 1000, 2000, 3000],
        tcFlagsByRow: [
          [0x0001, 0x0002, 0],
          [0, 0, 0],
        ],
      );
      final t = tables(readDoc(w).document.body).first;
      expect(t.rows[0].cells.map((c) => c.gridSpan), [2, 1]);
      expect(t.rows[1].cells.map((c) => c.gridSpan), [1, 1, 1]);
      expect(
        paraText(t.rows[0].cells.first.blocks.first as DocParagraph),
        'wide',
      );

      final v = DocWriter();
      v.main.table(
        [
          ['top', 'r'],
          ['', 's'],
          ['below', 't'],
        ],
        boundaries: [0, 1000, 2000],
        tcFlagsByRow: [
          [0x0040, 0], // vertical merge restart
          [0x0020, 0], // continues
          [0, 0],
        ],
      );
      final t2 = tables(readDoc(v).document.body).first;
      expect(t2.rows.map((r) => r.cells.first.vMerge), [
        DocVMerge.restart,
        DocVMerge.continue_,
        DocVMerge.none,
      ]);
    });

    test('row height, borders and shading', () {
      final w = DocWriter();
      final borders = [...sprmTableBorders80(brc80(8, 1, 0))];
      w.main.table(
        [
          ['x'],
        ],
        boundaries: [0, 3000],
        tapExtra: grp([sprm16(0x9407, 400 & 0xFFFF), borders]),
      );
      final t = tables(readDoc(w).document.body).first;
      expect(t.rows.first.heightPt, 20);
      expect(t.borders.top?.widthPt, 1);
      expect(t.borders.insideV, isNotNull);
    });

    test('cell shading and per-cell borders', () {
      final w = DocWriter();
      w.main.table(
        [
          ['a', 'b'],
        ],
        boundaries: [0, 1000, 2000],
        tapExtra: grp([
          // sprmTSetShd 0xD62D: itcFirst, itcLim, SHD (cvFore, cvBack, ipat)
          sprmVar(0xD62D, [0, 1, 0xFF, 0xFF, 0, 0, 0xFF, 0, 0, 0, 0, 0]),
          // sprmTSetBrc80 0xD620: first, lim, grf(all), BRC80
          sprmVar(0xD620, [1, 2, 0x0F, ...brc80(16, 3, 0)]),
        ]),
      );
      final t = tables(readDoc(w).document.body).first;
      expect(t.rows.first.cells[0].shading, const Color(0xFFFF0000));
      expect(t.rows.first.cells[1].borders.left?.style, DocBorderStyle.double_);
      expect(t.rows.first.cells[1].borders.left?.widthPt, 2);
    });

    test('the table limit is enforced', () {
      final w = DocWriter();
      w.main.table(
        [
          for (var r = 0; r < 20; r++) ['a', 'b', 'c'],
        ],
        boundaries: [0, 1000, 2000, 3000],
      );
      expect(
        () =>
            readWithLimits(w.build(), const ResourceLimits(maxTableCells: 30)),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxTableCells',
          ),
        ),
      );
    });
  });

  group('sections', () {
    test('page size, margins, orientation and header distances', () {
      final w = DocWriter();
      w.main.para('a');
      w.lastSectionSprms = grp([
        sprm16(0xB01F, 12240),
        sprm16(0xB020, 15840),
        sprm16(0xB021, 1440),
        sprm16(0xB022, 1080),
        sprm16(0x9023, 1440),
        sprm16(0x9024, 720),
        sprm16(0xB017, 500),
        sprm16(0xB018, 400),
      ]);
      final s = readDoc(w).document.sections.single;
      expect(s.pageWidthPt, 612);
      expect(s.pageHeightPt, 792);
      expect(s.contentLeftPt, 72);
      expect(s.contentRightPt, 54);
      expect(s.contentTopPt, 72);
      expect(s.contentBottomPt, 36);
      expect(s.headerDistancePt, 25);
      expect(s.footerDistancePt, 20);
    });

    test('two sections: a break between them, landscape second', () {
      final w = DocWriter();
      w.main.para('first');
      w.sectionBreak(grp([sprm16(0xB01F, 12240), sprm16(0xB020, 15840)]));
      w.main.para('second');
      w.lastSectionSprms = grp([
        sprm8(0x301D, 2),
        sprm16(0xB01F, 15840),
        sprm16(0xB020, 12240),
        sprm16(0x500B, 1), // two columns
      ]);
      final r = readDoc(w);
      final doc = r.document;
      expect(doc.sections, hasLength(2));
      expect(doc.sections[0].pageWidthPt, 612);
      expect(doc.sections[1].pageWidthPt, 792);
      expect(doc.sections[1].pageHeightPt, 612);
      expect(r.sections[1].props.columns, 2);
      expect(doc.body.whereType<DocSectionBreak>(), hasLength(1));
      final brk = doc.body.whereType<DocSectionBreak>().single;
      expect(brk.section.pageWidthPt, 612);
      expect(texts(doc.body), ['first', 'second']);
    });
  });

  group('headers, footers, footnotes, bookmarks', () {
    test('default header/footer and first-page variants per section', () {
      final w = DocWriter();
      w.main.para('body');
      w.lastSectionSprms = sprm8(0x300A, 1); // title page
      w.header(0, HeaderKind.defaultHeader, (s) => s.para('The header'));
      w.header(0, HeaderKind.defaultFooter, (s) {
        s.run('Page ');
        s.run(
          '\x13 PAGE \x14'
          '1\x15',
        );
        s.endPara();
      });
      w.header(0, HeaderKind.firstHeader, (s) => s.para('First header'));
      w.header(0, HeaderKind.evenHeader, (s) => s.para('Even header'));
      final doc = readDoc(w).document;
      final s = doc.sections.single;
      expect(s.headerRelId, isNotNull);
      expect(texts(doc.headers[s.headerRelId]!.blocks), ['The header']);
      expect(texts(doc.footers[s.footerRelId]!.blocks), ['Page {PAGE=1}']);
      expect(texts(doc.headers[s.firstHeaderRelId]!.blocks), ['First header']);
      expect(s.firstFooterRelId, isNull);
    });

    test('a later section without its own header inherits the previous', () {
      final w = DocWriter();
      w.main.para('one');
      w.sectionBreak(const []);
      w.main.para('two');
      w.header(0, HeaderKind.defaultHeader, (s) => s.para('H0'));
      w.header(1, HeaderKind.defaultFooter, (s) => s.para('F1'));
      final doc = readDoc(w).document;
      expect(doc.sections[1].headerRelId, doc.sections[0].headerRelId);
      expect(doc.sections[0].footerRelId, isNull);
      expect(texts(doc.footers[doc.sections[1].footerRelId]!.blocks), ['F1']);
    });

    test('footnotes and endnotes: reference mark and text', () {
      final w = DocWriter();
      w.main.run('A claim');
      w.footnote('Source one.');
      w.main.run(' and another');
      w.footnote('Source two.');
      w.main.endPara();
      w.main.run('End');
      w.endnote('Endnote text.');
      w.main.endPara();
      final doc = readDoc(w).document;
      expect(texts(doc.body), ['A claim1 and another2', 'Endi']);
      expect(doc.footnotes.map((f) => f.id), ['1', '2']);
      expect(doc.endnotes.map((f) => f.id), ['i']);
      expect(doc.footnotes.map((f) => texts(f.blocks).join()), [
        'Source one.',
        'Source two.',
      ]);
      expect(doc.endnotes.map((f) => texts(f.blocks).join()), [
        'Endnote text.',
      ]);
      // The marks are note references, so the paginator can place the notes.
      final refs = doc.body
          .whereType<DocParagraph>()
          .expand((p) => p.runs)
          .where((r) => r.footnoteId != null || r.endnoteId != null)
          .map((r) => r.footnoteId ?? r.endnoteId)
          .toList();
      expect(refs, ['1', '2', 'i']);
    });

    test('bookmarks: names and ranges, hidden ones flagged', () {
      final w = DocWriter();
      w.main.para('first paragraph here');
      w.main.para('second one');
      w.bookmark('Intro', 0, 5);
      w.bookmark('_Toc99', 21, 27);
      final r = readDoc(w);
      expect(r.bookmarks.map((b) => b.name), ['Intro', '_Toc99']);
      expect(r.bookmarks[0].startCp, 0);
      expect(r.bookmarks[0].endCp, 5);
      expect(r.bookmarks[1].startCp, 21);
      expect(r.bookmarks[1].endCp, 27);
      expect(r.bookmarks.map((b) => b.hidden), [false, true]);
    });
  });

  group('pictures', () {
    DocWriter withPicture(Uint8List bytes, {int blip = 0xF01E}) {
      final w = DocWriter();
      final loc = w.addPicture(
        bytes,
        widthPt: 100,
        heightPt: 50,
        blipType: blip,
      );
      w.main
        ..run('before ')
        ..run('\x01', chpx: grp([fSpec(), picLocation(loc)]))
        ..run(' after')
        ..endPara();
      return w;
    }

    test('an inline PNG is extracted and sized', () {
      final png = solidPng(10, 20, 30, w: 4, h: 2);
      final r = readDoc(withPicture(png));
      final p = r.document.body.first as DocParagraph;
      final img = p.runs.firstWhere((x) => x.image != null).image!;
      expect(img.widthPt, 100);
      expect(img.heightPt, 50);
      expect(img.placement, DocImagePlacement.inline);
      expect(img.imagePath, 'word/media/image1.png');
      expect(r.images['word/media/image1.png'], png);
      expect(paraText(p), 'before  after');
      // The images come back as a zip the image store can read.
      expect(r.imageZip(), isNotNull);
    });

    test('JPEG is kept, DIB becomes a BMP, a broken EMF is a placeholder', () {
      final jpeg = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0xE0,
        1,
        2,
        3,
        0xFF,
        0xD9,
      ]);
      var r = readDoc(withPicture(jpeg, blip: 0xF01D));
      expect(r.images.keys.single, endsWith('.jpg'));
      expect(r.images.values.single, jpeg);

      final dib = Uint8List(40 + 4)
        ..buffer.asByteData().setUint32(0, 40, Endian.little)
        ..buffer.asByteData().setInt32(4, 1, Endian.little)
        ..buffer.asByteData().setInt32(8, 1, Endian.little)
        ..buffer.asByteData().setUint16(12, 1, Endian.little)
        ..buffer.asByteData().setUint16(14, 32, Endian.little);
      r = readDoc(withPicture(dib, blip: 0xF01F));
      final bmp = r.images.values.single;
      expect(String.fromCharCodes(bmp.sublist(0, 2)), 'BM');
      expect(bmp.length, 14 + dib.length);
      expect(bmp.buffer.asByteData().getUint32(10, Endian.little), 54);

      r = readDoc(withPicture(Uint8List.fromList([1, 2, 3]), blip: 0xF01A));
      expect(r.images, isEmpty);
      final img = (r.document.body.first as DocParagraph).runs
          .firstWhere((x) => x.image != null)
          .image!;
      expect(img.imagePath, isNull); // grey placeholder
      expect(img.widthPt, 100);
      expect(r.warnings.any((x) => x.contains('metafile')), isTrue);
    });

    test('a picture location outside the Data stream is skipped', () {
      final w = DocWriter();
      w.main
        ..run('\x01', chpx: grp([fSpec(), picLocation(99999)]))
        ..endPara();
      final r = readDoc(w);
      expect(r.images, isEmpty);
      expect(texts(r.document.body), ['']);
    });
  });
}
