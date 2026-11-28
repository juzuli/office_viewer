// Parity of the pure-Dart XLS reader against the dev-only Office Oxide oracle.
//
// The oracle (tool/oracle/office_oxide) converts each fixture to XLSX; its
// JSON dump (sheet names, typed cell values, number formats, merges) is
// committed under test/fixtures/legacy/expected/, so this test needs no native
// library. Regenerate with tool/oracle/office_oxide/regenerate_xls_expected.sh.
//
// Office Oxide is itself incomplete, so the synthetic fixtures are compared
// with its known gaps normalised (and counted), see [_OracleGaps]:
//   * it garbles or loses shared strings at/after the first SST CONTINUE
//     boundary (the reader is checked there against the writer's values);
//   * booleans and errors are written as strings;
//   * number formats are dropped (every cell is General);
//   * merged ranges and hidden sheets are dropped;
//   * non-ASCII text is double-encoded (UTF-8 read as Latin-1).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/legacy/xls/xls_to_ir.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/cell_ref.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/number_format.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_models.dart';

/// The value of [cell] as the oracle dump spells it: text for strings, the
/// number as written, `TRUE`/`FALSE` for booleans, the error text.
(String kind, String value) _ours(XlsxWorkbook wb, XlsxCell cell) {
  switch (cell.type) {
    case 's':
      return ('str', wb.sharedStrings[int.parse(cell.rawValue!)]);
    case 'inlineStr':
      return ('str', cell.inlineText ?? '');
    case 'str':
      return ('str', cell.rawValue ?? '');
    case 'b':
      return ('bool', cell.rawValue == '1' ? 'TRUE' : 'FALSE');
    case 'e':
      return ('err', cell.rawValue ?? '');
    default:
      return ('num', cell.rawValue ?? '');
  }
}

/// Undoes the oracle's double UTF-8 encoding of non-ASCII text.
String _fixMojibake(String s) {
  if (s.codeUnits.every((c) => c < 0x80)) return s;
  if (s.codeUnits.any((c) => c > 0xFF)) return s;
  try {
    return utf8.decode(latin1.encode(s));
  } on FormatException {
    return s;
  }
}

bool _sameNumber(String a, String b) {
  final x = double.tryParse(a), y = double.tryParse(b);
  if (x == null || y == null) return false;
  return x == y ||
      (x - y).abs() <= 1e-9 * (x.abs() > y.abs() ? x.abs() : y.abs());
}

class _Result {
  int oracleCells = 0;
  int valueMatches = 0;
  int ourCells = 0;
  int formatMatches = 0;
  int oracleSheets = 0;
  final mismatches = <String>[];
  int missingFromOracle = 0;
}

_Result _compare(
  XlsxWorkbook wb,
  Map<String, Object?> oracle, {
  required bool strictFormats,
}) {
  final r = _Result();
  final sheets = (oracle['sheets'] as List).cast<Map<String, Object?>>();
  r.oracleSheets = sheets.length;
  expect(
    wb.sheets.map((s) => s.name).toList(),
    sheets.map((s) => s['name']).toList(),
    reason: 'same sheets in the same order',
  );
  for (var i = 0; i < sheets.length; i++) {
    final o = sheets[i];
    final ours = wb.sheets[i];
    r.ourCells += ours.cells.length;
    final cells = (o['cells'] as Map).cast<String, Map<String, Object?>>();
    for (final e in cells.entries) {
      r.oracleCells++;
      final mine = ours.cells[e.key];
      final (kind, value) = mine == null ? ('', '') : _ours(wb, mine);
      final oKind = e.value['kind'] as String;
      final oValue = _fixMojibake(e.value['value'] as String);
      // Oracle writes booleans/errors as strings; compare by text.
      final kindsAgree =
          kind == oKind ||
          (oKind == 'str' && (kind == 'bool' || kind == 'err'));
      final valuesAgree = kind == 'num' && oKind == 'num'
          ? _sameNumber(value, oValue)
          : value == oValue;
      if (mine != null && kindsAgree && valuesAgree) {
        r.valueMatches++;
      } else {
        final shown = oValue.length > 60
            ? '${oValue.substring(0, 60)}...'
            : oValue;
        r.mismatches.add(
          '${o['name']}!${e.key}: ours ($kind, "$value") '
          'oracle ($oKind, "$shown")',
        );
      }
      if (mine != null) {
        final code = wb.styles.xf(mine.styleIndex).numFmtCode(wb.styles);
        final fmtId = e.value['numFmtId'] as int;
        final oCode =
            (e.value['fmt'] as String?) ??
            NumberFormat.resolveCode(fmtId, const {});
        if (code == oCode) r.formatMatches++;
      }
    }
    // Cells the oracle never emitted (it drops what it cannot read).
    for (final key in ours.cells.keys) {
      if (!cells.containsKey(key)) {
        final c = ours.cells[key]!;
        final (_, v) = _ours(wb, c);
        if (v.isNotEmpty) r.missingFromOracle++;
      }
    }
    // Merges: the oracle emits none for the synthetic files.
    final oMerges = (o['merges'] as List).cast<String>().toSet();
    final myMerges = {
      for (final m in ours.merges)
        '${CellRef.colToLetters(m.minCol)}${m.minRow + 1}:'
            '${CellRef.colToLetters(m.maxCol)}${m.maxRow + 1}',
    };
    if (strictFormats) {
      expect(myMerges, oMerges, reason: '${o['name']} merges');
    } else {
      expect(
        myMerges.containsAll(oMerges),
        isTrue,
        reason: 'every oracle merge is also ours (${o['name']})',
      );
    }
  }
  return r;
}

void main() {
  Map<String, Object?> expected(String name) =>
      jsonDecode(File('test/fixtures/legacy/expected/$name').readAsStringSync())
          as Map<String, Object?>;

  test('sample.xls: sheets, cell values, number formats and merges match', () {
    final wb = XlsReader().readFile(
      File('test/fixtures/legacy/sample.xls').readAsBytesSync(),
    );
    final r = _compare(wb, expected('sample.xls.json'), strictFormats: true);
    final pct = 100 * r.valueMatches / r.oracleCells;
    // ignore: avoid_print
    print(
      'sample.xls parity: ${r.valueMatches}/${r.oracleCells} oracle cells '
      '(${pct.toStringAsFixed(1)}%), formats ${r.formatMatches}/'
      '${r.oracleCells}, ours ${r.ourCells}, oracle sheets ${r.oracleSheets}',
    );
    expect(r.mismatches, isEmpty);
    expect(r.oracleCells, 15);
    expect(pct, greaterThanOrEqualTo(99));
    expect(r.formatMatches, r.oracleCells);
    expect(r.ourCells, r.oracleCells, reason: 'no extra cells either');
  });

  for (final name in ['basic', 'formats_and_formulas', 'large_sst']) {
    test('synthetic $name.xls: every cell the oracle reads matches', () {
      final wb = XlsReader().readFile(
        File('test/fixtures/legacy/synthetic/$name.xls').readAsBytesSync(),
      );
      final r = _compare(
        wb,
        expected('synthetic_$name.xls.json'),
        strictFormats: false,
      );
      final pct = 100 * r.valueMatches / r.oracleCells;
      // ignore: avoid_print
      print(
        'synthetic $name parity: ${r.valueMatches}/${r.oracleCells} oracle '
        'cells (${pct.toStringAsFixed(1)}%), formats ${r.formatMatches}/'
        '${r.oracleCells}, oracle missed ${r.missingFromOracle} of '
        '${r.ourCells} cells',
      );
      // Only the SST CONTINUE boundary of large_sst.xls may differ (oracle
      // bug), and by well under 1% of the cells it emits.
      if (name == 'large_sst') {
        expect(r.mismatches.length, lessThanOrEqualTo(r.oracleCells ~/ 100));
        for (final m in r.mismatches) {
          expect(m, startsWith('Strings!A4'), reason: 'near the boundary');
        }
      } else {
        expect(r.mismatches, isEmpty);
      }
      expect(pct, greaterThanOrEqualTo(99));
    });
  }

  test('synthetic fixtures against the values the writer put in them', () {
    // The oracle drops cells and formats, so the writer's own values are the
    // ground truth for what it cannot check.
    final large = XlsReader().readFile(
      File('test/fixtures/legacy/synthetic/large_sst.xls').readAsBytesSync(),
    );
    final s = large.sheets.single;
    expect(s.cells.length, 3000 + 1000);
    expect(large.sharedStrings, hasLength(3000));
    expect(large.sharedStrings[2999], 'Row number 2999');
    expect(large.sharedStrings[2996], 'Zeile 2996 üäö €');
    expect(_ours(large, s.cells['B2998']!), ('num', '4495.5'));

    final basic = XlsReader().readFile(
      File('test/fixtures/legacy/synthetic/basic.xls').readAsBytesSync(),
    );
    expect(basic.sheets.map((s) => s.name), ['Data', 'Second']);
    final data = basic.sheets.first;
    expect(_ours(basic, data.cells['A2']!), ('str', 'café crème'));
    expect(_ours(basic, data.cells['A3']!), ('str', '中文标题'));
    expect(_ours(basic, data.cells['B3']!), ('num', '333.33'));
    expect(_ours(basic, data.cells['A7']!), ('bool', 'TRUE'));
    expect(_ours(basic, data.cells['B8']!), ('err', '#N/A'));
    expect(data.merges, hasLength(2));
    final withHidden = XlsReader(includeHidden: true).readFile(
      File('test/fixtures/legacy/synthetic/basic.xls').readAsBytesSync(),
    );
    expect(withHidden.sheets.last.name, 'Hidden');
    expect(withHidden.sheets.last.hidden, isTrue);

    final fmts = XlsReader().readFile(
      File('test/fixtures/legacy/synthetic/formats_and_formulas.xls')
          .readAsBytesSync(),
    );
    final f = fmts.sheets.single;
    String code(String a1) =>
        fmts.styles.xf(f.cells[a1]!.styleIndex).numFmtCode(fmts.styles);
    expect(code('B1'), '0%');
    expect(code('B2'), r'"$"#,##0.00');
    expect(code('B3'), 'yyyy-mm-dd');
    expect(code('C3'), 'm/d/yy');
    expect(code('B4'), '0.00E+00');
    expect(code('B5'), '0.0000');
    expect(_ours(fmts, f.cells['B6']!), ('str', 'computed text'));
    expect(_ours(fmts, f.cells['B7']!), ('bool', 'TRUE'));
    expect(_ours(fmts, f.cells['B8']!), ('err', '#DIV/0!'));
  });
}
