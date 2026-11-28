import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart' show PixelTile, RenderedTile;
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/paint/tile_renderer.dart';

import 'helpers/ooxml_zip.dart';

XlsxWorkbook _parse(Uint8List bytes) =>
    const XlsxParser().parse(PackageReader.open(bytes));

DisplayList _paint(Uint8List bytes) {
  final wb = _parse(bytes);
  return XlsxPainter().paint(wb.sheets.first, wb.styles, wb);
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

List<DrawParagraphOp> _paragraphs(DisplayList l) =>
    l.ops.whereType<DrawParagraphOp>().toList();

/// Page-space x extent `(left, right)` of the glyphs of a paragraph op.
(double, double) _glyphSpan(DrawParagraphOp op) {
  final boxes = op.paragraph.getBoxesForRange(0, 3);
  final left = boxes.map((b) => b.left).reduce((a, b) => a < b ? a : b);
  final right = boxes.map((b) => b.right).reduce((a, b) => a > b ? a : b);
  return (op.offset.dx + left, op.offset.dx + right);
}

/// Total ink (0 = white page) in a tile; sub-pixel decoration lines count.
int _inkAmount(RenderedTile t) {
  var sum = 0;
  final pixels = (t as PixelTile).pixels;
  for (var i = 0; i < pixels.length; i += 4) {
    sum += 255 - pixels[i];
  }
  return sum ~/ 255;
}

Future<int> _ink(int styleIndex) async {
  final list = _paint(
    xlsxOf(
      stylesXml: _styles,
      sharedStrings: ['Hello'],
      sheetXml: xlsxSheet(
        '<row r="1"><c r="A1" s="$styleIndex" t="s"><v>0</v></c></row>',
        pre: '<cols><col min="1" max="1" width="20" customWidth="1"/></cols>',
      ),
    ),
  );
  final tile = await TileRenderer().render(
    list,
    const ui.Rect.fromLTWH(0, 0, 100, 16),
    3,
  );
  return _inkAmount(tile);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('XLSX alignment', () {
    test('left / centre / right alignment is applied exactly once', () {
      final list = _paint(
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
      final paras = _paragraphs(list);
      expect(paras, hasLength(3));
      final (leftL, _) = _glyphSpan(paras[0]);
      final (midL, midR) = _glyphSpan(paras[1]);
      final (_, endR) = _glyphSpan(paras[2]);
      expect(leftL, closeTo(2, 0.5));
      expect((midL + midR) / 2, closeTo(colW / 2, 0.5));
      expect(endR, closeTo(colW - 2, 0.5));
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
      final layout = XlsxLayout.layoutSheet(sheet);
      expect(layout.rowHeights[1], 0);
      expect(layout.rowHeights[0], greaterThan(0));
      expect(layout.rowTops[2], layout.rowTops[1]);
      expect(layout.colWidths[1], 0);
      expect(layout.colLefts[2], layout.colLefts[1]);
    });

    test('cells in hidden rows/cols are not painted', () {
      final list = _paint(bytes);
      // Only A1 and A3 remain visible.
      expect(_paragraphs(list), hasLength(2));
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
      final list = XlsxPainter().paint(sheet, wb.styles, wb);
      expect(list.size.width, lessThan(5000));
      expect(list.size.height, lessThan(5000));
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
      final plain = await _ink(0);
      final underlined = await _ink(3);
      final struck = await _ink(4);
      expect(plain, greaterThan(0));
      expect(underlined, greaterThan(plain + 8));
      expect(struck, greaterThan(plain + 8));
    });
  });
}
