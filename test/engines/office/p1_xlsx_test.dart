import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/ooxml_zip.dart';
import 'helpers/tile_pixels.dart';

XlsxWorkbook _parse(Uint8List bytes) =>
    const XlsxParser().parse(PackageReader.open(bytes));

XlsxSheetIndex _index(Uint8List bytes) {
  final wb = _parse(bytes);
  return XlsxSheetIndex.build(wb.sheets.first, wb);
}

const _styles =
    '<styleSheet xmlns="$xNs">'
    '<fonts count="3">'
    '<font><sz val="11"/><name val="Liberation Sans"/></font>'
    '<font><sz val="11"/><u/><name val="Liberation Sans"/></font>'
    '<font><sz val="11"/><strike/><name val="Liberation Sans"/></font>'
    '</fonts>'
    '<fills count="1"><fill><patternFill patternType="none"/></fill></fills>'
    '<borders count="1"><border/></borders>'
    '<cellXfs count="5">'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment horizontal="center"/></xf>'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment horizontal="right"/></xf>'
    '<xf numFmtId="0" fontId="1" fillId="0" borderId="0"/>'
    '<xf numFmtId="0" fontId="2" fillId="0" borderId="0"/>'
    '</cellXfs></styleSheet>';

Future<XlsxHandle> _open(Uint8List bytes) async {
  final h = await OfficeSuiteEngine().open(
    DocumentSource.bytes(bytes, fileName: 'a.xlsx'),
  );
  return h as XlsxHandle;
}

/// Ink (0 = white) of a tile: sub-pixel decoration lines count.
Future<int> _ink(RenderedTile t) async {
  var sum = 0;
  final pixels = await pixelsOf(t);
  for (var i = 0; i < pixels.length; i += 4) {
    sum += 255 - pixels[i];
  }
  return sum ~/ 255;
}

/// Horizontal ink extent `(left, right)` in points of the pixel row band
/// `[y0, y1)` of a tile rendered at [scale].
Future<(double, double)> _inkSpan(
  RenderedTile t,
  double scale,
  int y0,
  int y1,
) async {
  final px = await pixelsOf(t);
  var left = t.width, right = -1;
  for (var y = y0; y < y1; y++) {
    for (var x = 0; x < t.width; x++) {
      if (px[(y * t.width + x) * 4] < 160) {
        if (x < left) left = x;
        if (x > right) right = x;
      }
    }
  }
  return (left / scale, (right + 1) / scale);
}

Future<int> _styleInk(int styleIndex) async {
  final h = await _open(
    xlsxOf(
      stylesXml: _styles,
      sharedStrings: ['Hello'],
      sheetXml: xlsxSheet(
        '<row r="1"><c r="A1" s="$styleIndex" t="s"><v>0</v></c></row>',
        pre: '<cols><col min="1" max="1" width="20" customWidth="1"/></cols>',
      ),
    ),
  );
  final tile = await h.renderTile(
    const TileRequest(
      partIndex: 0,
      region: ui.Rect.fromLTWH(0, 0, 100, 16),
      scale: 3,
    ),
  );
  final ink = await _ink(tile);
  tile.dispose();
  await h.close();
  return ink;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('XLSX alignment', () {
    test('left / centre / right alignment is applied exactly once', () async {
      final h = await _open(
        xlsxOf(
          stylesXml: _styles,
          sharedStrings: ['Lft', 'Mid', 'End'],
          sheetXml: xlsxSheet(
            '<row r="1"><c r="A1" s="0" t="s"><v>0</v></c></row>'
            '<row r="2"><c r="A2" s="1" t="s"><v>1</v></c></row>'
            '<row r="3"><c r="A3" s="2" t="s"><v>2</v></c></row>',
            pre: '<cols><col min="1" max="1" width="30" customWidth="1"/></cols>',
          ),
        ),
      );
      final colW = XlsxLayout.excelColWidthToPoints(30);
      const scale = 4.0;
      final tile = await h.renderTile(
        TileRequest(
          partIndex: 0,
          region: ui.Rect.fromLTWH(0, 0, colW, 45),
          scale: scale,
        ),
      );
      // Rows are 15 pt tall; text sits in the lower part of each row, the
      // gridline between rows is lighter than the ink threshold.
      final (leftL, _) = await _inkSpan(tile, scale, 2 * 4, 14 * 4);
      final (midL, midR) = await _inkSpan(tile, scale, 17 * 4, 29 * 4);
      final (_, endR) = await _inkSpan(tile, scale, 32 * 4, 44 * 4);
      expect(leftL, closeTo(2, 1.0));
      expect((midL + midR) / 2, closeTo(colW / 2, 1.0));
      expect(endR, closeTo(colW - 2, 1.0));
      tile.dispose();
      await h.close();
    });
  });

  group('XLSX hidden rows and columns', () {
    final bytes = xlsxOf(
      sharedStrings: ['a', 'b', 'c', 'd'],
      sheetXml: xlsxSheet(
        '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>'
        '<row r="2" hidden="1"><c r="A2" t="s"><v>2</v></c></row>'
        '<row r="3"><c r="A3" t="s"><v>3</v></c></row>',
        pre: '<cols><col min="2" max="2" width="12" hidden="1" customWidth="1"/></cols>',
      ),
    );

    test('hidden row/col get zero extent', () {
      final sheet = _parse(bytes).sheets.first;
      expect(sheet.rowHeights.single.hidden, isTrue);
      final index = _index(bytes);
      expect(index.rowHeight(1), 0);
      expect(index.rowHeight(0), greaterThan(0));
      expect(index.rowTop(2), index.rowTop(1));
      expect(index.colWidth(1), 0);
      expect(index.colLeft(2), index.colLeft(1));
    });

    test('cells in hidden rows/cols are not painted', () async {
      final h = await _open(bytes);
      await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: ui.Rect.fromLTWH(0, 0, 200, 100),
          scale: 1,
        ),
      );
      // Only A1 and A3 remain visible.
      expect(h.painterFor(0).lastPaintedCells, 2);
      await h.close();
    });
  });

  group('XLSX paint range', () {
    test('bogus <dimension> does not inflate the paint range', () {
      final wb = _parse(
        xlsxOf(
          sharedStrings: ['x'],
          sheetXml: xlsxSheet(
            '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="C3" t="s"><v>0</v></c></row>',
            pre: '<dimension ref="A1:XFD1048576"/>',
          ),
        ),
      );
      final sheet = wb.sheets.first;
      expect(sheet.usedRange.maxCol, 2);
      expect(sheet.usedRange.maxRow, 2);
      final range = XlsxLayout.paintRangeFor(sheet);
      expect(range.colCount, lessThan(100));
      expect(range.rowCount, lessThan(200));
      final index = XlsxSheetIndex.build(sheet, wb);
      expect(index.size.width, lessThan(5000));
      expect(index.size.height, lessThan(5000));
    });

    test('merges extend the populated range', () {
      final wb = _parse(
        xlsxOf(
          sharedStrings: ['x'],
          sheetXml:
              '<worksheet xmlns="$xNs"><sheetData>'
              '<row r="1"><c r="A1" t="s"><v>0</v></c></row></sheetData>'
              '<mergeCells count="1"><mergeCell ref="A1:E2"/></mergeCells></worksheet>',
        ),
      );
      expect(wb.sheets.first.usedRange.maxCol, 4);
      expect(wb.sheets.first.usedRange.maxRow, 1);
    });
  });

  group('XLSX cells without r', () {
    test('column and row indexes run on from the previous cell/row', () {
      final sheet = _parse(
        xlsxOf(
          sharedStrings: ['p', 'q', 'r', 's', 't'],
          sheetXml: xlsxSheet(
            '<row r="1"><c t="s"><v>0</v></c><c t="s"><v>1</v></c>'
            '<c r="E1" t="s"><v>2</v></c><c t="s"><v>3</v></c></row>'
            '<row><c t="s"><v>4</v></c></row>',
          ),
        ),
      ).sheets.first;
      expect(sheet.cells.keys.toSet(), {'A1', 'B1', 'E1', 'F1', 'A2'});
      expect(sheet.cells['F1']!.col, 5);
      expect(sheet.cells['A2']!.row, 1);
      expect(sheet.cells['B1']!.rawValue, '1');
    });
  });

  group('XLSX underline / strike', () {
    test('are painted', () async {
      final plain = await _styleInk(0);
      final underlined = await _styleInk(3);
      final struck = await _styleInk(4);
      expect(plain, greaterThan(0));
      expect(underlined, greaterThan(plain + 8));
      expect(struck, greaterThan(plain + 8));
    });
  });
}
