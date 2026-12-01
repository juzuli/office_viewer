import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/legacy/xls/biff_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/xls/sst.dart';
import 'package:office_viewer/src/engines/office/legacy/xls/xls_to_ir.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/cell_ref.dart';

import '../helpers/biff_writer.dart';
import '../helpers/cfb_writer.dart';

XlsxWorkbook _read(
  List<SheetSpec> sheets, {
  List<Object> sst = const [],
  List<Uint8List>? styles,
  bool date1904 = false,
  int sstMaxPayload = 8224,
  bool includeHidden = false,
  ResourceLimits limits = ResourceLimits.defaults,
}) => XlsReader(limits: limits, includeHidden: includeHidden).readStream(
  buildWorkbookStream(
    sheets: sheets,
    sst: sst,
    styles: styles,
    date1904: date1904,
    sstMaxPayload: sstMaxPayload,
  ),
);

XlsxWorkbook _one(
  List<Uint8List> body, {
  List<Object> sst = const [],
  List<Uint8List>? styles,
  bool date1904 = false,
}) =>
    _read([SheetSpec('S', body)], sst: sst, styles: styles, date1904: date1904);

/// The display text of [a1] on sheet [sheet], through the same sheet index the
/// painter uses.
String _shown(XlsxWorkbook wb, String a1, {int sheet = 0}) {
  final idx = XlsxSheetIndex.build(wb.sheets[sheet], wb);
  final ref = CellRef.parse(a1)!;
  final i = idx.cellAt(ref.col, ref.row);
  return i < 0 ? '<none>' : idx.texts[i];
}

XlsxCell _cell(XlsxWorkbook wb, String a1, {int sheet = 0}) =>
    wb.sheets[sheet].cells[a1]!;

List<Uint8List> _styles({
  List<Uint8List>? fonts,
  List<Uint8List> formats = const [],
  List<XfSpec> xfs = const [],
  List<Uint8List> extra = const [],
}) => [
  ...(fonts ?? [for (var i = 0; i < 5; i++) Biff.font('Arial')]),
  ...formats,
  ...extra,
  Biff.xf(const XfSpec(style: true)),
  Biff.xf(const XfSpec()),
  for (final x in xfs) Biff.xf(x),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('workbook globals', () {
    test('sheet names, order and hidden state', () {
      final sheets = [
        SheetSpec('Visible', [Biff.number(0, 0, 1, 1)]),
        SheetSpec('Hidden', [Biff.number(0, 0, 1, 2)], state: 1),
        SheetSpec('VeryHidden', [Biff.number(0, 0, 1, 3)], state: 2),
        SheetSpec('Last', [Biff.number(0, 0, 1, 4)]),
      ];
      final wb = _read(sheets);
      expect(wb.sheets.map((s) => s.name), ['Visible', 'Last']);
      expect(wb.sheets.map((s) => s.index), [0, 1]);
      expect(wb.sheets.every((s) => !s.hidden), isTrue);

      final all = _read(sheets, includeHidden: true);
      expect(all.sheets.map((s) => s.name), [
        'Visible',
        'Hidden',
        'VeryHidden',
        'Last',
      ]);
      expect(all.sheets.map((s) => s.hidden), [false, true, true, false]);
      expect(_cell(all, 'A1', sheet: 2).rawValue, '3');
    });

    test('a chart sheet is skipped with a warning', () {
      final wb = _read([
        SheetSpec('Data', [Biff.number(0, 0, 1, 1)]),
        SheetSpec('Chart1', const [], type: 2),
      ]);
      expect(wb.sheets.map((s) => s.name), ['Data']);
      expect(wb.warnings, contains(contains('Chart sheet "Chart1"')));
    });

    test('UTF-16 sheet names and DATEMODE', () {
      final wb = _read([
        SheetSpec('Tabelleä中', [Biff.number(0, 0, 1, 1)]),
      ], date1904: true);
      expect(wb.sheets.single.name, 'Tabelleä中');
      expect(wb.date1904, isTrue);
      expect(_read([SheetSpec('A', const [])]).date1904, isFalse);
    });

    test('a workbook with no sheets reads as empty', () {
      expect(_read(const []).sheets, isEmpty);
    });
  });

  group('shared strings', () {
    test('plain, accented, UTF-16 and empty strings', () {
      final wb = _one(
        [
          Biff.labelSst(0, 0, 1, 0),
          Biff.labelSst(0, 1, 1, 1),
          Biff.labelSst(0, 2, 1, 2),
          Biff.labelSst(0, 3, 1, 3),
        ],
        sst: ['hello', 'café', '中文 text', ''],
      );
      expect(wb.sharedStrings, ['hello', 'café', '中文 text', '']);
      expect(_shown(wb, 'A1'), 'hello');
      expect(_shown(wb, 'B1'), 'café');
      expect(_shown(wb, 'C1'), '中文 text');
      expect(_cell(wb, 'A1').type, 's');
    });

    test('a UTF-16 string that happens to be Latin-1 range stays intact', () {
      final wb = _one(
        [Biff.labelSst(0, 0, 1, 0)],
        sst: [const SstEntry('abc', utf16: true)],
      );
      expect(wb.sharedStrings, ['abc']);
    });

    test('rich text runs and phonetic data are skipped', () {
      final wb = _one(
        [Biff.labelSst(0, 0, 1, 0), Biff.labelSst(0, 1, 1, 1)],
        sst: [
          const SstEntry('rich', richRuns: 3),
          const SstEntry('phon', extBytes: 20),
          const SstEntry('both', richRuns: 2, extBytes: 7),
          'after',
        ],
      );
      expect(wb.sharedStrings, ['rich', 'phon', 'both', 'after']);
    });

    test('strings split across CONTINUE records at every position', () {
      // Long enough strings and tiny record limits force splits inside the
      // characters (with a repeated flags byte) and between strings.
      final strings = <Object>[
        'The quick brown fox jumps over the lazy dog',
        '中文字符串测试中文字符',
        'mixed: café € 100',
        const SstEntry('rich text spanning records', richRuns: 5, extBytes: 11),
        'x',
        '',
        'tail string with some more characters in it',
      ];
      final expected = [
        for (final s in strings) s is SstEntry ? s.text : s as String,
      ];
      for (var limit = 14; limit < 70; limit++) {
        final records = buildSst(strings, maxPayload: limit);
        final stream = BytesBuilder();
        for (final r in records) {
          stream.add(r);
        }
        final reader = BiffReader(stream.toBytes());
        final rec = reader.next()!;
        expect(rec.id, 0x00FC);
        final result = parseSst(rec);
        expect(result.strings, expected, reason: 'maxPayload $limit');
        expect(result.truncated, isFalse);
      }
    });

    test('a workbook whose SST needs several CONTINUE records', () {
      final strings = [for (var i = 0; i < 300; i++) 'String number $i é'];
      final wb = _read(
        [
          SheetSpec('S', [
            Biff.labelSst(0, 0, 1, 0),
            Biff.labelSst(1, 0, 1, 299),
          ]),
        ],
        sst: strings,
        sstMaxPayload: 97,
      );
      expect(wb.sharedStrings, strings);
      expect(_shown(wb, 'A2'), 'String number 299 é');
    });

    test('a continuation that switches between compressed and UTF-16', () {
      // The flags byte after the boundary decides the width of the rest, even
      // when it differs from the first part (legal in BIFF8).
      final first = BytesBuilder()
        ..add([1, 0, 0, 0, 1, 0, 0, 0]) // total 1, unique 1
        ..add([6, 0, 0]) // cch 6, compressed
        ..add('abc'.codeUnits);
      final cont = BytesBuilder()
        ..add([1]) // continuation: now UTF-16
        ..add([0x2D, 0x4E, 0x87, 0x65, 0x21, 0x00]); // two CJK + '!'
      final stream = BytesBuilder()
        ..add(Biff.record(0x00FC, first.toBytes()))
        ..add(Biff.record(0x003C, cont.toBytes()));
      final rec = BiffReader(stream.toBytes()).next()!;
      expect(parseSst(rec).strings, ['abc中文!']);
    });

    test('lying counts and a cut record do not over-read', () {
      // Declares 1000 strings but holds two.
      final w = BytesBuilder()
        ..add([0xE8, 0x03, 0, 0, 0xE8, 0x03, 0, 0])
        ..add([2, 0, 0, 0x61, 0x62])
        ..add([1, 0, 0, 0x63])
        ..add([9, 0, 0, 0x64]); // cut: cch 9 but one byte
      final rec = BiffReader(Biff.record(0x00FC, w.toBytes())).next()!;
      final r = parseSst(rec);
      expect(r.strings, ['ab', 'c']);
      expect(r.truncated, isTrue);
      expect(r.declaredUnique, 1000);
    });

    test('an out-of-range LABELSST index is ignored with a warning', () {
      final wb = _one([Biff.labelSst(0, 0, 1, 9)], sst: ['only']);
      expect(wb.warnings, contains(contains('Shared string index')));
      expect(_shown(wb, 'A1'), '');
    });
  });

  group('cell records', () {
    test('NUMBER and LABEL', () {
      final wb = _one([
        Biff.number(0, 0, 1, 3.25),
        Biff.number(0, 1, 1, -17),
        Biff.number(0, 2, 1, 1e21),
        Biff.number(0, 3, 1, 0.1),
        Biff.label(1, 0, 1, 'inline text'),
        Biff.label(1, 1, 1, 'über 中'),
      ]);
      expect(_cell(wb, 'A1').rawValue, '3.25');
      expect(_cell(wb, 'B1').rawValue, '-17');
      expect(_shown(wb, 'A1'), '3.25');
      expect(_shown(wb, 'B1'), '-17');
      expect(double.parse(_cell(wb, 'C1').rawValue!), 1e21);
      expect(_cell(wb, 'D1').rawValue, '0.1');
      expect(_shown(wb, 'A2'), 'inline text');
      expect(_shown(wb, 'B2'), 'über 中');
      expect(_cell(wb, 'A2').type, 'inlineStr');
    });

    test('RK: integers, x100 integers, doubles and x100 doubles', () {
      final wb = _one([
        Biff.rk(0, 0, 1, Rk.integer(42)),
        Biff.rk(0, 1, 1, Rk.integer(-42)),
        Biff.rk(0, 2, 1, Rk.integer(1234, div100: true)), // 12.34
        Biff.rk(0, 3, 1, Rk.integer(-5, div100: true)), // -0.05
        Biff.rk(0, 4, 1, Rk.double_(1.5)),
        Biff.rk(0, 5, 1, Rk.double_(2.5, div100: true)), // 0.025
        Biff.rk(0, 6, 1, Rk.double_(-1024.0)),
        Biff.rk(0, 7, 1, Rk.integer(0)),
        Biff.rk(0, 8, 1, Rk.integer(0x1FFFFFFF)), // largest positive 30-bit
        Biff.rk(0, 9, 1, Rk.integer(-0x20000000)), // smallest negative
      ]);
      double v(String a1) => double.parse(_cell(wb, a1).rawValue!);
      expect(v('A1'), 42);
      expect(v('B1'), -42);
      expect(v('C1'), 12.34);
      expect(v('D1'), -0.05);
      expect(v('E1'), 1.5);
      expect(v('F1'), 0.025);
      expect(v('G1'), -1024);
      expect(v('H1'), 0);
      expect(v('I1'), 0x1FFFFFFF);
      expect(v('J1'), -0x20000000);
    });

    test('decodeRk on the four encodings', () {
      expect(decodeRk(0x00000002 | (7 << 2)), 7);
      expect(decodeRk(0x00000003 | (700 << 2)), 7);
      expect(decodeRk(Rk.double_(3.0)), 3);
      expect(decodeRk(Rk.double_(300.0, div100: true)), 3);
      // An integer with the sign bit set is negative.
      expect(decodeRk(0xFFFFFFFE | 0x2), -1);
    });

    test('MULRK spreads a row of values with their own styles', () {
      final wb = _one([
        Biff.mulRk(2, 1, [
          (1, Rk.integer(10)),
          (1, Rk.integer(20)),
          (1, Rk.integer(5, div100: true)),
        ]),
      ]);
      expect(_cell(wb, 'B3').rawValue, '10');
      expect(_cell(wb, 'C3').rawValue, '20');
      expect(double.parse(_cell(wb, 'D3').rawValue!), 0.05);
      expect(wb.sheets.single.usedRange.maxCol, 3);
    });

    test('BOOLERR: booleans and every error code', () {
      final wb = _one([
        Biff.boolErr(0, 0, 1, 1),
        Biff.boolErr(0, 1, 1, 0),
        Biff.boolErr(0, 2, 1, 0x00, error: true),
        Biff.boolErr(0, 3, 1, 0x07, error: true),
        Biff.boolErr(0, 4, 1, 0x0F, error: true),
        Biff.boolErr(0, 5, 1, 0x17, error: true),
        Biff.boolErr(0, 6, 1, 0x1D, error: true),
        Biff.boolErr(0, 7, 1, 0x24, error: true),
        Biff.boolErr(0, 8, 1, 0x2A, error: true),
        Biff.boolErr(0, 9, 1, 0x55, error: true), // unknown -> #VALUE!
      ]);
      expect(_shown(wb, 'A1'), 'TRUE');
      expect(_shown(wb, 'B1'), 'FALSE');
      expect(
        [
          'C1',
          'D1',
          'E1',
          'F1',
          'G1',
          'H1',
          'I1',
          'J1',
        ].map((a) => _shown(wb, a)),
        [
          '#NULL!',
          '#DIV/0!',
          '#VALUE!',
          '#REF!',
          '#NAME?',
          '#NUM!',
          '#N/A',
          '#VALUE!',
        ],
      );
      expect(_cell(wb, 'A1').type, 'b');
      expect(_cell(wb, 'D1').type, 'e');
    });

    test('BLANK and MULBLANK keep styled empty cells', () {
      final wb = _one([
        Biff.blank(0, 0, 2),
        Biff.mulBlank(1, 1, [2, 1, 2]),
        Biff.number(2, 0, 1, 1),
      ], styles: _styles(xfs: [const XfSpec(fill: 1, fore: 10, back: 65)]));
      final s = wb.sheets.single;
      expect(s.cells.keys, containsAll(['A1', 'B2', 'C2', 'D2', 'A3']));
      expect(_cell(wb, 'A1').styleIndex, 2);
      expect(_cell(wb, 'A1').rawValue, isNull);
      expect(_cell(wb, 'C2').styleIndex, 1);
      expect(_shown(wb, 'B2'), '');
      // The fill of xf 2 is solid red (palette index 10).
      final idx = XlsxSheetIndex.build(s, wb);
      final spec = idx.styles[idx.styleIds[idx.cellAt(0, 0)]];
      expect(spec.fill, const Color(0xFFFF0000));
    });

    test('a later record replaces an earlier one at the same cell', () {
      final wb = _one([Biff.number(0, 0, 1, 1), Biff.number(0, 0, 1, 2)]);
      expect(wb.sheets.single.cells, hasLength(1));
      expect(_cell(wb, 'A1').rawValue, '2');
    });

    test('cells beyond column 255 are ignored', () {
      final wb = _one([
        Biff.number(0, 300, 1, 1),
        Biff.mulRk(0, 254, [
          (1, Rk.integer(1)),
          (1, Rk.integer(2)),
          (1, Rk.integer(3)),
        ]),
      ]);
      expect(wb.sheets.single.cells.keys, containsAll(['IU1', 'IV1']));
      expect(wb.sheets.single.cells, hasLength(2));
    });
  });

  group('FORMULA cached results', () {
    test('number, boolean, error', () {
      final wb = _one([
        Biff.formula(0, 0, 1, 12.5),
        Biff.formula(0, 1, 1, true),
        Biff.formula(0, 2, 1, false),
        Biff.formula(0, 3, 1, FormulaError.div0),
        Biff.formula(0, 4, 1, FormulaError.na),
      ]);
      expect(_shown(wb, 'A1'), '12.5');
      expect(_shown(wb, 'B1'), 'TRUE');
      expect(_shown(wb, 'C1'), 'FALSE');
      expect(_shown(wb, 'D1'), '#DIV/0!');
      expect(_shown(wb, 'E1'), '#N/A');
    });

    test('a string result comes from the following STRING record', () {
      final wb = _one([
        Biff.formula(0, 0, 1, 'x'),
        Biff.stringRecord('computed text'),
        Biff.formula(1, 0, 1, 'x'),
        Biff.stringRecord('中文'),
        Biff.number(2, 0, 1, 5),
      ]);
      expect(_shown(wb, 'A1'), 'computed text');
      expect(_shown(wb, 'A2'), '中文');
      expect(_cell(wb, 'A1').type, 'str');
      expect(_shown(wb, 'A3'), '5');
    });

    test('a STRING after other formula records (array/shared) still binds', () {
      final wb = _one([
        Biff.formula(0, 0, 1, 'x'),
        Biff.record(0x04BC, List.filled(12, 0)), // SHRFMLA
        Biff.stringRecord('after shared'),
      ]);
      expect(_shown(wb, 'A1'), 'after shared');
    });

    test('a stray STRING record is ignored', () {
      final wb = _one([Biff.number(0, 0, 1, 1), Biff.stringRecord('stray')]);
      expect(_shown(wb, 'A1'), '1');
    });

    test('an empty-string result', () {
      final wb = _one([Biff.formula(0, 0, 1, null)]);
      expect(_shown(wb, 'A1'), '');
      expect(_cell(wb, 'A1').type, 'str');
    });

    test('a long string result split over CONTINUE', () {
      final text = 'long ' * 100;
      final record = Biff.stringRecord(text);
      // Split the STRING payload: first 100 bytes, then a CONTINUE with a
      // flags byte and the rest.
      final payload = record.sublist(4);
      final first = payload.sublist(0, 100);
      final rest = [0, ...payload.sublist(100)];
      final wb = _one([
        Biff.formula(0, 0, 1, 'x'),
        Biff.record(0x0207, first),
        Biff.record(0x003C, rest),
      ]);
      expect(_shown(wb, 'A1'), text);
    });
  });

  group('styles and number formats', () {
    test('built-in and custom number formats', () {
      final wb = _one(
        [
          Biff.number(0, 0, 2, 3.14159),
          Biff.number(0, 1, 3, 0.256),
          Biff.number(0, 2, 4, 1234.5),
          Biff.number(0, 3, 5, 5),
        ],
        styles: _styles(
          formats: [
            Biff.format(164, '0.0000'),
            Biff.format(165, r'"$"#,##0.00'),
          ],
          xfs: [
            const XfSpec(format: 2), // 0.00
            const XfSpec(format: 9), // 0%
            const XfSpec(format: 165),
            const XfSpec(format: 164),
          ],
        ),
      );
      expect(_shown(wb, 'A1'), '3.14');
      expect(_shown(wb, 'B1'), '26%');
      // The codes resolve through the shared number_format.dart tables
      // (built-in ids) and the FORMAT records (custom ids).
      String code(int xf) => wb.styles.xf(xf).numFmtCode(wb.styles);
      expect(code(2), '0.00');
      expect(code(3), '0%');
      expect(code(4), r'"$"#,##0.00');
      expect(code(5), '0.0000');
      expect(wb.styles.numFmts[164], '0.0000');
      expect(wb.styles.numFmts[165], r'"$"#,##0.00');
    });

    test('DATEMODE reaches the date formatter', () {
      final styles = _styles(xfs: [const XfSpec(format: 14)]);
      final d1900 = _one([Biff.number(0, 0, 2, 41640)], styles: styles);
      final d1904 = _one(
        [Biff.number(0, 0, 2, 41640)],
        styles: styles,
        date1904: true,
      );
      String direct(bool is1904) => NumberFormat.format(
        value: 41640.0,
        formatCode: 'm/d/yy',
        date1904: is1904,
      ).text;
      expect(_shown(d1900, 'A1'), direct(false));
      expect(_shown(d1904, 'A1'), direct(true));
      expect(_shown(d1900, 'A1'), isNot(_shown(d1904, 'A1')));
      expect(d1904.date1904, isTrue);
      // The built-in date format 14 resolves without a FORMAT record.
      expect(d1900.styles.xf(2).numFmtId, 14);
    });

    test('fonts: size, weight, style, colour; index 4 is skipped', () {
      final fonts = [
        Biff.font('Arial', size: 10),
        Biff.font('Times New Roman', size: 12, bold: true),
        Biff.font('Courier New', size: 9, italic: true),
        Biff.font('Verdana', size: 14, underline: 1, color: 10),
        Biff.font('Fifth', size: 99), // file order 4 is font id 5
        Biff.font('Tahoma', size: 16, strike: true, color: 12),
      ];
      final wb = _one(
        [
          Biff.number(0, 0, 2, 1),
          Biff.number(0, 1, 3, 1),
          Biff.number(0, 2, 4, 1),
          Biff.number(0, 3, 5, 1),
        ],
        styles: _styles(
          fonts: fonts,
          xfs: [
            const XfSpec(font: 1),
            const XfSpec(font: 3),
            const XfSpec(font: 6), // id 4 is skipped by the format
            const XfSpec(font: 2),
          ],
        ),
      );
      final f = wb.styles.fonts;
      expect(f.length, 7); // 6 records plus the placeholder for index 4
      expect(wb.styles.xf(2).font(wb.styles).name, 'Times New Roman');
      expect(wb.styles.xf(2).font(wb.styles).bold, isTrue);
      expect(wb.styles.xf(2).font(wb.styles).sizePt, 12);
      final verdana = wb.styles.xf(3).font(wb.styles);
      expect(verdana.name, 'Verdana');
      expect(verdana.underline, isTrue);
      expect(verdana.color, const Color(0xFFFF0000)); // palette 10
      final tahoma = wb.styles.xf(4).font(wb.styles);
      expect(tahoma.name, 'Tahoma');
      expect(tahoma.strike, isTrue);
      expect(tahoma.sizePt, 16);
      expect(tahoma.color, const Color(0xFF0000FF)); // palette 12
      expect(wb.styles.xf(5).font(wb.styles).italic, isTrue);
      // Font id 5 is the fifth record, id 4 the placeholder.
      expect(f[5].name, 'Fifth');
      expect(f[4].name, 'Arial');
    });

    test('a custom PALETTE overrides the default colours', () {
      final wb = _one(
        [Biff.number(0, 0, 2, 1)],
        styles: _styles(
          extra: [
            Biff.palette([0x112233, 0xFFFFFF, 0x445566]),
          ],
          fonts: [
            Biff.font('Arial', color: 8),
            ...[for (var i = 0; i < 4; i++) Biff.font('Arial', color: 10)],
          ],
          xfs: [const XfSpec(font: 0, fill: 1, fore: 10, back: 9)],
        ),
      );
      expect(wb.styles.fonts[0].color, const Color(0xFF112233));
      expect(wb.styles.fonts[1].color, const Color(0xFF445566));
      final fill = wb.styles.xf(2).fill(wb.styles);
      expect(fill.pattern, 'solid');
      expect(fill.fgColor, const Color(0xFF445566));
      expect(fill.bgColor, const Color(0xFFFFFFFF));
    });

    test('alignment, wrap and borders', () {
      final wb = _one(
        [Biff.number(0, 0, 2, 1), Biff.number(0, 1, 3, 1)],
        styles: _styles(
          xfs: [
            const XfSpec(hAlign: 2, vAlign: 1, wrap: true),
            const XfSpec(
              hAlign: 3,
              vAlign: 0,
              borderLeft: 1,
              borderRight: 2,
              borderTop: 5,
              borderBottom: 7,
              borderColor: 10,
            ),
          ],
        ),
      );
      final a = wb.styles.xf(2);
      expect(a.hAlign, XlsxHorizontalAlign.center);
      expect(a.vAlign, XlsxVerticalAlign.center);
      expect(a.wrapText, isTrue);
      final b = wb.styles.xf(3);
      expect(b.hAlign, XlsxHorizontalAlign.right);
      expect(b.vAlign, XlsxVerticalAlign.top);
      final border = b.border(wb.styles);
      expect(border.left.style, XlsxBorderStyle.thin);
      expect(border.right.style, XlsxBorderStyle.medium);
      expect(border.top.style, XlsxBorderStyle.thick);
      expect(border.bottom.style, XlsxBorderStyle.hair);
      expect(border.left.color, const Color(0xFFFF0000));
    });

    test('a pattern fill other than solid is recorded but not solid', () {
      final wb = _one([
        Biff.number(0, 0, 2, 1),
      ], styles: _styles(xfs: [const XfSpec(fill: 5, fore: 10, back: 9)]));
      final fill = wb.styles.xf(2).fill(wb.styles);
      expect(fill.pattern, 'darkHorizontal');
      expect(fill.isSolid, isFalse);
    });

    test('a workbook without styles still reads', () {
      final wb = _one([Biff.number(0, 0, 0, 7)], styles: const []);
      expect(_shown(wb, 'A1'), '7');
    });
  });

  group('rows and columns', () {
    test('COLINFO widths and hidden columns', () {
      final wb = _one([
        Biff.colInfo(1, 2, 20.5),
        Biff.colInfo(4, 4, 8.43, hidden: true),
        Biff.number(0, 0, 1, 1),
      ]);
      final cw = wb.sheets.single.columnWidths;
      expect(cw[0].minCol, 1);
      expect(cw[0].maxCol, 2);
      expect(cw[0].width, closeTo(20.5, 0.01));
      expect(cw[0].customWidth, isTrue);
      expect(cw[1].hidden, isTrue);
      final idx = XlsxSheetIndex.build(wb.sheets.single, wb);
      expect(idx.colWidth(4), 0);
      expect(idx.colWidth(1), greaterThan(idx.colWidth(0)));
    });

    test('ROW heights and hidden rows', () {
      final wb = _one([
        Biff.row(0, heightPt: 30, custom: true),
        Biff.row(1, heightPt: 15),
        Biff.row(2, hidden: true),
        Biff.number(0, 0, 1, 1),
        Biff.number(2, 0, 1, 1),
      ]);
      final rh = wb.sheets.single.rowHeights;
      // Rows 0 and 2 are unusual; row 1 has a ROW record at the default
      // height, kept so the viewer does not autofit it to wrapped text.
      expect(rh.map((r) => r.row), [0, 2, 1]);
      expect(rh[0].heightPt, 30);
      expect(rh[0].customHeight, isTrue);
      expect(rh[1].hidden, isTrue);
      expect(rh[2].heightPt, 15);
      final idx = XlsxSheetIndex.build(wb.sheets.single, wb);
      expect(idx.rowHeight(0), 30);
      expect(idx.rowHeight(2), 0);
    });

    test('DEFCOLWIDTH applies to columns COLINFO does not cover', () {
      final wb = _one([
        Biff.defColWidth(12),
        Biff.colInfo(2, 3, 30),
        Biff.number(0, 0, 1, 1),
      ]);
      final idx = XlsxSheetIndex.build(wb.sheets.single, wb);
      final w12 = idx.colWidth(0);
      expect(w12, greaterThan(XlsxLayout.defaultColPt));
      expect(idx.colWidth(1), w12);
      expect(idx.colWidth(4), w12);
      expect(idx.colWidth(2), greaterThan(w12));
      // The default of 8 changes nothing.
      final plain = _one([Biff.defColWidth(8), Biff.number(0, 0, 1, 1)]);
      expect(plain.sheets.single.columnWidths, isEmpty);
    });

    test('DEFAULTROWHEIGHT applies to rows with cells but no ROW record', () {
      final wb = _one([
        Biff.defaultRowHeight(12.75),
        Biff.row(1, heightPt: 20, custom: true),
        Biff.number(0, 0, 1, 1),
        Biff.number(1, 0, 1, 1),
      ]);
      final idx = XlsxSheetIndex.build(wb.sheets.single, wb);
      expect(idx.rowHeight(0), 12.75);
      expect(idx.rowHeight(1), 20);
    });
  });

  group('merges and hyperlinks', () {
    test('MERGECELLS', () {
      final wb = _one([
        Biff.number(0, 0, 1, 1),
        Biff.mergeCells([(0, 1, 0, 2), (4, 4, 1, 3), (9, 9, 9, 9)]),
      ]);
      final m = wb.sheets.single.merges;
      expect(m, hasLength(2)); // the single-cell "merge" is dropped
      expect(
        (m[0].minRow, m[0].maxRow, m[0].minCol, m[0].maxCol),
        (0, 1, 0, 2),
      );
      expect(
        (m[1].minRow, m[1].maxRow, m[1].minCol, m[1].maxCol),
        (4, 4, 1, 3),
      );
      final idx = XlsxSheetIndex.build(wb.sheets.single, wb);
      expect(idx.mergeCount, 2);
    });

    test('MERGECELLS split over a CONTINUE record', () {
      final all = Biff.mergeCells([
        for (var i = 0; i < 6; i++) (i * 2, i * 2 + 1, 0, 1),
      ]);
      final payload = all.sublist(4);
      // 2-byte count + 3 whole entries in the first record.
      final first = payload.sublist(0, 2 + 3 * 8);
      final rest = payload.sublist(2 + 3 * 8);
      final wb = _one([Biff.record(0x00E5, first), Biff.record(0x003C, rest)]);
      expect(wb.sheets.single.merges, hasLength(6));
    });

    test('HLINK: URL with display text and anchor', () {
      final wb = _one([
        Biff.number(0, 0, 1, 1),
        Biff.hlinkUrl(
          0,
          0,
          0,
          0,
          'https://example.com/a?b=1',
          display: 'Example',
          location: 'frag',
        ),
        Biff.hlinkUrl(1, 3, 1, 2, 'mailto:a@b.c', savedAsString: true),
      ]);
      final links = wb.sheets.single.hyperlinks;
      expect(links, hasLength(2));
      expect(links[0].target, 'https://example.com/a?b=1');
      expect(links[0].display, 'Example');
      expect(links[0].location, 'frag');
      expect((links[0].minRow, links[0].minCol), (0, 0));
      expect(links[1].target, 'mailto:a@b.c');
      expect((links[1].minRow, links[1].maxRow), (1, 3));
      expect((links[1].minCol, links[1].maxCol), (1, 2));
    });

    test('HLINK: in-workbook location and file moniker', () {
      final wb = _one([
        Biff.hlinkLocation(0, 0, 0, 0, "'Sheet 2'!A1", display: 'go'),
        Biff.hlinkFile(1, 1, 0, 0, r'docs\readme.txt', up: 2),
      ]);
      final links = wb.sheets.single.hyperlinks;
      expect(links[0].target, isNull);
      expect(links[0].location, "'Sheet 2'!A1");
      expect(links[0].display, 'go');
      expect(links[1].target, r'..\..\docs\readme.txt');
    });

    test('a damaged HLINK is dropped without failing the sheet', () {
      final wb = _one([
        Biff.number(0, 0, 1, 1),
        Biff.record(0x01B8, List.filled(40, 0xFF)),
        Biff.record(0x01B8, [1, 2, 3]),
      ]);
      expect(wb.sheets.single.cells, hasLength(1));
      expect(wb.sheets.single.hyperlinks, isEmpty);
    });
  });

  group('window, panes, charts and pictures', () {
    test('WINDOW2 gridlines flag and a frozen PANE', () {
      final plain = _one([Biff.window2()]);
      expect(plain.sheets.single.showGridLines, isTrue);
      expect(plain.sheets.single.frozenRows, 0);

      final frozen = _one([Biff.window2(frozen: true), Biff.pane(2, 3)]);
      expect(frozen.sheets.single.frozenCols, 2);
      expect(frozen.sheets.single.frozenRows, 3);

      // Split (not frozen) panes store twips, not a count of rows/columns.
      final split = _one([Biff.window2(), Biff.pane(2400, 1800)]);
      expect(split.sheets.single.frozenCols, 0);
      expect(split.sheets.single.frozenRows, 0);

      final noGrid = _one([Biff.window2(grid: false)]);
      expect(noGrid.sheets.single.showGridLines, isFalse);
      final idx = XlsxSheetIndex.build(noGrid.sheets.single, noGrid);
      expect(idx.showGridLines, isFalse);
    });

    test('rows only frozen, columns only frozen', () {
      expect(
        _one([Biff.window2(frozen: true), Biff.pane(0, 1)])
            .sheets
            .single
            .frozenRows,
        1,
      );
      expect(
        _one([Biff.window2(frozen: true), Biff.pane(1, 0)])
            .sheets
            .single
            .frozenCols,
        1,
      );
    });

    test(
      'nested chart substreams are skipped; an empty drawing is no picture',
      () {
        final wb = _one([
          Biff.number(0, 0, 1, 1),
          Biff.msoDrawing(),
          ...Biff.chartSubstream(),
          // A cell-looking record inside a chart must not become a cell.
          Biff.number(5, 5, 1, 99),
        ]);
        expect(wb.sheets.single.cells.keys, ['A1', 'F6']);
        expect(wb.warnings, contains('Charts are not rendered.'));
        expect(wb.sheets.single.pictures, isEmpty);
        // Chart content nested inside the substream is not parsed.
        final nested = _one([
          Biff.bof(0x0020),
          Biff.number(7, 7, 1, 1),
          Biff.eof(),
        ]);
        expect(nested.sheets.single.cells, isEmpty);
      },
    );
  });

  group('errors', () {
    Uint8List stream({
      int version = 0x0600,
      List<Uint8List> globals = const [],
    }) => buildWorkbookStream(
      sheets: [
        SheetSpec('S', [Biff.number(0, 0, 1, 1)]),
      ],
      version: version,
      extraGlobals: globals,
    );

    test('BIFF5/7 is unsupported', () {
      expect(
        () => XlsReader().readStream(stream(version: 0x0500)),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'message',
            contains('Excel 95 (BIFF5/7) is not supported'),
          ),
        ),
      );
    });

    test('BIFF2-4 BOF records are unsupported', () {
      for (final id in [0x0009, 0x0209, 0x0409]) {
        expect(
          () => XlsReader().readStream(Biff.record(id, List.filled(8, 0))),
          throwsA(isA<UnsupportedFormatError>()),
        );
      }
    });

    test('an unknown BIFF version is unsupported', () {
      expect(
        () => XlsReader().readStream(stream(version: 0x0700)),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('FILEPASS: RC4 asks for a password, XOR is unsupported', () {
      expect(
        () => XlsReader().readStream(stream(globals: [Biff.filePass()])),
        throwsA(isA<PasswordRequiredError>()),
      );
      expect(
        () => XlsReader().readStream(stream(globals: [Biff.filePass(type: 0)])),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('empty, non-BOF and globals-less streams are corrupt', () {
      Matcher corrupt = throwsA(isA<CorruptDocumentError>());
      expect(() => XlsReader().readStream(Uint8List(0)), corrupt);
      expect(() => XlsReader().readStream(Uint8List(3)), corrupt);
      expect(
        () => XlsReader().readStream(Biff.record(0x0042, [0xE4, 0x04])),
        corrupt,
      );
      expect(
        () => XlsReader().readStream(Biff.bof(0x0010)),
        corrupt,
        reason: 'a worksheet BOF is not a globals stream',
      );
    });

    test('a file without a Workbook stream is corrupt', () {
      final file = buildCfbFile({'Other': Uint8List(10)});
      expect(
        () => XlsReader().readFile(file),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('the "Book" stream name works for BIFF8', () {
      final file = buildXls(
        sheets: [
          SheetSpec('S', [Biff.number(0, 0, 1, 5)]),
        ],
        streamName: 'Book',
      );
      expect(_cell(XlsReader().readFile(file), 'A1').rawValue, '5');
    });

    test('BIFF5 in a "Book" stream is unsupported via readFile', () {
      final file = buildXls(
        sheets: [SheetSpec('S', const [])],
        streamName: 'Book',
        version: 0x0500,
      );
      expect(
        () => XlsReader().readFile(file),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('a truncated stream keeps what was read and warns', () {
      final full = buildWorkbookStream(
        sheets: [
          SheetSpec('S', [
            for (var i = 0; i < 50; i++) Biff.number(i, 0, 1, i.toDouble()),
          ]),
        ],
      );
      final wb = XlsReader().readStream(
        Uint8List.sublistView(full, 0, full.length - 200),
      );
      expect(wb.sheets.single.cells.length, lessThan(50));
      expect(wb.sheets.single.cells.length, greaterThan(20));
      expect(wb.warnings, contains(contains('damaged or truncated')));
    });

    test('a sheet offset outside the stream is skipped with a warning', () {
      final good = buildWorkbookStream(
        sheets: [
          SheetSpec('S', [Biff.number(0, 0, 1, 1)]),
        ],
      );
      // Cut the sheet substream off completely: the BOUNDSHEET offset now
      // points past the end.
      final globalsOnly = Uint8List.sublistView(good, 0, good.length - 60);
      final wb = XlsReader().readStream(globalsOnly);
      expect(wb.sheets, isEmpty);
      expect(wb.warnings, isNotEmpty);
    });
  });

  group('limits', () {
    test('maxTableCells per sheet', () {
      final body = [for (var i = 0; i < 30; i++) Biff.number(i, 0, 1, 1)];
      expect(
        () => _read([
          SheetSpec('S', body),
        ], limits: const ResourceLimits(maxTableCells: 10)),
        throwsA(
          isA<ResourceLimitError>()
              .having((e) => e.limit, 'limit', 'maxTableCells')
              .having((e) => e.max, 'max', 10),
        ),
      );
      expect(_read([SheetSpec('S', body)]).sheets.single.cells, hasLength(30));
    });

    test('maxSheetCells across the workbook', () {
      final body = [for (var i = 0; i < 8; i++) Biff.number(i, 0, 1, 1)];
      expect(
        () => _read([
          SheetSpec('A', body),
          SheetSpec('B', body),
          SheetSpec('C', body),
        ], limits: const ResourceLimits(maxSheetCells: 20)),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxSheetCells',
          ),
        ),
      );
    });

    test('maxMergedRanges', () {
      final merges = [for (var i = 0; i < 20; i++) (i, i, 0, 1)];
      expect(
        () => _one([Biff.mergeCells(merges)]) /* default is large */,
        returnsNormally,
      );
      expect(
        () => _read([
          SheetSpec('S', [Biff.mergeCells(merges)]),
        ], limits: const ResourceLimits(maxMergedRanges: 5)),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxMergedRanges',
          ),
        ),
      );
    });

    test('a huge stream is limited by maxUncompressedBytes at readFile', () {
      final file = buildXls(
        sheets: [
          SheetSpec('S', [Biff.number(0, 0, 1, 1)]),
        ],
      );
      expect(
        () =>
            XlsReader(limits: const ResourceLimits(maxUncompressedBytes: 100))
                .readFile(file),
        throwsA(isA<ResourceLimitError>()),
      );
    });
  });

  group('the sample.xls fixture', () {
    final bytes = File('test/fixtures/legacy/sample.xls').readAsBytesSync();

    test('reads every sheet, string and number', () {
      final wb = XlsReader().readFile(bytes);
      expect(wb.sheets.map((s) => s.name), [
        'First Sheet',
        'Sheet Number 2',
        'Sheet3',
      ]);
      expect(_shown(wb, 'A1'), 'Test spreadsheet');
      expect(_shown(wb, 'A2'), '2nd row');
      expect(_shown(wb, 'B2'), '2nd row 2nd column');
      expect(_shown(wb, 'A4'), 'This one is red');
      expect(_shown(wb, 'A1', sheet: 1), 'Start of 2nd sheet');
      expect(_shown(wb, 'A6', sheet: 1), 'cb=1');
      expect(_shown(wb, 'D6', sheet: 1), 'cb=sum');
      // MULRK numbers 1, 10, 2 and a SUM formula result of 13.
      expect(_shown(wb, 'A7', sheet: 1), '1');
      expect(_shown(wb, 'B7', sheet: 1), '10');
      expect(_shown(wb, 'C7', sheet: 1), '2');
      expect(_shown(wb, 'D7', sheet: 1), '13');
    });

    test('through the engine: parts, format and a tile', () async {
      final engine = OfficeSuiteEngine();
      final handle = await engine.open(
        DocumentSource.bytes(bytes, fileName: 'sample.xls'),
      );
      addTearDown(handle.close);
      expect(handle.format, OfficeFormat.xls);
      expect(handle.parts.map((p) => p.name), [
        'First Sheet',
        'Sheet Number 2',
        'Sheet3',
      ]);
      expect(handle.parts.first.kind, PartKind.sheet);
      expect(handle.parts.first.size.width, greaterThan(0));
    });
  });

  group('fuzz (deterministic seeds)', () {
    // Any damage to a workbook may only produce typed errors (or a workbook).
    test('mutated synthetic workbook streams', () {
      final strings = [for (var i = 0; i < 40; i++) 'fuzz string $i é'];
      final base = buildWorkbookStream(
        sheets: [
          SheetSpec('A', [
            Biff.colInfo(0, 3, 12),
            Biff.row(0, heightPt: 22, custom: true),
            for (var i = 0; i < 40; i++) Biff.labelSst(i, 0, 1, i),
            Biff.number(0, 1, 1, 2.5),
            Biff.rk(1, 1, 1, Rk.integer(9)),
            Biff.mulRk(2, 1, [(1, Rk.integer(1)), (1, Rk.integer(2))]),
            Biff.formula(3, 1, 1, 'x'),
            Biff.stringRecord('f'),
            Biff.mergeCells([(0, 1, 2, 3)]),
            Biff.hlinkUrl(5, 5, 0, 0, 'https://example.com'),
            Biff.window2(frozen: true),
            Biff.pane(1, 1),
          ]),
          SheetSpec('B', [
            Biff.blank(0, 0, 1),
            Biff.boolErr(0, 1, 1, 1),
          ], state: 1),
        ],
        sst: strings,
        sstMaxPayload: 120,
        styles: _styles(
          formats: [Biff.format(170, '0.0')],
          xfs: [const XfSpec(format: 170, fill: 1, fore: 10)],
        ),
      );
      var ok = 0, typed = 0;
      for (var seed = 0; seed < 600; seed++) {
        final rng = Random(seed);
        final bytes = Uint8List.fromList(base);
        final n = 1 + rng.nextInt(6);
        for (var k = 0; k < n; k++) {
          bytes[rng.nextInt(bytes.length)] = rng.nextInt(256);
        }
        final cut = rng.nextInt(8) == 0
            ? Uint8List.sublistView(bytes, 0, rng.nextInt(bytes.length))
            : bytes;
        try {
          final wb = XlsReader(includeHidden: true).readStream(cut);
          for (final s in wb.sheets) {
            XlsxSheetIndex.build(s, wb);
          }
          ok++;
        } on OfficeError {
          typed++;
        }
      }
      expect(ok + typed, 600);
      expect(ok, greaterThan(100));
    });

    test('mutated sample.xls files', () {
      final base = File('test/fixtures/legacy/sample.xls').readAsBytesSync();
      var ok = 0, typed = 0;
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(9000 + seed);
        final bytes = Uint8List.fromList(base);
        final n = 1 + rng.nextInt(10);
        for (var k = 0; k < n; k++) {
          // Half the damage lands in the workbook stream's start (globals).
          final pos = rng.nextBool()
              ? rng.nextInt(min(bytes.length, 4096))
              : rng.nextInt(bytes.length);
          bytes[pos] = rng.nextInt(256);
        }
        final cut = rng.nextInt(10) == 0
            ? Uint8List.sublistView(bytes, 0, rng.nextInt(bytes.length))
            : bytes;
        try {
          final wb = XlsReader().readFile(cut);
          for (final s in wb.sheets) {
            XlsxSheetIndex.build(s, wb);
          }
          ok++;
        } on OfficeError {
          typed++;
        }
      }
      expect(ok + typed, 300);
      expect(ok, greaterThan(30));
    });
  });
}
