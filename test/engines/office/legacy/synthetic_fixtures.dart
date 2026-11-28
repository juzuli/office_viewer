import 'dart:typed_data';

import '../helpers/biff_writer.dart';

/// The synthetic BIFF8 workbooks committed under
/// `test/fixtures/legacy/synthetic/` (see its PROVENANCE.md). They are built
/// by the test BIFF writer, so they cover record kinds the single real
/// fixture (Apache POI `SampleSS.xls`) does not: number formats, RK
/// encodings, booleans/errors, formula string results, merges, hidden sheets,
/// UTF-16 strings and a multi-`CONTINUE` shared string table.
///
/// Regenerate the files with:
///
///   GENERATE_XLS_FIXTURES=1 flutter test \
///     test/engines/office/legacy/generate_fixtures_test.dart
Map<String, Uint8List> syntheticXlsFixtures() => {
  'basic.xls': _basic(),
  'formats_and_formulas.xls': _formats(),
  'large_sst.xls': _largeSst(),
};

List<Uint8List> _styles(List<Uint8List> formats, List<XfSpec> xfs) => [
  for (var i = 0; i < 5; i++) Biff.font('Arial'),
  Biff.font('Arial', bold: true, size: 12),
  ...formats,
  Biff.xf(const XfSpec(style: true)),
  Biff.xf(const XfSpec()),
  for (final x in xfs) Biff.xf(x),
];

Uint8List _basic() => buildXls(
  sst: [
    'Name',
    'Value',
    'café crème',
    '中文标题',
    'A longer shared string that is here to be a little more realistic.',
    'Total',
    'Hidden sheet text',
  ],
  styles: _styles([], [
    const XfSpec(font: 5), // 2: bold
  ]),
  sheets: [
    SheetSpec('Data', [
      Biff.colInfo(0, 0, 22),
      Biff.labelSst(0, 0, 2, 0),
      Biff.labelSst(0, 1, 2, 1),
      Biff.labelSst(1, 0, 1, 2),
      Biff.rk(1, 1, 1, Rk.integer(120)),
      Biff.labelSst(2, 0, 1, 3),
      Biff.rk(2, 1, 1, Rk.integer(33333, div100: true)),
      Biff.labelSst(3, 0, 1, 4),
      Biff.number(3, 1, 1, 1234.5678),
      Biff.label(4, 0, 1, 'inline label'),
      Biff.number(4, 1, 1, -0.5),
      Biff.labelSst(5, 0, 2, 5),
      Biff.formula(5, 1, 1, 1234.5678 + 120 + 333.33 - 0.5),
      Biff.boolErr(6, 0, 1, 1),
      Biff.boolErr(6, 1, 1, 0),
      Biff.boolErr(7, 0, 1, 0x07, error: true),
      Biff.boolErr(7, 1, 1, 0x2A, error: true),
      Biff.mulRk(8, 0, [
        (1, Rk.integer(1)),
        (1, Rk.integer(2)),
        (1, Rk.integer(3)),
      ]),
      Biff.mergeCells([(10, 11, 0, 2), (13, 13, 0, 3)]),
      Biff.labelSst(10, 0, 1, 4),
      Biff.labelSst(13, 0, 1, 0),
    ]),
    SheetSpec('Second', [
      Biff.number(0, 0, 1, 7),
      Biff.number(1, 0, 1, 8),
      Biff.mulBlank(2, 0, [1, 1]),
    ]),
    SheetSpec('Hidden', [Biff.labelSst(0, 0, 1, 6)], state: 1),
  ],
);

Uint8List _formats() => buildXls(
  sst: ['Percent', 'Currency', 'Date', 'Scientific', 'Text formula'],
  styles: _styles(
    [
      Biff.format(164, '0.0000'),
      Biff.format(165, r'"$"#,##0.00'),
      Biff.format(166, 'yyyy-mm-dd'),
    ],
    [
      const XfSpec(format: 9), // 2: 0%
      const XfSpec(format: 165), // 3: currency
      const XfSpec(format: 166), // 4: ISO date
      const XfSpec(format: 11), // 5: 0.00E+00
      const XfSpec(format: 164), // 6
      const XfSpec(format: 14), // 7: built-in date
    ],
  ),
  sheets: [
    SheetSpec('Formats', [
      Biff.labelSst(0, 0, 1, 0),
      Biff.number(0, 1, 2, 0.256),
      Biff.labelSst(1, 0, 1, 1),
      Biff.number(1, 1, 3, 1234.5),
      Biff.labelSst(2, 0, 1, 2),
      Biff.number(2, 1, 4, 41640),
      Biff.number(2, 2, 7, 41640),
      Biff.labelSst(3, 0, 1, 3),
      Biff.number(3, 1, 5, 12345.678),
      Biff.number(4, 1, 6, 3.14159265),
      Biff.labelSst(5, 0, 1, 4),
      Biff.formula(5, 1, 1, 'x'),
      Biff.stringRecord('computed text'),
      Biff.formula(6, 1, 1, true),
      Biff.formula(7, 1, 1, FormulaError.div0),
      Biff.formula(8, 1, 1, 42.0),
    ]),
  ],
);

Uint8List _largeSst() {
  final strings = [
    for (var i = 0; i < 3000; i++)
      i % 7 == 0 ? 'Zeile $i üäö €' : 'Row number $i',
  ];
  return buildXls(
    sst: strings,
    sheets: [
      SheetSpec('Strings', [
        for (var i = 0; i < 3000; i++) Biff.labelSst(i, 0, 1, i),
        for (var i = 0; i < 3000; i += 3) Biff.number(i, 1, 1, i * 1.5),
      ]),
    ],
  );
}
