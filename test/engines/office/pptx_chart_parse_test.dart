import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/charts/chart_painter.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';

import 'helpers/display_list_util.dart';

import 'package:office_viewer/src/engines/office/ooxml/opc/package_reader.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_parser.dart';

void main() {
  test('chart slide paints bars, axes labels, and legend', () async {
    final bytes = await File('test/fixtures/office/sample_deck.pptx')
        .readAsBytes();
    final doc = await const PptxParser().parse(PackageReader.open(bytes));
    final chart = doc.slides[4].shapes.whereType<PptxChart>().single;
    final painted = const ChartPainter().paintCachedChart(
      chart.chartXml,
      size: const Size(400, 300),
    );
    final fills = painted.ops.whereType<FillRectOp>().length;
    final strokes = painted.ops
        .whereType<PathOp>()
        .where((o) => o.paint.stroke != null)
        .length;
    final texts = placedTexts(painted).map((t) => t.text).toSet();

    expect(fills, greaterThan(2));
    expect(strokes, greaterThan(5)); // frame + axes + bar outlines + grid
    expect(texts.contains('Q1'), isTrue);
    expect(texts.contains('Product A'), isTrue);
    expect(texts.contains('Product B'), isTrue);
    expect(texts.any((t) => t.contains('no cached')), isFalse);
    // The chart does not enable data labels: none are painted.
    expect(texts.contains('19.2') || texts.contains('26.1'), isFalse);
  });
}
