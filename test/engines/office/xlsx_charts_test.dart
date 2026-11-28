import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/ooxml/opc/package_reader.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_layout.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/charts/chart_painter.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_sheet_index.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_parser.dart';
import 'helpers/display_list_util.dart';

void main() {
  test('large_sheet.xlsx paints expanded grid and two charts', () async {
    final bytes = await File('test/fixtures/office/large_sheet.xlsx')
        .readAsBytes();
    final wb = const XlsxParser().parse(PackageReader.open(bytes));
    expect(wb.sheets, isNotEmpty);
    final sheet = wb.sheets.first;
    expect(sheet.charts.length, 2);
    expect(sheet.usedRange.colCount, 3);
    final paint = XlsxLayout.paintRangeFor(sheet);
    expect(paint.colCount, greaterThan(3));
    expect(paint.rowCount, greaterThan(7));

    final index = XlsxSheetIndex.build(sheet, wb);
    expect(index.size.width, greaterThan(200));
    expect(index.size.height, greaterThan(200));
    expect(index.charts.length, 2);
    final chartLists = [
      for (final c in index.charts)
        DisplayList(
          ops: const ChartPainter().paint(c.model, c.bounds.size),
          size: c.bounds.size,
        ),
    ];
    final texts = chartLists
        .expand(placedTexts)
        .map((t) => t.text)
        .toSet();
    expect(texts.contains('Revenue vs. Cost'), isTrue);
    expect(texts.contains('Revenue trend'), isTrue);
    expect(texts.contains('Month'), isTrue);
    expect(texts.contains('USD thousands'), isTrue);
    expect(texts.contains('Revenue') || texts.contains('Cost'), isTrue);
    expect(
      chartLists.expand((l) => l.ops.whereType<FillRectOp>()).length,
      greaterThan(10),
    );
  });
}
