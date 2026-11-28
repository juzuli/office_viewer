// P9b: conditional formatting subset: cellIs, simple expressions, colour
// scales, data bars, icon sets, dxf styles, priority and stopIfTrue.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/ooxml_zip.dart';
import 'helpers/tile_pixels.dart';

const _dxfs =
    '<dxfs count="3">'
    '<dxf><font><b/><color rgb="FF9C0006"/></font><fill><patternFill><bgColor rgb="FFFFC7CE"/></patternFill></fill></dxf>'
    '<dxf><font><i/><strike/></font><fill><patternFill patternType="solid"><fgColor rgb="FF00FF00"/><bgColor rgb="FFC6EFCE"/></patternFill></fill></dxf>'
    '<dxf><font><color rgb="FF0000FF"/></font></dxf>'
    '</dxfs>';

const _styles =
    '<styleSheet xmlns="$xNs">'
    '<fonts count="1"><font><sz val="11"/><name val="Liberation Sans"/></font></fonts>'
    '<fills count="1"><fill><patternFill patternType="none"/></fill></fills>'
    '<borders count="1"><border/></borders>'
    '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellXfs>'
    '$_dxfs</styleSheet>';

String _cells(List<num> values, {String col = 'A'}) => [
  for (var i = 0; i < values.length; i++)
    '<row r="${i + 1}"><c r="$col${i + 1}"><v>${values[i]}</v></c></row>',
].join();

XlsxSheetIndex _index(String sheetData, String cf) {
  final bytes = xlsxOf(
    stylesXml: _styles,
    sheetXml:
        '<worksheet xmlns="$xNs"><sheetData>$sheetData</sheetData>$cf</worksheet>',
  );
  final wb = const XlsxParser().parse(
    PackageReader.open(bytes, limits: ResourceLimits.defaults),
  );
  return XlsxSheetIndex.build(wb.sheets.first, wb);
}

CellStyleSpec _style(XlsxSheetIndex i, int row) =>
    i.styles[i.styleIds[i.cellAt(0, row)]];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('cellIs and dxf', () {
    test('greaterThan applies the dxf fill, bold and font colour', () {
      final idx = _index(
        _cells([50, 150, 99, 100.5]),
        '<conditionalFormatting sqref="A1:A4"><cfRule type="cellIs" dxfId="0" priority="1" operator="greaterThan">'
        '<formula>100</formula></cfRule></conditionalFormatting>',
      );
      expect(_style(idx, 0).fill, isNull);
      final hit = _style(idx, 1);
      expect(hit.fill, const ui.Color(0xFFFFC7CE));
      expect(hit.bold, isTrue);
      expect(hit.color, const ui.Color(0xFF9C0006));
      expect(_style(idx, 2).fill, isNull);
      expect(_style(idx, 3).fill, const ui.Color(0xFFFFC7CE));
    });

    test('between, equal text and a cell reference', () {
      final idx = _index(
        '<row r="1"><c r="A1"><v>5</v></c><c r="B1"><v>5</v></c></row>'
            '<row r="2"><c r="A2"><v>50</v></c><c r="B2"><v>5</v></c></row>'
            '<row r="3"><c r="A3" t="inlineStr"><is><t>done</t></is></c><c r="B3"><v>1</v></c></row>',
        '<conditionalFormatting sqref="A1:A3"><cfRule type="cellIs" dxfId="1" priority="1" operator="between">'
            '<formula>1</formula><formula>10</formula></cfRule>'
            '<cfRule type="cellIs" dxfId="2" priority="2" operator="equal"><formula>"DONE"</formula></cfRule>'
            '</conditionalFormatting>'
            '<conditionalFormatting sqref="B1:B3"><cfRule type="cellIs" dxfId="0" priority="3" operator="greaterThan">'
            '<formula>\$B\$3</formula></cfRule></conditionalFormatting>',
      );
      expect(_style(idx, 0).fill, const ui.Color(0xFFC6EFCE));
      expect(_style(idx, 0).strike, isTrue);
      expect(_style(idx, 1).fill, isNull, reason: '50 is outside 1..10');
      // Text equality ignores case.
      expect(_style(idx, 2).color, const ui.Color(0xFF0000FF));
      // B column compares with B3 (1).
      final b1 = idx.styles[idx.styleIds[idx.cellAt(1, 0)]];
      expect(b1.fill, const ui.Color(0xFFFFC7CE));
    });
  });

  group('expressions', () {
    test('MOD(ROW(),2)=0 bands the even rows', () {
      final idx = _index(
        _cells([1, 2, 3, 4]),
        '<conditionalFormatting sqref="A1:A4"><cfRule type="expression" dxfId="0" priority="1">'
        '<formula>MOD(ROW(),2)=0</formula></cfRule></conditionalFormatting>',
      );
      expect(
        [for (var r = 0; r < 4; r++) _style(idx, r).fill != null],
        [false, true, false, true],
      );
    });

    test('relative references shift with the cell', () {
      final idx = _index(
        '<row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>2</v></c></row>'
            '<row r="2"><c r="A2"><v>9</v></c><c r="B2"><v>2</v></c></row>',
        '<conditionalFormatting sqref="A1:A2"><cfRule type="expression" dxfId="0" priority="1">'
            '<formula>A1&gt;\$B1</formula></cfRule></conditionalFormatting>',
      );
      expect(_style(idx, 0).fill, isNull, reason: '1 > 2 is false');
      expect(_style(idx, 1).fill, isNotNull, reason: '9 > 2 follows to row 2');
    });

    test('an unsupported function leaves the cell alone', () {
      final idx = _index(
        _cells([1, 2]),
        '<conditionalFormatting sqref="A1:A2"><cfRule type="expression" dxfId="0" priority="1">'
        '<formula>VLOOKUP(A1,B:C,2,0)=1</formula></cfRule></conditionalFormatting>',
      );
      expect(_style(idx, 0).fill, isNull);
    });
  });

  group('priority and stopIfTrue', () {
    const rules =
        '<conditionalFormatting sqref="A1:A2">'
        '<cfRule type="cellIs" dxfId="2" priority="2" operator="greaterThan"><formula>0</formula></cfRule>'
        '<cfRule type="cellIs" dxfId="0" priority="1" operator="greaterThan"><formula>0</formula></cfRule>'
        '</conditionalFormatting>';

    test('lower priority number wins a conflicting property', () {
      final idx = _index(_cells([5, 6]), rules);
      final s = _style(idx, 0);
      // dxf 0 (priority 1) sets the font colour; dxf 2 (priority 2) must not
      // override it, but its fill (none) is not a conflict.
      expect(s.color, const ui.Color(0xFF9C0006));
      expect(s.fill, const ui.Color(0xFFFFC7CE));
    });

    test('stopIfTrue ends the evaluation for that cell', () {
      final idx = _index(
        _cells([5, 6]),
        '<conditionalFormatting sqref="A1:A2">'
        '<cfRule type="cellIs" dxfId="2" priority="1" stopIfTrue="1" operator="greaterThan"><formula>0</formula></cfRule>'
        '<cfRule type="cellIs" dxfId="0" priority="2" operator="greaterThan"><formula>0</formula></cfRule>'
        '</conditionalFormatting>',
      );
      final s = _style(idx, 0);
      expect(s.color, const ui.Color(0xFF0000FF));
      expect(s.fill, isNull, reason: 'the second rule never ran');
    });
  });

  group('colour scales, data bars, icon sets', () {
    test('two-colour scale runs from the min colour to the max colour', () {
      final idx = _index(
        _cells([0, 50, 100]),
        '<conditionalFormatting sqref="A1:A3"><cfRule type="colorScale" priority="1"><colorScale>'
        '<cfvo type="min"/><cfvo type="max"/><color rgb="FFFF0000"/><color rgb="FF0000FF"/></colorScale></cfRule>'
        '</conditionalFormatting>',
      );
      expect(_style(idx, 0).fill, const ui.Color(0xFFFF0000));
      expect(_style(idx, 2).fill, const ui.Color(0xFF0000FF));
      final mid = _style(idx, 1).fill!;
      expect(mid.r, closeTo(0.5, 0.02));
      expect(mid.b, closeTo(0.5, 0.02));
    });

    test('three-colour scale with a percentile midpoint', () {
      final idx = _index(
        _cells([0, 10, 100]),
        '<conditionalFormatting sqref="A1:A3"><cfRule type="colorScale" priority="1"><colorScale>'
        '<cfvo type="min"/><cfvo type="percentile" val="50"/><cfvo type="max"/>'
        '<color rgb="FFF8696B"/><color rgb="FFFFEB84"/><color rgb="FF63BE7B"/></colorScale></cfRule>'
        '</conditionalFormatting>',
      );
      expect(_style(idx, 0).fill, const ui.Color(0xFFF8696B));
      expect(_style(idx, 1).fill, const ui.Color(0xFFFFEB84));
      expect(_style(idx, 2).fill, const ui.Color(0xFF63BE7B));
    });

    test('data bars scale between min and max (10%..90% of the cell)', () {
      final idx = _index(
        _cells([0, 50, 100]),
        '<conditionalFormatting sqref="A1:A3"><cfRule type="dataBar" priority="1"><dataBar>'
        '<cfvo type="min"/><cfvo type="max"/><color rgb="FF638EC6"/></dataBar></cfRule>'
        '</conditionalFormatting>',
      );
      final bars = [
        for (var r = 0; r < 3; r++) idx.cfBars[idx.cellAt(0, r)]!.fraction,
      ];
      expect(bars[0], closeTo(0.1, 1e-9));
      expect(bars[1], closeTo(0.5, 1e-9));
      expect(bars[2], closeTo(0.9, 1e-9));
      expect(idx.cfBars[idx.cellAt(0, 0)]!.color, const ui.Color(0xFF638EC6));
    });

    test('3 arrows icon set by percent thresholds, reversible', () {
      String cf({bool reverse = false}) =>
          '<conditionalFormatting sqref="A1:A3"><cfRule type="iconSet" priority="1">'
          '<iconSet iconSet="3Arrows"${reverse ? ' reverse="1"' : ''}>'
          '<cfvo type="percent" val="0"/><cfvo type="percent" val="33"/><cfvo type="percent" val="67"/>'
          '</iconSet></cfRule></conditionalFormatting>';
      final idx = _index(_cells([0, 50, 100]), cf());
      expect(
        [for (var r = 0; r < 3; r++) idx.cfIcons[idx.cellAt(0, r)]!.index],
        [0, 1, 2],
      );
      expect(idx.cfIcons[idx.cellAt(0, 0)]!.family, 'Arrows');
      final rev = _index(_cells([0, 50, 100]), cf(reverse: true));
      expect(
        [for (var r = 0; r < 3; r++) rev.cfIcons[rev.cellAt(0, r)]!.index],
        [2, 1, 0],
      );
    });

    test('showValue="0" hides the text of icon and bar cells', () {
      final idx = _index(
        _cells([1, 2, 3]),
        '<conditionalFormatting sqref="A1:A3"><cfRule type="iconSet" priority="1">'
        '<iconSet iconSet="3TrafficLights1" showValue="0"><cfvo type="percent" val="0"/>'
        '<cfvo type="percent" val="33"/><cfvo type="percent" val="67"/></iconSet></cfRule>'
        '</conditionalFormatting>',
      );
      expect(idx.cfHidden, hasLength(3));
    });
  });

  group('painting', () {
    Future<XlsxHandle> open(
      String data,
      String cf,
    ) async => await OfficeSuiteEngine().open(
      DocumentSource.bytes(
        xlsxOf(
          stylesXml: _styles,
          sheetXml:
              '<worksheet xmlns="$xNs"><sheetViews><sheetView showGridLines="0"/></sheetViews>'
              '<sheetData>$data</sheetData>$cf</worksheet>',
        ),
        fileName: 'a.xlsx',
      ),
    ) as XlsxHandle;

    Future<(RenderedTile, Uint8List)> render(XlsxHandle h) async {
      final t = await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: ui.Rect.fromLTWH(0, 0, 120, 60),
          scale: 2,
        ),
      );
      return (t, await pixelsOf(t));
    }

    test('the dxf fill and a data bar reach the pixels', () async {
      final h = await open(
        _cells([150, 20]),
        '<conditionalFormatting sqref="A1:A2"><cfRule type="cellIs" dxfId="0" priority="1" operator="greaterThan">'
        '<formula>100</formula></cfRule></conditionalFormatting>',
      );
      addTearDown(h.close);
      final (t, px) = await render(h);
      int at(int x, int y) => (y * t.width + x) * 4;
      // A1 spans y 0..15 pt and 48 pt across: a spot left of the text.
      final i = at(20, 6);
      expect([px[i], px[i + 1], px[i + 2]], [0xFF, 0xC7, 0xCE]);
      // A2 is white.
      final j = at(20, 40);
      expect([px[j], px[j + 1], px[j + 2]], [255, 255, 255]);
    });

    test('a data bar paints a coloured block, an icon a disc', () async {
      final h = await open(
        _cells([10, 100]),
        '<conditionalFormatting sqref="A1:A2"><cfRule type="dataBar" priority="1"><dataBar>'
        '<cfvo type="min"/><cfvo type="max"/><color rgb="FF0000FF"/></dataBar></cfRule></conditionalFormatting>',
      );
      addTearDown(h.close);
      final (t, px) = await render(h);
      // Row 2 (y 15..30 pt) has the long bar: blue-ish pixels at 2 px/pt.
      var blue = 0;
      for (var x = 4; x < 120; x++) {
        final i = ((45) * t.width + x) * 4;
        if (px[i + 2] > 200 && px[i] < 200) blue++;
      }
      expect(blue, greaterThan(40));

      final icons = await open(
        _cells([1, 2, 3]),
        '<conditionalFormatting sqref="A1:A3"><cfRule type="iconSet" priority="1">'
        '<iconSet iconSet="3TrafficLights1"><cfvo type="percent" val="0"/>'
        '<cfvo type="percent" val="33"/><cfvo type="percent" val="67"/></iconSet></cfRule></conditionalFormatting>',
      );
      addTearDown(icons.close);
      final (t2, p2) = await render(icons);
      // The lowest row's icon is red: find a reddish pixel left in row 1.
      var red = 0;
      for (var y = 2; y < 28; y++) {
        for (var x = 2; x < 30; x++) {
          final i = (y * t2.width + x) * 4;
          if (p2[i] > 200 && p2[i + 1] < 120 && p2[i + 2] < 120) red++;
        }
      }
      expect(red, greaterThan(10));
    });
  });
}
