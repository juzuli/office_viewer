// Synthetic .doc fixtures built with the test DOC writer. They are committed
// under test/fixtures/legacy/synthetic/ (a test checks the files equal the
// writer output) so the oracle and the fuzz tests share them.
import 'dart:typed_data';

import '../../helpers/png.dart';
import 'doc_writer.dart';

/// A document with most features: styles, lists, fields, a table with a
/// merge, a section with header/footer, a footnote, a bookmark and a picture.
Uint8List featuresDoc() {
  final w = DocWriter();
  w.styles
    ..add(
      StyleSpec(
        'heading 1',
        papx: grp([spaceBefore(240), spaceAfter(120), outlineLevel(0)]),
        chpx: grp([bold(), fontSize(36), fontAscii(1)]),
      ),
    )
    ..add(StyleSpec('Emphasis', stk: 2, chpx: grp([italic(), colorIco(6)])));
  final numbered = w.addList([
    const LevelSpec(),
    const LevelSpec(nfc: 4, text: '%2)'),
  ]);
  final bullets = w.addList([const LevelSpec(nfc: 23, text: '')]);
  final n = w.addOverride(numbered);
  final b = w.addOverride(bullets);
  final loc = w.addPicture(
    solidPng(30, 120, 200, w: 6, h: 3),
    widthPt: 120,
    heightPt: 60,
  );
  w.main
    ..para('Feature Document', istd: 1)
    ..run('Plain, ')
    ..run('bold', chpx: bold())
    ..run(', ')
    ..run('italic', chpx: italic())
    ..run(', ')
    ..run('underlined', chpx: underline())
    ..run(' and ')
    ..run('emphasised', chpx: charStyle(2))
    ..run(' text with café – €5.')
    ..endPara(papx: grp([justify(3), spaceAfter(120)]))
    ..para('First item', papx: grp([ilfo(n), ilvl(0)]))
    ..para('Sub item', papx: grp([ilfo(n), ilvl(1)]))
    ..para('Second item', papx: grp([ilfo(n), ilvl(0)]))
    ..para('A bullet', papx: grp([ilfo(b), ilvl(0)]))
    ..run('See ')
    ..run('\x13 HYPERLINK "https://example.com/doc" \x14example\x15')
    ..run(' for details. Page ')
    ..run(
      '\x13 PAGE \x14'
      '1\x15',
    )
    ..endPara();
  w.bookmark('Target', 0, 16);
  w.main.run('A note');
  w.footnote('The footnote text.');
  w.main
    ..run(' follows.')
    ..endPara()
    ..table(
      [
        ['Item', 'Qty', 'Price'],
        ['Widget', '3', '1.20'],
        ['Total spans two', '', '9.99'],
      ],
      boundaries: [0, 3000, 5000, 7000],
      tapExtra: grp([sprmTableBorders80(brc80(4, 1, 0))]),
    )
    ..para('After the table.')
    ..run('\x01', chpx: grp([fSpec(), picLocation(loc)]))
    ..endPara();
  w.header(0, HeaderKind.defaultHeader, (s) => s.para('Feature header'));
  w.header(0, HeaderKind.defaultFooter, (s) {
    s.run('Footer, page ');
    s.run(
      '\x13 PAGE \x14'
      '1\x15',
    );
    s.endPara();
  });
  w.lastSectionSprms = grp([
    sprm16(0xB01F, 12240),
    sprm16(0xB020, 15840),
    sprm16(0xB021, 1440),
    sprm16(0xB022, 1440),
  ]);
  return w.build();
}

/// A fast-saved style layout: many small pieces, mixed 8-bit and UTF-16,
/// stored in reverse file order, with a piece property modifier.
Uint8List fastSavedDoc() {
  final w = DocWriter(pieceChars: 9, reversePieces: true);
  w.pieceProps.addAll([null, bold(), null]);
  w.main
    ..para('Fast saved documents split their text into many pieces.')
    ..para('Привет, мир! café')
    ..para('The last paragraph is plain.');
  return w.build();
}

/// Two sections: portrait then landscape with two columns recorded.
Uint8List sectionsDoc() {
  final w = DocWriter(table1: false);
  w.main
    ..para('Section one, portrait.')
    ..para('More text in the first section.');
  w.sectionBreak(grp([sprm16(0xB01F, 12240), sprm16(0xB020, 15840)]));
  w.main.para('Section two, landscape.');
  w.header(0, HeaderKind.defaultHeader, (s) => s.para('Header one'));
  w.header(1, HeaderKind.defaultHeader, (s) => s.para('Header two'));
  w.lastSectionSprms = grp([
    sprm8(0x301D, 2),
    sprm16(0xB01F, 15840),
    sprm16(0xB020, 12240),
    sprm16(0x500B, 1),
  ]);
  return w.build();
}

/// `file name -> bytes` of every synthetic DOC fixture.
Map<String, Uint8List> syntheticDocFixtures() => {
  'doc_features.doc': featuresDoc(),
  'doc_fastsaved.doc': fastSavedDoc(),
  'doc_sections.doc': sectionsDoc(),
};
