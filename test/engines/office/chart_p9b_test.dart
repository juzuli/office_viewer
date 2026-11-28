// P9b: chart fidelity: horizontal/stacked/percent bars, area, scatter,
// doughnut, combo with a secondary axis, series colours, data labels only when
// enabled, axis scaling and number formats, legend placement.
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/charts/chart_model.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/charts/chart_painter.dart';
import 'package:office_viewer/src/engines/office/ooxml/opc/package_reader.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_parser.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_sheet_index.dart';

import 'helpers/display_list_util.dart';

const _cns = 'http://schemas.openxmlformats.org/drawingml/2006/chart';
const _ans = 'http://schemas.openxmlformats.org/drawingml/2006/main';

String _strCache(List<String> v) =>
    '<c:strCache><c:ptCount val="${v.length}"/>'
    '${[for (var i = 0; i < v.length; i++) '<c:pt idx="$i"><c:v>${v[i]}</c:v></c:pt>'].join()}</c:strCache>';

String _numCache(List<num> v, [String fmt = 'General']) =>
    '<c:numCache><c:formatCode>$fmt</c:formatCode><c:ptCount val="${v.length}"/>'
    '${[for (var i = 0; i < v.length; i++) '<c:pt idx="$i"><c:v>${v[i]}</c:v></c:pt>'].join()}</c:numCache>';

String _ser(
  int i,
  List<num> vals, {
  String name = 'S',
  String sp = '',
  String extra = '',
  List<String> cats = const ['A', 'B', 'C'],
}) =>
    '<c:ser><c:idx val="$i"/><c:order val="$i"/><c:tx><c:v>$name$i</c:v></c:tx>$sp$extra'
    '<c:cat><c:strRef><c:f>x</c:f>${_strCache(cats)}</c:strRef></c:cat>'
    '<c:val><c:numRef><c:f>y</c:f>${_numCache(vals)}</c:numRef></c:val></c:ser>';

String _chart(String plot, {String after = ''}) =>
    '<c:chartSpace xmlns:c="$_cns" xmlns:a="$_ans"><c:chart><c:plotArea>$plot</c:plotArea>$after</c:chart></c:chartSpace>';

const _axes =
    '<c:catAx><c:axId val="1"/><c:scaling><c:orientation val="minMax"/></c:scaling><c:delete val="0"/></c:catAx>'
    '<c:valAx><c:axId val="2"/><c:scaling><c:orientation val="minMax"/></c:scaling><c:delete val="0"/><c:majorGridlines/></c:valAx>';

DisplayList _paint(String xml, {Size size = const Size(400, 300)}) =>
    const ChartPainter().paintCachedChart(xml, size: size);

List<FillRectOp> _colored(DisplayList l, Color c) => [
  for (final o in l.ops.whereType<FillRectOp>())
    if (o.color == c) o,
];

void main() {
  group('horizontal and stacked bars', () {
    test('barDir=bar draws bars wider than tall with categories on the left', () {
      final l = _paint(
        _chart(
          '<c:barChart><c:barDir val="bar"/><c:grouping val="clustered"/>'
          '${_ser(0, [10, 20, 30], sp: '<c:spPr><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></c:spPr>')}'
          '<c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
        ),
      );
      final bars = _colored(l, const Color(0xFFFF0000));
      expect(bars, hasLength(3));
      for (final b in bars) {
        expect(b.rect.width, greaterThan(b.rect.height));
      }
      // Longer value, longer bar; first category at the bottom.
      expect(bars[2].rect.width, greaterThan(bars[0].rect.width));
      expect(bars[0].rect.top, greaterThan(bars[2].rect.top));
      final a = placedTexts(l).firstWhere((t) => t.text == 'A');
      expect(a.rect.right, lessThan(bars[0].rect.left));
    });

    test('stacked segments add up; percent stacked fills the axis', () {
      String xml(String grouping) => _chart(
        '<c:barChart><c:barDir val="col"/><c:grouping val="$grouping"/>'
        '${_ser(0, [10, 20, 30], sp: '<c:spPr><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></c:spPr>')}'
        '${_ser(1, [30, 20, 10], sp: '<c:spPr><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></c:spPr>')}'
        '<c:overlap val="100"/><c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
      );
      final stacked = _paint(xml('stacked'));
      final red = _colored(stacked, const Color(0xFFFF0000));
      final blue = _colored(stacked, const Color(0xFF0000FF));
      // Same x column; the blue segment sits on the red one.
      expect(blue[0].rect.left, closeTo(red[0].rect.left, 1e-6));
      expect(blue[0].rect.bottom, closeTo(red[0].rect.top, 0.6));
      // Equal totals (40): equal stack tops.
      final tops = [for (var i = 0; i < 3; i++) blue[i].rect.top];
      expect(tops[0], closeTo(tops[1], 0.6));
      expect(tops[1], closeTo(tops[2], 0.6));

      final pct = _paint(xml('percentStacked'));
      final labels = placedTexts(pct).map((t) => t.text).toSet();
      expect(labels, contains('100%'));
      expect(labels, contains('0%'));
      final r = _colored(pct, const Color(0xFFFF0000));
      final b = _colored(pct, const Color(0xFF0000FF));
      // Every column reaches the top: red + blue height is the plot height.
      final h0 = r[0].rect.height + b[0].rect.height;
      final h1 = r[1].rect.height + b[1].rect.height;
      expect(h0, closeTo(h1, 1.0));
    });

    test('gapWidth and overlap change the bar width', () {
      String xml(int gap, int overlap) => _chart(
        '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>'
        '${_ser(0, [10, 20, 30], sp: '<c:spPr><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></c:spPr>')}'
        '${_ser(1, [5, 5, 5], sp: '<c:spPr><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></c:spPr>')}'
        '<c:gapWidth val="$gap"/><c:overlap val="$overlap"/><c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
      );
      final narrow = _colored(_paint(xml(300, 0)), const Color(0xFFFF0000));
      final wide = _colored(_paint(xml(20, 0)), const Color(0xFFFF0000));
      expect(wide.first.rect.width, greaterThan(narrow.first.rect.width * 1.5));
      final overlapped = _paint(xml(100, 100));
      final r = _colored(overlapped, const Color(0xFFFF0000)).first.rect;
      final b = _colored(overlapped, const Color(0xFF0000FF)).first.rect;
      expect(b.left, closeTo(r.left, 0.01), reason: '100% overlap');
    });
  });

  group('series colours', () {
    test('spPr srgb, scheme colour with modifiers and the theme default', () {
      final l = _paint(
        _chart(
          '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>'
          '${_ser(0, [10, 20, 30], sp: '<c:spPr><a:solidFill><a:schemeClr val="accent2"/></a:solidFill></c:spPr>')}'
          '${_ser(1, [30, 20, 10])}'
          '<c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
        ),
      );
      // Series 0 states accent2; series 1 takes the default second accent,
      // which is the same colour.
      expect(_colored(l, const Color(0xFFED7D31)), hasLength(6));
    });

    test('lumMod darkens in HSL, not to grey', () {
      final l = _paint(
        _chart(
          '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>'
          '${_ser(0, [10, 20, 30], sp: '<c:spPr><a:solidFill><a:srgbClr val="FF0000"><a:lumMod val="50000"/></a:srgbClr></a:solidFill></c:spPr>')}'
          '<c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
        ),
      );
      final bar = l.ops.whereType<FillRectOp>().firstWhere(
        (o) => o.color.r > 0.3 && o.color.g < 0.05,
      );
      expect(bar.color.r, closeTo(0.5, 0.02));
      expect(bar.color.b, closeTo(0, 0.02));
    });
  });

  group('data labels', () {
    String bars(String extra) => _chart(
      '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>'
      '${_ser(0, [111, 222, 333], extra: extra)}'
      '<c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
    );

    test('no labels unless enabled', () {
      final texts = placedTexts(_paint(bars(''))).map((t) => t.text).toSet();
      expect(texts, isNot(contains('111')));
      expect(texts, isNot(contains('333')));
    });

    test('showVal labels each bar, in category order', () {
      final l = _paint(
        bars(
          '<c:dLbls><c:showVal val="1"/><c:showCatName val="0"/>'
          '<c:showSerName val="0"/><c:showPercent val="0"/></c:dLbls>',
        ),
      );
      final labels = placedTexts(l)
          .where((t) => ['111', '222', '333'].contains(t.text))
          .toList();
      expect(labels.map((t) => t.text), ['111', '222', '333']);
    });

    test('a group-level dLbls applies to every series', () {
      final l = _paint(
        _chart(
          '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>'
          '${_ser(0, [111, 222, 333])}'
          '<c:dLbls><c:showVal val="1"/></c:dLbls>'
          '<c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
        ),
      );
      expect(placedTexts(l).map((t) => t.text), contains('222'));
    });
  });

  group('axes', () {
    test('min, max and majorUnit from the file; number format on the axis', () {
      final l = _paint(
        _chart(
          '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>${_ser(0, [1500, 2500, 3500])}'
          '<c:axId val="1"/><c:axId val="2"/></c:barChart>'
          '<c:catAx><c:axId val="1"/><c:scaling><c:orientation val="minMax"/></c:scaling></c:catAx>'
          '<c:valAx><c:axId val="2"/><c:scaling><c:orientation val="minMax"/><c:max val="4000"/><c:min val="1000"/></c:scaling>'
          '<c:majorGridlines/><c:numFmt formatCode="#,##0" sourceLinked="0"/><c:majorUnit val="1000"/></c:valAx>',
        ),
      );
      final texts = placedTexts(l).map((t) => t.text).toList();
      expect(texts.where((t) => RegExp(r'^[\d,]+$').hasMatch(t)), [
        '1,000',
        '2,000',
        '3,000',
        '4,000',
      ]);
    });

    test('a percent number format is applied to the value axis', () {
      final l = _paint(
        _chart(
          '<c:lineChart><c:grouping val="standard"/>${_ser(0, [0.1, 0.25, 0.4])}'
          '<c:axId val="1"/><c:axId val="2"/></c:lineChart>'
          '<c:catAx><c:axId val="1"/></c:catAx>'
          '<c:valAx><c:axId val="2"/><c:scaling><c:orientation val="minMax"/></c:scaling>'
          '<c:majorGridlines/><c:numFmt formatCode="0%" sourceLinked="0"/></c:valAx>',
        ),
      );
      final texts = placedTexts(l).map((t) => t.text).toSet();
      expect(texts.any((t) => t.endsWith('%')), isTrue);
      expect(texts, contains('0%'));
    });

    test('gridlines only when the axis has majorGridlines', () {
      String xml(String grid) => _chart(
        '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>${_ser(0, [1, 2, 3])}'
        '<c:axId val="1"/><c:axId val="2"/></c:barChart>'
        '<c:catAx><c:axId val="1"/></c:catAx><c:valAx><c:axId val="2"/>$grid</c:valAx>',
      );
      int strokes(DisplayList l) =>
          l.ops.whereType<PathOp>().where((o) => o.paint.stroke != null).length;
      expect(
        strokes(_paint(xml('<c:majorGridlines/>'))),
        greaterThan(strokes(_paint(xml('')))),
      );
    });
  });

  group('legend', () {
    test('legendPos t, l and b place the entries', () {
      Rect legendRect(String pos) {
        final l = _paint(
          _chart(
            '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/>${_ser(0, [1, 2, 3], name: 'Rev')}'
            '<c:axId val="1"/><c:axId val="2"/></c:barChart>$_axes',
            after: '<c:legend><c:legendPos val="$pos"/></c:legend>',
          ),
        );
        return placedTexts(l).firstWhere((t) => t.text == 'Rev0').rect;
      }

      expect(legendRect('t').top, lessThan(40));
      expect(legendRect('b').top, greaterThan(250));
      expect(legendRect('l').right, lessThan(120));
      expect(legendRect('r').left, greaterThan(250));
    });
  });

  group('the p9b_charts.xlsx fixture', () {
    late List<SheetChart> charts;
    setUpAll(() {
      final bytes = File('test/fixtures/office/p9b/p9b_charts.xlsx')
          .readAsBytesSync();
      final wb = const XlsxParser().parse(PackageReader.open(bytes));
      charts = XlsxSheetIndex.build(wb.sheets.first, wb).charts;
    });

    DisplayList painted(int i) => DisplayList(
      ops: const ChartPainter().paint(charts[i].model, charts[i].bounds.size),
      size: charts[i].bounds.size,
    );

    test('seven charts, each with its kind and groups', () {
      expect(charts, hasLength(7));
      expect(charts[0].model.groups.single.horizontal, isTrue);
      expect(charts[1].model.groups.single.grouping.name, 'stacked');
      expect(charts[2].model.kind, ChartKind.area);
      expect(charts[3].model.kind, ChartKind.scatter);
      expect(charts[4].model.kind, ChartKind.doughnut);
      expect(charts[4].model.groups.single.holeSize, 55);
      final combo = charts[5].model;
      expect(combo.groups.map((g) => g.kind), [ChartKind.bar, ChartKind.line]);
      expect(combo.groups.map((g) => g.secondary), [false, true]);
      expect(combo.valAxis2?.max, 0.5);
    });

    test('theme accents colour series without spPr colour', () {
      // chart 0 uses scheme colours accent1 / accent2.
      final l = painted(0);
      final colors = {for (final o in l.ops.whereType<FillRectOp>()) o.color};
      expect(colors, contains(const Color(0xFF4472C4)));
      expect(colors, contains(const Color(0xFFED7D31)));
    });

    test('the combo chart has a secondary axis with percent labels', () {
      final texts = placedTexts(painted(5)).map((t) => t.text).toSet();
      expect(texts, containsAll(['0%', '50%', '250', '0']));
    });

    test('the doughnut has a real hole and percent labels', () {
      final l = painted(4);
      final slices = l.ops
          .whereType<PathOp>()
          .where((o) => o.paint.fill != null)
          .toList();
      expect(slices, hasLength(6));
      // Slices are rings: none contains the centre of the doughnut.
      final centre = slices.first.path.bounds.center;
      expect(slices.every((s) => s.path.bounds.contains(centre)), isFalse);
      final texts = placedTexts(l).map((t) => t.text).toList();
      expect(texts.where((t) => t.endsWith('%')), hasLength(6));
    });

    test('lines: markers and data labels follow the file', () {
      final l = painted(6);
      final texts = placedTexts(l).map((t) => t.text).toSet();
      expect(texts, contains('210'), reason: 'Sales labels are on');
      expect(texts, isNot(contains('130')), reason: 'Cost labels are off');
      // Sales has square markers (filled rect ops of marker size).
      final markers = l.ops.whereType<FillRectOp>().where(
        (o) => o.rect.width < 10 && o.rect.height < 10 && o.rect.width > 3,
      );
      expect(markers.length, greaterThanOrEqualTo(6));
    });

    test('scatter draws markers only (the series line is noFill)', () {
      final l = painted(3);
      final lines = l.ops.whereType<PathOp>().where(
        (o) => o.paint.stroke != null && o.paint.strokeWidth >= 1.9,
      );
      expect(lines, isEmpty);
      expect(
        l.ops.whereType<PathOp>().where(
          (o) => o.paint.fill == const Color(0xFF70AD47),
        ),
        hasLength(6),
      );
    });
  });
}
