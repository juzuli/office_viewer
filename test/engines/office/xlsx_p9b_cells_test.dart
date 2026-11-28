// P9b: cell rendering fidelity: rotation, indent, shrink-to-fit, wrapped row
// heights, dashed/dotted/double borders, theme/indexed border colours and
// patterned fills.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/ooxml_zip.dart';
import 'helpers/tile_pixels.dart';

String _styles({
  String fills = '',
  String borders = '',
  required String xfs,
  int fillCount = 1,
  int borderCount = 1,
}) =>
    '<styleSheet xmlns="$xNs">'
    '<fonts count="1"><font><sz val="11"/><name val="Liberation Sans"/></font></fonts>'
    '<fills count="${fillCount + 1}"><fill><patternFill patternType="none"/></fill>$fills</fills>'
    '<borders count="${borderCount + 1}"><border/>$borders</borders>'
    '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>$xfs</cellXfs>'
    '</styleSheet>';

XlsxSheetIndex _index(Uint8List bytes) {
  final wb = const XlsxParser().parse(
    PackageReader.open(bytes, limits: ResourceLimits.defaults),
  );
  return XlsxSheetIndex.build(wb.sheets.first, wb);
}

Future<XlsxHandle> _open(Uint8List bytes) async =>
    await OfficeSuiteEngine().open(
      DocumentSource.bytes(bytes, fileName: 'a.xlsx'),
    ) as XlsxHandle;

/// Renders the top-left [w]x[h] points of sheet 0 at [scale].
Future<(RenderedTile, Uint8List)> _render(
  XlsxHandle h, {
  double w = 200,
  double hgt = 80,
  double scale = 4,
}) async {
  final tile = await h.renderTile(
    TileRequest(
      partIndex: 0,
      region: ui.Rect.fromLTWH(0, 0, w, hgt),
      scale: scale,
    ),
  );
  return (tile, await pixelsOf(tile));
}

/// Bounding box of dark pixels inside [box] (pixels), or null.
ui.Rect? _inkBox(RenderedTile t, Uint8List px, ui.Rect box) {
  int? x0, y0, x1, y1;
  for (var y = box.top.floor(); y < box.bottom.ceil(); y++) {
    for (var x = box.left.floor(); x < box.right.ceil(); x++) {
      if (x >= t.width || y >= t.height) continue;
      if (px[(y * t.width + x) * 4] < 120) {
        x0 = x0 == null ? x : (x < x0 ? x : x0);
        x1 = x1 == null ? x : (x > x1 ? x : x1);
        y0 = y0 == null ? y : (y < y0 ? y : y0);
        y1 = y1 == null ? y : (y > y1 ? y : y1);
      }
    }
  }
  if (x0 == null) return null;
  return ui.Rect.fromLTRB(x0.toDouble(), y0!.toDouble(), x1! + 1.0, y1! + 1.0);
}

Uint8List _book(String stylesXml, String sheetData, {String pre = ''}) =>
    xlsxOf(
      stylesXml: stylesXml,
      sheetXml: xlsxSheet(sheetData, pre: pre),
      sharedStrings: const [],
    );

String _cell(String ref, String text, {int s = 1}) =>
    '<c r="$ref" s="$s" t="inlineStr"><is><t>$text</t></is></c>';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('style parsing', () {
    test('alignment rotation, indent and shrink are read', () {
      final idx = _index(
        _book(
          _styles(
            xfs:
                '<xf fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment textRotation="45" indent="2" shrinkToFit="1"/></xf>'
                '<xf fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment textRotation="135"/></xf>'
                '<xf fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment textRotation="255"/></xf>',
          ),
          '<row r="1">${_cell('A1', 'a')}${_cell('B1', 'b', s: 2)}${_cell('C1', 'c', s: 3)}</row>',
        ),
      );
      final a = idx.styles[idx.styleIds[0]];
      expect(a.rotation, 45);
      expect(a.indent, 2);
      expect(a.shrink, isTrue);
      expect(idx.styles[idx.styleIds[1]].rotation, -45);
      final c = idx.styles[idx.styleIds[2]];
      expect(c.stacked, isTrue);
      expect(c.rotation, 0);
    });

    test('border colours use the workbook theme and the indexed palette', () {
      final idx = _index(
        _book(
          _styles(
            borders:
                '<border><left style="thin"><color indexed="10"/></left>'
                '<right style="dashed"><color indexed="18"/></right>'
                '<top style="double"><color theme="4"/></top>'
                '<bottom style="dotted"><color rgb="FF00FF00"/></bottom></border>',
            borderCount: 1,
            xfs: '<xf fontId="0" fillId="0" borderId="1"/>',
          ),
          '<row r="1">${_cell('A1', 'a')}</row>',
        ),
      );
      final s = idx.styles[idx.styleIds[0]];
      expect(s.borderLeft.$2, const ui.Color(0xFFFF0000));
      expect(s.borderRight.$2, const ui.Color(0xFF000080));
      expect(s.borderTop.$2, const ui.Color(0xFF4472C4), reason: 'accent1');
      expect(s.borderBottom.$2, const ui.Color(0xFF00FF00));
      expect(s.borderStyles.$1, XlsxBorderStyle.double);
      expect(s.borderStyles.$2, XlsxBorderStyle.dashed);
      expect(s.borderStyles.$3, XlsxBorderStyle.dotted);
    });

    test('grey patterns blend, hatch patterns keep their pattern', () {
      final idx = _index(
        _book(
          _styles(
            fills:
                '<fill><patternFill patternType="mediumGray"><fgColor rgb="FF000000"/><bgColor rgb="FFFFFFFF"/></patternFill></fill>'
                '<fill><patternFill patternType="darkHorizontal"><fgColor rgb="FFFF0000"/><bgColor rgb="FFFFFF00"/></patternFill></fill>',
            fillCount: 2,
            xfs:
                '<xf fontId="0" fillId="1" borderId="0"/>'
                '<xf fontId="0" fillId="2" borderId="0"/>',
          ),
          '<row r="1">${_cell('A1', 'a')}${_cell('B1', 'b', s: 2)}</row>',
        ),
      );
      final grey = idx.styles[idx.styleIds[0]];
      expect(grey.pattern, isNull);
      expect(grey.fill!.toARGB32() & 0xFF, closeTo(0x80, 2));
      final hatch = idx.styles[idx.styleIds[1]];
      expect(hatch.pattern, 'darkHorizontal');
      expect(hatch.patternColor, const ui.Color(0xFFFF0000));
      expect(hatch.fill, const ui.Color(0xFFFFFF00));
    });
  });

  group('wrapped rows', () {
    const wrapXf =
        '<xf fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment wrapText="1"/></xf>';
    const long =
        'a long sentence that wraps over several lines in a narrow column';

    test('a row without a height grows to the wrapped text', () {
      final idx = _index(
        _book(
          _styles(xfs: wrapXf),
          '<row r="1">${_cell('A1', long)}</row><row r="2">${_cell('A2', 'x')}</row>',
          pre: '<cols><col min="1" max="1" width="12" customWidth="1"/></cols>',
        ),
      );
      expect(idx.rowHeight(0), greaterThan(40));
      expect(idx.rowHeight(1), 15);
      expect(idx.rowTop(1), idx.rowHeight(0));
    });

    test('a stored row height wins', () {
      final idx = _index(
        _book(
          _styles(xfs: wrapXf),
          '<row r="1" ht="15" customHeight="1">${_cell('A1', long)}</row>',
          pre: '<cols><col min="1" max="1" width="12" customWidth="1"/></cols>',
        ),
      );
      expect(idx.rowHeight(0), 15);
    });

    test('explicit line breaks count', () {
      final idx = _index(
        _book(
          _styles(xfs: wrapXf),
          '<row r="1">${_cell('A1', 'one&#10;two&#10;three')}</row>',
        ),
      );
      expect(idx.rowHeight(0), greaterThan(40));
    });
  });

  group('painting', () {
    test('rotated text turns the ink box tall and narrow', () async {
      final plain = await _open(
        _book(
          _styles(xfs: '<xf fontId="0" fillId="0" borderId="0"/>'),
          '<row r="1" ht="80" customHeight="1">${_cell('A1', 'Hello', s: 0)}</row>',
          pre: '<cols><col min="1" max="1" width="14" customWidth="1"/></cols>',
        ),
      );
      addTearDown(plain.close);
      final rot = await _open(
        _book(
          _styles(
            xfs: '<xf fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment textRotation="90"/></xf>',
          ),
          '<row r="1" ht="80" customHeight="1">${_cell('A1', 'Hello')}</row>',
          pre: '<cols><col min="1" max="1" width="14" customWidth="1"/></cols>',
        ),
      );
      addTearDown(rot.close);
      final (t1, p1) = await _render(plain, scale: 2);
      final (t2, p2) = await _render(rot, scale: 2);
      const box = ui.Rect.fromLTWH(0, 0, 100 * 2, 80 * 2);
      final a = _inkBox(t1, p1, box)!;
      final b = _inkBox(t2, p2, box)!;
      expect(a.width, greaterThan(a.height * 2), reason: 'horizontal text');
      expect(b.height, greaterThan(b.width * 2), reason: 'rotated text');
    });

    test('a hatch pattern paints lines, not a flat colour', () async {
      final h = await _open(
        _book(
          _styles(
            fills: '<fill><patternFill patternType="darkHorizontal"><fgColor rgb="FF000000"/><bgColor rgb="FFFFFFFF"/></patternFill></fill>',
            fillCount: 1,
            xfs: '<xf fontId="0" fillId="1" borderId="0"/>',
          ),
          '<row r="1" ht="40" customHeight="1">${_cell('A1', '')}</row>',
          pre:
              '<sheetViews><sheetView showGridLines="0"/></sheetViews>'
              '<cols><col min="1" max="1" width="14" customWidth="1"/></cols>',
        ),
      );
      addTearDown(h.close);
      final (t, px) = await _render(h, scale: 4);
      // Sample a column of pixels inside the cell: it alternates dark/white.
      var dark = 0, light = 0;
      for (var y = 8; y < 150; y++) {
        final v = px[(y * t.width + 100) * 4];
        if (v < 100) dark++;
        if (v > 200) light++;
      }
      expect(dark, greaterThan(20));
      expect(light, greaterThan(20));
    });

    Future<List<int>> column(
      XlsxHandle h,
      int x, {
      int y0 = 0,
      int y1 = 100,
    }) async {
      final (t, px) = await _render(h, scale: 4);
      return [for (var y = y0; y < y1; y++) px[(y * t.width + x) * 4]];
    }

    Future<XlsxHandle> bordered(String style) => _open(
      _book(
        _styles(
          borders:
              '<border><left/><right/><top/><bottom style="$style"><color rgb="FF000000"/></bottom></border>',
          xfs: '<xf fontId="0" fillId="0" borderId="1"/>',
        ),
        '<row r="1" ht="40" customHeight="1">${_cell('A1', '')}</row>',
        pre:
            '<sheetViews><sheetView showGridLines="0"/></sheetViews>'
            '<cols><col min="1" max="1" width="30" customWidth="1"/></cols>',
      ),
    );

    // The bottom border of A1 is at y = 40 pt = 160 px.
    Future<List<int>> row(
      XlsxHandle h,
      int y, {
      int x0 = 0,
      int x1 = 220,
    }) async {
      final (t, px) = await _render(h, scale: 4);
      return [for (var x = x0; x < x1; x++) px[(y * t.width + x) * 4]];
    }

    test('a dashed bottom border has gaps, a thin one does not', () async {
      final dashed = await bordered('dashed');
      final thin = await bordered('thin');
      addTearDown(dashed.close);
      addTearDown(thin.close);
      for (final dy in [-1, 0, 1]) {
        // Find the row with ink in the thin case.
        final r = await row(thin, 160 + dy);
        if (r.every((v) => v < 120)) {
          final d = await row(dashed, 160 + dy);
          expect(d.where((v) => v < 120), isNotEmpty);
          expect(d.where((v) => v > 200), isNotEmpty, reason: 'gaps');
          return;
        }
      }
      fail('no solid thin border row found');
    });

    test('a double border draws two separate lines', () async {
      final h = await bordered('double');
      addTearDown(h.close);
      final col = await column(h, 40, y0: 140, y1: 175);
      var runs = 0;
      var inInk = false;
      for (final v in col) {
        final ink = v < 150;
        if (ink && !inInk) runs++;
        inInk = ink;
      }
      expect(runs, 2);
    });

    test('shrink-to-fit keeps long text inside the cell', () async {
      final shrink = await _open(
        _book(
          _styles(
            xfs:
                '<xf fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment shrinkToFit="1"/></xf>'
                '<xf fontId="0" fillId="0" borderId="0"/>',
          ),
          '<row r="1" ht="30" customHeight="1">${_cell('A1', 'A fairly long label that cannot fit')}'
          '${_cell('B1', 'neighbour', s: 2)}</row>',
          pre:
              '<sheetViews><sheetView showGridLines="0"/></sheetViews>'
              '<cols><col min="1" max="1" width="10" customWidth="1"/></cols>',
        ),
      );
      addTearDown(shrink.close);
      final colW = shrink.sheets.single.sheet.colWidth(0);
      final (t, px) = await _render(shrink, scale: 4);
      final box = ui.Rect.fromLTWH(0, 0, colW * 4 - 1, 30 * 4);
      final ink = _inkBox(t, px, box)!;
      expect(ink.right, lessThanOrEqualTo(colW * 4));
      // The text reaches (nearly) the right inner edge: it filled the cell.
      expect(ink.right, greaterThan(colW * 4 * 0.8));
    });

    test('indent moves left-aligned text to the right', () async {
      Future<double> inkLeft(int indent) async {
        final h = await _open(
          _book(
            _styles(
              xfs:
                  '<xf fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment horizontal="left" indent="$indent"/></xf>',
            ),
            '<row r="1" ht="30" customHeight="1">${_cell('A1', 'Text')}</row>',
            pre:
                '<sheetViews><sheetView showGridLines="0"/></sheetViews>'
                '<cols><col min="1" max="1" width="20" customWidth="1"/></cols>',
          ),
        );
        addTearDown(h.close);
        final (t, px) = await _render(h, scale: 4);
        return _inkBox(t, px, const ui.Rect.fromLTWH(0, 0, 400, 120))!.left;
      }

      final a = await inkLeft(0);
      final b = await inkLeft(2);
      expect(b - a, greaterThan(20), reason: 'two indents are > 5 pt');
    });
  });
}
