// Unit tests of the DOC building blocks on crafted bytes: FIB, piece table,
// sprm walking/decoding (table driven), FKPs, style sheet, field
// instructions, header stories, pictures.
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/fields.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/fib.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/fkp.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/hdd.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/pictures.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/piece_table.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/sprm.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/stsh.dart';
import 'package:office_viewer/src/errors.dart';

import '../../helpers/png.dart';
import 'doc_writer.dart';

Uint8List _b(List<int> v) => Uint8List.fromList(v);

void main() {
  group('Fib', () {
    ({Uint8List word, Uint8List table, Uint8List data}) streams(DocWriter w) =>
        w.buildStreams();

    test('reads the story lengths and locations (1Table)', () {
      final w = DocWriter();
      w.main.para('hello');
      final fib = Fib.parse(streams(w).word);
      expect(fib.nFib, 0xC1);
      expect(fib.fWhichTblStm, isTrue);
      expect(fib.tableStreamName, '1Table');
      expect(fib.ccpText, 6);
      expect(fib.ccpFtn, 0);
      expect(fib.fEncrypted, isFalse);
      expect(fib.pair(FibPair.clx).lcb, greaterThan(0));
      expect(fib.pair(FibPair.plcfBteChpx).fc, greaterThan(0));
      expect(fib.pair(500), isA<FcLcb>()); // beyond the pairs: empty
      expect(fib.pair(500).isEmpty, isTrue);
    });

    test('0Table selection and fComplex', () {
      final w = DocWriter(table1: false, pieceChars: 3);
      w.main.para('hello world');
      final fib = Fib.parse(streams(w).word);
      expect(fib.fWhichTblStm, isFalse);
      expect(fib.tableStreamName, '0Table');
      expect(fib.fComplex, isTrue);
    });

    test('Word 6/95 and older are rejected by version', () {
      for (final (ident, nFib) in [
        (0xA5DC, 0x65), // Word 6
        (0xA5EC, 0x68), // Word 95 under the Word 97 magic
        (0xA5DB, 0x2D), // Word 2
      ]) {
        final word = streams(DocWriter()..main.para('x')).word;
        final d = word.buffer.asByteData();
        d.setUint16(0, ident, Endian.little);
        d.setUint16(2, nFib, Endian.little);
        expect(
          () => Fib.parse(word),
          throwsA(
            isA<UnsupportedFormatError>().having(
              (e) => e.message,
              'message',
              'Word 6/95 is not supported',
            ),
          ),
          reason: 'ident ${ident.toRadixString(16)}',
        );
      }
    });

    test('a bad magic number and a short stream are corrupt', () {
      final word = streams(DocWriter()..main.para('x')).word;
      word.buffer.asByteData().setUint16(0, 0x1234, Endian.little);
      expect(() => Fib.parse(word), throwsA(isA<CorruptDocumentError>()));
      expect(
        () => Fib.parse(Uint8List(10)),
        throwsA(isA<CorruptDocumentError>()),
      );
      final good = streams(DocWriter()..main.para('x')).word;
      expect(
        () => Fib.parse(Uint8List.sublistView(good, 0, 120)),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('fEncrypted: password for RC4/CryptoAPI, unsupported for XOR', () {
      final word = streams(DocWriter()..main.para('x')).word;
      final d = word.buffer.asByteData();
      d.setUint16(10, d.getUint16(10, Endian.little) | 0x0100, Endian.little);
      expect(() => Fib.parse(word), throwsA(isA<PasswordRequiredError>()));
      d.setUint16(10, d.getUint16(10, Endian.little) | 0x8000, Endian.little);
      expect(() => Fib.parse(word), throwsA(isA<UnsupportedFormatError>()));
    });
  });

  group('PieceTable', () {
    PieceTable parse(DocWriter w) {
      final s = w.buildStreams();
      final fib = Fib.parse(s.word);
      return PieceTable.parse(s.table, fib.pair(FibPair.clx), s.word);
    }

    test('8-bit pieces decode CP1252 including 0x80-0x9F', () {
      final w = DocWriter();
      w.main.run('€ “x” ™ é\r');
      final t = parse(w);
      expect(t.pieces.single.compressed, isTrue);
      expect(t.slice(0, t.length), '€ “x” ™ é\r');
    });

    test('UTF-16 pieces', () {
      final w = DocWriter();
      w.main.run('世界\u{1F600}\r');
      final t = parse(w);
      expect(t.pieces.single.compressed, isFalse);
      expect(t.slice(0, t.length), '世界\u{1F600}\r');
    });

    test('mixed pieces and the CP -> file offset mapping', () {
      final w = DocWriter(pieceChars: 4);
      w.main.run('abcdЖЗИЙefgh\r');
      final t = parse(w);
      expect(t.pieces.map((p) => p.compressed), [true, false, true, true]);
      expect(t.slice(0, t.length), 'abcdЖЗИЙefgh\r');
      // Compressed: 1 byte per char; UTF-16: 2.
      final p0 = t.pieces[0], p1 = t.pieces[1];
      expect(t.fcOf(1), p0.fcByte + 1);
      expect(t.fcOf(5), p1.fcByte + 2);
      expect(t.fcOf(100), isNull);
      expect(t.pieceIndexOf(4), 1);
      expect(t.pieceIndexOf(8), 2);
      expect(t.pieceIndexOf(-1), -1);
    });

    test('a piece outside the stream or backwards positions are corrupt', () {
      final w = DocWriter();
      w.main.para('hello');
      final s = w.buildStreams();
      final fib = Fib.parse(s.word);
      expect(
        () => PieceTable.parse(
          s.table,
          fib.pair(FibPair.clx),
          Uint8List.sublistView(s.word, 0, 0x7F0),
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
      final clx = fib.pair(FibPair.clx);
      final bad = Uint8List.fromList(s.table);
      // Swap CP[0] and CP[1] of the PlcPcd to make them non-increasing.
      final d = bad.buffer.asByteData();
      final plc = clx.fc + 5;
      d.setUint32(plc, 9, Endian.little);
      expect(
        () => PieceTable.parse(bad, clx, s.word),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('text bigger than the file is refused', () {
      final w = DocWriter();
      w.main.para('hello');
      final s = w.buildStreams();
      final fib = Fib.parse(s.word);
      expect(
        () => PieceTable.parse(
          s.table,
          fib.pair(FibPair.clx),
          s.word,
          maxChars: 3,
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('sprm walking', () {
    test('operand sizes by spra and skipping unknown opcodes', () {
      // spra 0/1: 1 byte, 2/4/5: 2 bytes, 3: 4 bytes, 7: 3 bytes, 6: var.
      final grp = _b([
        0x35, 0x08, 0x01, // 0x0835 spra 0
        0x43, 0x4A, 0x20, 0x00, // 0x4A43 spra 2
        0x03, 0x6A, 1, 2, 3, 4, // 0x6A03 spra 3
        0x16, 0xE8, 1, 2, 3, // 0xE816 spra 7 (3 bytes)
        0x0D, 0xC6, 0x02, 0xAA, 0xBB, // 0xC60D spra 6, 2 data bytes
        0x42, 0x2A, 0x06, // sprmCIco (after the unknowns)
      ]);
      final seen = [for (final s in readSprms(grp)) (s.opcode, s.length)];
      expect(seen, [
        (0x0835, 1),
        (0x4A43, 2),
        (0x6A03, 4),
        (0xE816, 3),
        (0xC60D, 3),
        (0x2A42, 1),
      ]);
      final c = CharProps();
      applyCharGrpprl(c, grp);
      expect(c.bold, isTrue);
      expect(c.hps, 32);
      expect(c.picLoc, 0x04030201);
      expect(c.color, 0xFF0000);
    });

    test('a truncated last sprm ends the walk without error', () {
      expect([
        for (final s in readSprms(_b([0x43, 0x4A, 0x20]))) s.opcode,
      ], isEmpty);
      expect(
        [
          for (final s in readSprms(_b([0x35, 0x08, 0x01, 0x43]))) s.opcode,
        ],
        [0x0835],
      );
      expect([for (final s in readSprms(_b([]))) s], isEmpty);
    });

    test('unknown sprms are counted', () {
      final stats = SprmStats();
      applyCharGrpprl(
        CharProps(),
        _b([0x73, 0x48, 1, 0, 0x35, 0x08, 1]),
        stats: stats,
      );
      expect(stats.unknown, {0x4873: 1});
    });

    test('sprmTDefTable size accepts the cb + 1 convention', () {
      final def = sprmTDefTable([0, 500, 1000]);
      final more = sprm8(0x0835, 1);
      final items = [
        for (final s in readSprms(_b([...def, ...more]))) s,
      ];
      expect(items.map((s) => s.opcode), [0xD608, 0x0835]);
      expect(items.first.dataLength, 1 + 2 * 3 + 20 * 2);
    });
  });

  group('sprm decoding (table driven)', () {
    test('character properties', () {
      final cases = <(String, List<int>, bool Function(CharProps))>[
        ('bold', bold(), (c) => c.bold == true),
        ('bold off', bold(false), (c) => c.bold == false),
        ('italic', italic(), (c) => c.italic == true),
        ('strike', strike(), (c) => c.strike == true),
        ('dstrike', sprm8(0x2A53, 1), (c) => c.dstrike == true),
        ('small caps', sprm8(0x083A, 1), (c) => c.smallCaps == true),
        ('caps', caps(), (c) => c.caps == true),
        ('vanish', vanish(), (c) => c.vanish == true),
        ('underline words', underline(2), (c) => c.ulKind == 2),
        ('size', fontSize(25), (c) => c.hps == 25),
        ('font ascii', fontAscii(7), (c) => c.ftcAscii == 7),
        ('font far east', sprm16(0x4A50, 8), (c) => c.ftcFe == 8),
        ('font other', sprm16(0x4A51, 9), (c) => c.ftcOther == 9),
        ('ico red', colorIco(6), (c) => c.color == 0xFF0000),
        ('ico auto', colorIco(0), (c) => c.color == autoColor),
        ('cv', colorRgb(1, 2, 3), (c) => c.color == 0x010203),
        ('cv auto', [0x70, 0x68, 1, 2, 3, 0xFF], (c) => c.color == autoColor),
        ('highlight yellow', highlight(7), (c) => c.highlight == 0xFFFF00),
        ('superscript', superscript(), (c) => c.iss == 1),
        ('subscript', subscript(), (c) => c.iss == 2),
        ('raise', sprm16(0x4845, 0xFFFE), (c) => c.hpsPos == -2),
        ('char style', charStyle(5), (c) => c.istd == 5),
        ('special', fSpec(), (c) => c.fSpec == true),
        ('pic location', picLocation(1234), (c) => c.picLoc == 1234),
        ('symbol', [0x09, 0x6A, 4, 0, 0xB7, 0xF0], (c) => c.symFtc == 4),
      ];
      for (final (name, g, check) in cases) {
        final c = CharProps();
        applyCharGrpprl(c, _b(g));
        expect(check(c), isTrue, reason: name);
      }
    });

    test('toggles: 0x80 keeps, 0x81 inverts', () {
      CharProps run(List<int> g, {bool? initial}) {
        final c = CharProps()..bold = initial;
        applyCharGrpprl(c, _b(g));
        return c;
      }

      expect(run(sprm8(0x0835, 0x80), initial: true).bold, isTrue);
      expect(run(sprm8(0x0835, 0x80), initial: false).bold, isFalse);
      expect(run(sprm8(0x0835, 0x81), initial: true).bold, isFalse);
      expect(run(sprm8(0x0835, 0x81), initial: null).bold, isTrue);
    });

    test('sprmCPlain resets formatting but keeps the style', () {
      final c = CharProps();
      applyCharGrpprl(
        c,
        _b([...charStyle(3), ...bold(), ...fontSize(30), ...sprm8(0x2A33, 0)]),
      );
      expect(c.bold, isNull);
      expect(c.hps, isNull);
      expect(c.istd, 3);
    });

    test('paragraph properties', () {
      final cases = <(String, List<int>, bool Function(ParaProps))>[
        ('jc center', justify(1), (p) => p.jc == 1),
        ('jc80', sprm8(0x2403, 3), (p) => p.jc == 3),
        ('left', indentLeft(720), (p) => p.left == 720),
        ('left80', sprm16(0x840F, 100), (p) => p.left == 100),
        ('right', indentRight(-5), (p) => p.right == -5),
        ('first', indentFirst(-360), (p) => p.first == -360),
        ('first80', sprm16(0x8411, 50), (p) => p.first == 50),
        ('before', spaceBefore(240), (p) => p.before == 240),
        ('after', spaceAfter(60), (p) => p.after == 60),
        (
          'line multiple',
          lineSpacing(480),
          (p) => p.lineVal == 480 && p.lineMult == true,
        ),
        (
          'line exact',
          lineSpacing(-300, multiple: false),
          (p) => p.lineVal == -300 && p.lineMult == false,
        ),
        ('keep', sprm8(0x2405, 1), (p) => p.keep == true),
        ('keep next', keepNext(), (p) => p.keepNext == true),
        (
          'page break before',
          pageBreakBefore(),
          (p) => p.pageBreakBefore == true,
        ),
        ('outline', outlineLevel(2), (p) => p.outlineLevel == 2),
        ('ilfo', ilfo(3), (p) => p.ilfo == 3),
        ('ilvl', ilvl(4), (p) => p.ilvl == 4),
        ('in table', inTable(), (p) => p.inTable == true),
        ('ttp', ttp(), (p) => p.ttp == true),
        ('itap', sprm32(0x6649, 2), (p) => p.itap == 2),
        ('inner cell', sprm8(0x244B, 1), (p) => p.innerCell == true),
        ('inner ttp', sprm8(0x244C, 1), (p) => p.innerTtp == true),
        ('huge papx', sprm32(0x6646, 99), (p) => p.hugeFc == 99),
        (
          'bottom border (BRC80)',
          sprm32(0x6426, 0x00010108),
          (p) => p.borderBottom?.widthEighths == 8 && p.borderBottom?.type == 1,
        ),
      ];
      for (final (name, g, check) in cases) {
        final p = ParaProps();
        applyParaGrpprl(p, _b(g));
        expect(check(p), isTrue, reason: name);
      }
    });

    test('tab stops (variable, both forms) are skipped by size', () {
      // sprmPChgTabsPapx with 255 cb is walked via its contents.
      final tabs = [
        0x15, 0xC6, 0xFF, // sprmPChgTabs, cb = 255
        1, 0x10, 0x00, 0x00, // itbdDelMax = 1: dxaDel (2) + tbd (1)
        1, 0x20, 0x00, 0x01, // itbdAddMax = 1: dxaAdd (2) + tbd (1)
      ];
      final items = [
        for (final s in readSprms(_b([...tabs, ...justify(2)]))) s,
      ];
      expect(items.map((s) => s.opcode), [0xC615, 0x2461]);
    });

    test('table properties: grid, merges, shading, borders, height', () {
      final p = ParaProps();
      applyParaGrpprl(
        p,
        _b([
          ...ttp(),
          ...sprmTDefTable(
            [-108, 1000, 2500],
            tcFlags: [0x0001 | (1 << 7), 0x0002 | 0x0040],
          ),
          ...sprm16(0x9407, 0xFE70), // -400: exact
          ...sprm8(0x3404, 1),
          ...sprmTableBorders80(brc80(4, 1, 6)),
          // sprmTDefTableShd80: two cells: solid red (ipat 1, fore ico 6),
          // clear (ipat 0).
          ...sprmVar(0xD609, [...u16le((1 << 10) | 6), ...u16le(0)]),
        ]),
      );
      final t = p.tap!;
      expect(t.boundaries, [-108, 1000, 2500]);
      expect(t.tcs, hasLength(2));
      expect(t.tcs[0].firstMerged, isTrue);
      expect(t.tcs[0].vertAlign, 1);
      expect(t.tcs[1].merged, isTrue);
      expect(t.tcs[1].vertRestart, isTrue);
      expect(t.rowHeight, -400);
      expect(t.header, isTrue);
      expect(t.top?.rgb, 0xFF0000);
      expect(t.insideH?.widthEighths, 4);
      expect(t.tcs[0].fill, 0xFF0000);
      expect(t.tcs[1].fill, isNull);
    });

    test('shading blends percentage patterns', () {
      expect(shdFill(0x000000, 0xFFFFFF, 0), 0xFFFFFF);
      expect(shdFill(0xFF0000, null, 1), 0xFF0000);
      expect(shdFill(0x000000, 0xFFFFFF, 8), 0x808080); // 50%
      expect(shdFill(null, null, 0), isNull);
    });

    test('section properties', () {
      final s = SectionProps();
      applySectionGrpprl(
        s,
        _b([
          ...sprm16(0xB01F, 11906),
          ...sprm16(0xB020, 16838),
          ...sprm16(0xB021, 1000),
          ...sprm16(0xB022, 1100),
          ...sprm16(0x9023, 0xFFFF - 1440 + 1), // -1440: exact top margin
          ...sprm16(0x9024, 1200),
          ...sprm16(0xB025, 100),
          ...sprm16(0xB017, 600),
          ...sprm16(0xB018, 650),
          ...sprm8(0x301D, 2),
          ...sprm16(0x500B, 2),
          ...sprm16(0x900C, 360),
          ...sprm8(0x3009, 0),
          ...sprm8(0x300A, 1),
        ]),
      );
      expect(s.xaPage, 11906);
      expect(s.yaPage, 16838);
      expect(s.dxaLeft, 1000);
      expect(s.dxaRight, 1100);
      expect(s.dyaTop, -1440);
      expect(s.dyaBottom, 1200);
      expect(s.dzaGutter, 100);
      expect(s.dyaHdrTop, 600);
      expect(s.dyaHdrBottom, 650);
      expect(s.orientation, 2);
      expect(s.columns, 3);
      expect(s.columnSpace, 360);
      expect(s.bkc, 0);
      expect(s.titlePage, isTrue);
      // Defaults when nothing is specified.
      final d = SectionProps();
      expect(
        [d.xaPage, d.yaPage, d.dxaLeft, d.dyaTop],
        [12240, 15840, 1800, 1440],
      );
    });

    test('borders: nil, none and colours', () {
      expect(Brc.parse80(_b([255, 255, 255, 255]), 0), isNull);
      final b = Brc.parse80(_b([8, 3, 6, 0]), 0)!;
      expect(
        (b.widthEighths, b.type, b.rgb, b.isDouble),
        (8, 3, 0xFF0000, true),
      );
      expect(Brc.parse80(_b([0, 0, 0, 0]), 0)!.isNone, isTrue);
      final w = Brc.parse(_b([0x12, 0x34, 0x56, 0, 6, 1, 0, 0]), 0)!;
      expect((w.widthEighths, w.type, w.rgb), (6, 1, 0x123456));
      expect(Brc.parse(_b([0, 0, 0, 0xFF, 2, 1, 0, 0]), 0)!.rgb, isNull);
    });

    test('ico palette', () {
      expect(icoToRgb(0), isNull);
      expect(icoToRgb(1), 0x000000);
      expect(icoToRgb(8), 0xFFFFFF);
      expect(icoToRgb(16), 0xC0C0C0);
      expect(icoToRgb(17), isNull);
    });
  });

  group('FKP', () {
    /// Packs and reads back runs through the writer's FKP layout.
    test('CHPX and PAPX runs are found by file offset', () {
      final w = DocWriter();
      w.main
        ..run('aa', chpx: bold())
        ..run('bbbb')
        ..run('cc', chpx: italic())
        ..endPara(istd: 0, papx: justify(1))
        ..para('second', papx: grp([indentLeft(100), spaceBefore(20)]));
      final s = w.buildStreams();
      final fib = Fib.parse(s.word);
      final chpx = FcRuns.readChpx(
        s.word,
        s.table,
        fib.pair(FibPair.plcfBteChpx),
      );
      final papx = FcRuns.readPapx(
        s.word,
        s.table,
        fib.pair(FibPair.plcfBtePapx),
      );
      const text = 0x800;
      expect(chpx.indexOf(text - 1), -1);
      final i0 = chpx.indexOf(text);
      expect(chpx.endOf(i0) - chpx.startOf(i0), 2);
      final c0 = CharProps();
      applyCharGrpprl(
        c0,
        s.word,
        start: chpx.grpStart(i0),
        end: chpx.grpEnd(i0),
      );
      expect(c0.bold, isTrue);
      // The plain "bbbb" run has no properties: lookup misses, and the next
      // run start is reported for segmenting.
      expect(chpx.indexOf(text + 2), -1);
      expect(chpx.nextStartAfter(text + 2), text + 6);
      final i2 = chpx.indexOf(text + 6);
      final c2 = CharProps();
      applyCharGrpprl(
        c2,
        s.word,
        start: chpx.grpStart(i2),
        end: chpx.grpEnd(i2),
      );
      expect(c2.italic, isTrue);
      expect(chpx.nextStartAfter(10 * 1000 * 1000), isNull);
      // Paragraphs: two runs with their sprms.
      expect(papx.length, 2);
      final p0 = ParaProps();
      applyParaGrpprl(p0, s.word, start: papx.grpStart(0), end: papx.grpEnd(0));
      expect(p0.jc, 1);
      final p1 = ParaProps();
      applyParaGrpprl(p1, s.word, start: papx.grpStart(1), end: papx.grpEnd(1));
      expect(p1.left, 100);
      expect(p1.before, 20);
    });

    test('a PAPX entry with an even size uses the extended size byte', () {
      // istd (2) + 2 sprm bytes + ... = even total: the writer picks cb = 0.
      final w = DocWriter();
      w.main.para('x', papx: _b([0x07, 0x24, 1, 0])); // 2 + 4 = 6, even
      final s = w.buildStreams();
      final fib = Fib.parse(s.word);
      final papx = FcRuns.readPapx(
        s.word,
        s.table,
        fib.pair(FibPair.plcfBtePapx),
      );
      final p = ParaProps();
      applyParaGrpprl(p, s.word, start: papx.grpStart(0), end: papx.grpEnd(0));
      expect(p.pageBreakBefore, isTrue);
    });

    test('bin tables outside the file or pages past the end are skipped', () {
      final s = DocWriter().buildStreams();
      expect(FcRuns.readChpx(s.word, s.table, const FcLcb(0, 99999)).length, 0);
      final warnings = <String>[];
      // A PlcBte whose only page number points past the stream.
      final table = _b([...u32le(0), ...u32le(10), ...u32le(0x3FFFFF)]);
      expect(
        FcRuns.readChpx(
          s.word,
          table,
          const FcLcb(0, 12),
          warn: warnings.add,
        ).length,
        0,
      );
      expect(warnings, isNotEmpty);
    });
  });

  group('StyleSheet', () {
    test('inheritance order, defaults and the style id convention', () {
      final w = DocWriter();
      w.styles
        ..add(StyleSpec('heading 1', chpx: grp([bold(), fontSize(40)])))
        ..add(StyleSpec('Heading 2, h2', basedOn: 1, chpx: fontSize(30)))
        ..add(StyleSpec('Body Text', papx: spaceAfter(120)));
      final s = w.buildStreams();
      final fib = Fib.parse(s.word);
      final sheet = StyleSheet.parse(s.table, fib.pair(FibPair.stshf));
      expect(sheet.styles, hasLength(4));
      final h2 = sheet.resolve(2);
      expect(h2.chp.bold, isTrue); // from the base
      expect(h2.chp.hps, 30); // overridden
      expect(sheet.resolve(3).pap.after, 120);
      expect(sheet[2]!.styleId, 'Heading2');
      expect(sheet[3]!.styleId, 'BodyText');
      expect(sheet[2]!.basedOn, 1);
      expect(sheet[0]!.basedOn, -1);
      // Defaults: 10 pt, the stshi default font.
      expect(sheet.resolve(0).chp.hps, 20);
      expect(sheet.resolve(0).chp.ftcAscii, 0);
      // An unknown istd resolves to the defaults.
      expect(sheet.resolve(99).chp.hps, 20);
      expect(sheet[99], isNull);
    });

    test('character styles carry only what they set', () {
      final w = DocWriter();
      w.styles.add(StyleSpec('Emphasis', stk: 2, chpx: italic()));
      final s = w.buildStreams();
      final sheet = StyleSheet.parse(
        s.table,
        Fib.parse(s.word).pair(FibPair.stshf),
      );
      final e = sheet.resolve(1);
      expect(e.chp.italic, isTrue);
      expect(e.chp.hps, isNull);
    });

    test(
      'a damaged header is corrupt, an empty location is an empty sheet',
      () {
        expect(
          StyleSheet.parse(Uint8List(8), const FcLcb(0, 8)).styles,
          isEmpty,
        );
        final bad = _b([...u16le(4), ...List<int>.filled(30, 0)]);
        expect(
          () => StyleSheet.parse(bad, const FcLcb(0, 32)),
          throwsA(isA<CorruptDocumentError>()),
        );
      },
    );

    test('the font table maps indices to typefaces', () {
      final w = DocWriter();
      final s = w.buildStreams();
      final fib = Fib.parse(s.word);
      final fonts = FontTable.parse(s.table, fib.pair(FibPair.sttbfFfn));
      expect(fonts.names, ['Times New Roman', 'Arial', 'Courier New']);
      expect(fonts.nameOf(1), 'Arial');
      expect(fonts.nameOf(9), isNull);
      expect(fonts.nameOf(null), isNull);
    });
  });

  group('field instructions', () {
    test('HYPERLINK forms', () {
      FieldInstruction f(String s) => FieldInstruction.parse(s);
      expect(f(' HYPERLINK "http://a.b/c" ').hyperlink, 'http://a.b/c');
      expect(f(r' HYPERLINK \l "bm1" ').hyperlink, '#bm1');
      expect(
        f(r' HYPERLINK "http://a.b" \l "frag" ').hyperlink,
        'http://a.b#frag',
      );
      expect(
        f(r' HYPERLINK "mailto:x@y.z" \o "tip" ').hyperlink,
        'mailto:x@y.z',
      );
      expect(
        f(' hyperlink http://nospace.example ').hyperlink,
        'http://nospace.example',
      );
      expect(f(' PAGE ').hyperlink, isNull);
      expect(f(' HYPERLINK ').hyperlink, isNull);
    });

    test('type, switches and page-number detection', () {
      final f = FieldInstruction.parse(r' PAGEREF _Toc1 \h ');
      expect(f.type, 'PAGEREF');
      expect(f.args, ['_Toc1']);
      expect(f.switches.containsKey('h'), isTrue);
      expect(f.isPageNumber, isFalse);
      expect(
        FieldInstruction.parse(' PAGE \\* MERGEFORMAT ').isPageNumber,
        isTrue,
      );
      expect(FieldInstruction.parse('NUMPAGES').isPageNumber, isTrue);
      expect(FieldInstruction.parse('').type, '');
      expect(FieldInstruction.parse(r'\* x').type, '');
    });

    test('PlcfFldMom marks', () {
      final cps = [0, 5, 9, 12];
      final data = [
        0x13, 88, // begin HYPERLINK
        0x14, 0, // separator
        0x15, 0x80, // end
      ];
      final t = _b([for (final c in cps) ...u32le(c), ...data]);
      final plc = FieldPlc.parse(t, FcLcb(0, t.length));
      expect(plc.marks, hasLength(3));
      expect(plc.typeAt(0), 88);
      expect(plc.typeAt(5), isNull); // a separator, not a begin
      expect(plc.typeAt(77), isNull);
      expect(FieldPlc.nameOfFlt(33), 'PAGE');
      expect(FieldPlc.nameOfFlt(999), isNull);
    });
  });

  group('header stories', () {
    test('per-section stories are located by the six-story stride', () {
      // 6 separators (empty), then section 0: even header "ab"(2),
      // default header "cde"(3), then empty ones.
      final cps = [
        0, 0, 0, 0, 0, 0, // separators' starts/ends
        0, 2, 5, 5, 5, 5, 5, // section 0 stories
        5, 5, 5, 5, 5, 5, 6, // section 1: default footer is [5,6)... see below
      ];
      final t = _b([for (final c in cps) ...u32le(c)]);
      final h = HeaderStories.parse(
        t,
        FcLcb(0, t.length),
        headerStart: 100,
        ccpHdd: 6,
        sectionCount: 2,
      );
      expect(h.sections, hasLength(2));
      final s0 = h.sections[0];
      expect(s0.evenHeader!.start, 100);
      expect(s0.evenHeader!.end, 102);
      expect(s0.defaultHeader!.start, 102);
      expect(s0.defaultHeader!.end, 105);
      expect(s0.defaultFooter!.isEmpty, isTrue);
      final s1 = h.sections[1];
      expect(s1.firstFooter, isNotNull);
    });

    test('no header text means no stories', () {
      final h = HeaderStories.parse(
        _b([...u32le(0), ...u32le(0)]),
        const FcLcb(0, 8),
        headerStart: 0,
        ccpHdd: 0,
        sectionCount: 1,
      );
      expect(h.sections, isEmpty);
    });
  });

  group('picture records', () {
    test('PNG in an FBSE, DIB wrapping and a broken metafile placeholder', () {
      final w = DocWriter();
      final png = solidPng(1, 2, 3);
      final at = w.addPicture(png, widthPt: 50, heightPt: 25);
      final pic = readPicture(w.buildStreams().data, at)!;
      expect(pic.kind, 'bitmap');
      expect(pic.extension, 'png');
      expect(pic.bytes, png);
      expect(pic.widthPt, 50);
      expect(pic.heightPt, 25);

      final emfAt = w.addPicture(_b([1, 2, 3, 4]), blipType: 0xF01A);
      final emf = readPicture(w.buildStreams().data, emfAt)!;
      expect(emf.kind, 'metafile');
      expect(emf.bytes, isNull);
    });

    test('an EMF picture keeps its (inflated) bytes', () {
      final emf = List.generate(120, (i) => i & 0xFF);
      final z = const ZLibEncoder().encode(emf);
      final w = DocWriter();
      // The metafile BLIP header after the UID: cbSize, rcBounds, ptSize,
      // cbSave, compression (0 = deflate), filter.
      final at = w.addPicture(
        _b([
          ...u32le(emf.length),
          ...List.filled(24, 0),
          ...u32le(z.length),
          0,
          0xFE,
          ...z,
        ]),
        blipType: 0xF01A,
      );
      final pic = readPicture(w.buildStreams().data, at)!;
      expect(pic.kind, 'metafile');
      expect(pic.extension, 'emf');
      expect(pic.bytes, emf);
    });

    test('bad offsets and sizes return null', () {
      final w = DocWriter();
      w.addPicture(solidPng(1, 2, 3));
      final data = w.buildStreams().data;
      expect(readPicture(data, -1), isNull);
      expect(readPicture(data, data.length), isNull);
      expect(readPicture(data, data.length - 10), isNull);
      // lcb larger than the stream.
      final bad = Uint8List.fromList(data);
      bad.buffer.asByteData().setUint32(0, 0x7FFFFFFF, Endian.little);
      expect(readPicture(bad, 0), isNull);
      expect(readPicture(Uint8List(0), 0), isNull);
    });

    test('a picture without a BLIP keeps its size', () {
      final data = Uint8List(68);
      final d = data.buffer.asByteData();
      d.setUint32(0, 68, Endian.little);
      d.setUint16(4, 68, Endian.little);
      d.setInt16(28, 2000, Endian.little);
      d.setInt16(30, 1000, Endian.little);
      d.setUint16(32, 500, Endian.little); // 50%
      d.setUint16(34, 1000, Endian.little);
      final pic = readPicture(data, 0)!;
      expect(pic.kind, 'unknown');
      expect(pic.widthPt, 50);
      expect(pic.heightPt, 50);
    });
  });
}
