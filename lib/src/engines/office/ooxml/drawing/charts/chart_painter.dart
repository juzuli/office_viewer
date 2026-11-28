import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color, Offset, Rect, Size, TextAlign;

import '../../../model/display_list.dart';
import '../../../model/path_data.dart';
import '../../../model/text_block.dart';
import 'chart_model.dart';

export 'chart_model.dart' show ChartRangeResolver;

/// Paints a [ChartModel] into display-list ops (local coordinates, origin at
/// the chart's top-left). It never reads XML: parsing happened once, in the
/// worker, into the model.
///
/// Unsupported chart types become a titled placeholder frame.
class ChartPainter {
  const ChartPainter();

  static const _axis = Color(0xFF595959);
  static const _grid = Color(0xFFD0D0D0);
  static const _label = Color(0xFF333333);
  static const _seriesColors = [
    Color(0xFF4472C4),
    Color(0xFFED7D31),
    Color(0xFF70AD47),
    Color(0xFFFFC000),
    Color(0xFF5B9BD5),
    Color(0xFFA5A5A5),
  ];

  /// Parses [chartXml] and paints it. Convenience for tests and tools; the
  /// engine parses in the worker and paints the model.
  DisplayList paintCachedChart(
    String chartXml, {
    required Size size,
    String? titleFallback,
    ChartRangeResolver? rangeResolver,
  }) => DisplayList(
    size: size,
    ops: paint(
      ChartModel.parse(
        chartXml,
        rangeResolver: rangeResolver,
        titleFallback: titleFallback,
      ),
      size,
    ),
  );

  /// The ops of [model] in a [size] box.
  List<DisplayOp> paint(ChartModel model, Size size) {
    // No outer frame — PowerPoint charts typically have none unless styled.
    final ops = <DisplayOp>[
      FillRectOp(
        Rect.fromLTWH(0, 0, size.width, size.height),
        const Color(0xFFFFFFFF),
      ),
    ];
    try {
      _paintModel(ops, model, size);
    } catch (_) {
      _text(
        ops,
        model.fallbackTitle ?? 'Chart',
        Rect.fromLTWH(8, size.height / 2 - 8, size.width - 16, 16),
        size: 10,
        color: const Color(0xFF666666),
        align: TextAlign.center,
      );
    }
    return ops;
  }

  void _paintModel(List<DisplayOp> ops, ChartModel model, Size size) {
    final series = model.series;
    final kind = model.kind;
    final title = model.title;
    var top = 10.0;
    if (title != null && title.isNotEmpty) {
      _text(
        ops,
        title,
        Rect.fromLTWH(8, 6, size.width - 16, 18),
        size: 11,
        color: const Color(0xFF222222),
        bold: true,
        align: TextAlign.center,
      );
      top = 28;
    }

    if (series.isEmpty) {
      _text(
        ops,
        model.fallbackTitle ?? 'Chart (no cached values)',
        Rect.fromLTWH(8, size.height / 2 - 8, size.width - 16, 16),
        size: 10,
        color: const Color(0xFF666666),
        align: TextAlign.center,
      );
      return;
    }

    final showLegend = model.showLegend;
    final hasAxisTitles =
        (model.xTitle != null && model.xTitle!.isNotEmpty) ||
        (model.yTitle != null && model.yTitle!.isNotEmpty);
    final legendPos = model.legendPos;
    // Prefer OOXML legendPos; fall back to right when axis titles imply Excel-style layout.
    final legendAtRight =
        showLegend &&
        (legendPos == 'r' ||
            legendPos == 'tr' ||
            (legendPos == null && hasAxisTitles));
    final legendAtTop = showLegend && legendPos == 't';
    final bottomLegendH = showLegend && !legendAtRight && !legendAtTop
        ? 22.0
        : 4.0;
    if (legendAtTop && top < 28) top = 28;
    final yTitleW = (model.yTitle != null && model.yTitle!.isNotEmpty)
        ? 16.0
        : 0.0;
    final xTitleH = (model.xTitle != null && model.xTitle!.isNotEmpty)
        ? 16.0
        : 0.0;

    List<(String, Color)> legendItems() {
      if (kind == ChartKind.pie && series.isNotEmpty) {
        return [
          for (var i = 0; i < series.first.categories.length; i++)
            (
              series.first.categories[i],
              _seriesColors[i % _seriesColors.length],
            ),
        ];
      }
      return [
        for (var i = 0; i < series.length; i++)
          (series[i].name, _seriesColors[i % _seriesColors.length]),
      ];
    }

    final items = legendItems();
    final rightLegendW = legendAtRight
        ? _legendColumnWidth(items).clamp(68.0, 120.0)
        : 0.0;
    final plotLeft = 36.0 + yTitleW;
    final plotW = math.max(
      40.0,
      size.width - plotLeft - (legendAtRight ? rightLegendW + 8 : 16),
    );
    final plotH = math.max(
      40.0,
      size.height - top - bottomLegendH - 22 - xTitleH,
    );
    final plot = Rect.fromLTWH(plotLeft, top, plotW, plotH);

    void legend() {
      if (!showLegend || items.isEmpty) return;
      if (legendAtRight) {
        _paintLegend(
          ops,
          Rect.fromLTWH(plot.right + 8, plot.top, rightLegendW, plot.height),
          items,
          vertical: true,
        );
      } else if (legendAtTop) {
        _paintLegend(
          ops,
          Rect.fromLTWH(8, 6, size.width - 16, 18),
          items,
          alignEnd: true,
        );
      } else {
        _paintLegend(
          ops,
          Rect.fromLTWH(
            8,
            size.height - bottomLegendH - 4,
            size.width - 16,
            bottomLegendH,
          ),
          items,
        );
      }
    }

    switch (kind) {
      case ChartKind.pie:
        _paintPie(ops, plot, series.first.values);
        legend();
      case ChartKind.line:
        _paintAxes(
          ops,
          plot,
          series,
          drawBars: false,
          xTitle: model.xTitle,
          yTitle: model.yTitle,
        );
        _paintLine(ops, plot, series);
        legend();
      case ChartKind.bar:
      case ChartKind.unknown:
        _paintAxes(
          ops,
          plot,
          series,
          drawBars: true,
          xTitle: model.xTitle,
          yTitle: model.yTitle,
        );
        legend();
    }
  }

  static void _text(
    List<DisplayOp> ops,
    String text,
    Rect box, {
    double size = 9,
    Color color = _label,
    bool bold = false,
    TextAlign align = TextAlign.left,
  }) {
    ops.add(
      TextOp(
        TextBlock.simple(
          text,
          sizePt: size,
          bold: bold,
          color: color,
          align: align,
        ),
        box,
      ),
    );
  }

  static void _stroke(
    List<DisplayOp> ops,
    PathData path,
    Color color,
    double width,
  ) => ops.add(PathOp.of(path, PaintSpec(stroke: color, strokeWidth: width)));

  double _niceMax(double maxV) {
    if (maxV <= 0) return 1;
    final exp = (math.log(maxV) / math.ln10).floor();
    final base = math.pow(10, exp).toDouble();
    final n = maxV / base;
    final nice = n <= 1
        ? 1.0
        : n <= 2
        ? 2.0
        : n <= 5
        ? 5.0
        : 10.0;
    return nice * base;
  }

  /// Inclusive Y domain that always includes 0 (Excel-like).
  ({double min, double max}) _valueDomain(List<ChartSeries> series) {
    var minV = 0.0;
    var maxV = 0.0;
    var any = false;
    for (final s in series) {
      for (final v in s.values) {
        if (v.isNaN) continue;
        if (!any) {
          minV = maxV = v;
          any = true;
        } else {
          if (v < minV) minV = v;
          if (v > maxV) maxV = v;
        }
      }
    }
    if (!any) return (min: 0, max: 1);
    if (minV > 0) minV = 0;
    if (maxV < 0) maxV = 0;
    final niceMax = maxV > 0 ? _niceMax(maxV * 1.05) : 0.0;
    final niceMin = minV < 0 ? -_niceMax((-minV) * 1.05) : 0.0;
    if (niceMin == niceMax) return (min: 0, max: 1);
    return (min: niceMin, max: niceMax);
  }

  double _yForValue(double value, Rect plot, double axisMin, double axisMax) {
    final span = axisMax - axisMin;
    if (span <= 0) return plot.bottom;
    return plot.bottom - ((value - axisMin) / span) * plot.height;
  }

  void _paintAxes(
    List<DisplayOp> ops,
    Rect plot,
    List<ChartSeries> series, {
    required bool drawBars,
    String? xTitle,
    String? yTitle,
  }) {
    final domain = _valueDomain(series);
    final axisMin = domain.min;
    final axisMax = domain.max;
    final cats = series
        .map((s) => math.max(s.categories.length, s.values.length))
        .fold<int>(series.first.values.length, math.max);
    final catLabels = series.first.categories.isNotEmpty
        ? series.first.categories
        : [for (var i = 0; i < cats; i++) '${i + 1}'];

    // Horizontal gridlines + Y tick labels.
    const ticks = 4;
    final tickLabelRight = plot.left - 4;
    for (var t = 0; t <= ticks; t++) {
      final frac = t / ticks;
      final value = axisMin + (axisMax - axisMin) * frac;
      final y = _yForValue(value, plot, axisMin, axisMax);
      final isBaseline = value == 0 || (axisMin >= 0 && t == 0);
      _stroke(
        ops,
        PathData.line(plot.left, y, plot.right, y),
        isBaseline ? _axis : _grid,
        isBaseline ? 1.0 : 0.6,
      );
      final label = value == value.roundToDouble()
          ? value.round().toString()
          : value.toStringAsFixed(1);
      _text(
        ops,
        label,
        Rect.fromLTWH(tickLabelRight - 28, y - 7, 28, 14),
        align: TextAlign.right,
      );
    }

    // Axis lines only (left + bottom), matching default chart styling.
    _stroke(
      ops,
      (PathBuilder()
            ..moveTo(plot.left, plot.top)
            ..lineTo(plot.left, plot.bottom)
            ..lineTo(plot.right, plot.bottom))
          .build(),
      _axis,
      1.25,
    );

    if (drawBars) _paintClusteredBars(ops, plot, series, axisMin, axisMax);

    // Category labels under axis.
    final groupW = plot.width / cats;
    for (var i = 0; i < cats && i < catLabels.length; i++) {
      _text(
        ops,
        catLabels[i],
        Rect.fromLTWH(plot.left + i * groupW, plot.bottom + 2, groupW, 14),
        align: TextAlign.center,
      );
    }

    if (xTitle != null && xTitle.isNotEmpty) {
      _text(
        ops,
        xTitle,
        Rect.fromLTWH(plot.left, plot.bottom + 16, plot.width, 14),
        align: TextAlign.center,
      );
    }

    if (yTitle != null && yTitle.isNotEmpty) {
      // Rotate -90° so the value-axis title reads bottom→top along the left.
      final anchorX = (plot.left - 34).clamp(10.0, plot.left - 12);
      final anchorY = plot.center.dy;
      final box = Rect.fromLTWH(
        anchorX - plot.height / 2,
        anchorY - 7,
        plot.height,
        14,
      );
      ops.add(
        GroupOp(
          transform: _rotationAbout(anchorX, anchorY, -math.pi / 2),
          bounds: Rect.fromCenter(
            center: Offset(anchorX, anchorY),
            width: 14,
            height: plot.height,
          ),
          children: [
            TextOp(
              TextBlock.simple(
                yTitle,
                sizePt: 9,
                color: _label,
                align: TextAlign.center,
              ),
              box,
            ),
          ],
        ),
      );
    }
  }

  /// Column-major 4×4 matrix: translate to [cx,cy], rotate [radians], translate back.
  static Float64List _rotationAbout(double cx, double cy, double radians) {
    final c = math.cos(radians);
    final s = math.sin(radians);
    return Float64List.fromList([
      c, s, 0, 0, //
      -s, c, 0, 0, //
      0, 0, 1, 0, //
      cx - c * cx + s * cy, cy - s * cx - c * cy, 0, 1,
    ]);
  }

  void _paintClusteredBars(
    List<DisplayOp> ops,
    Rect plot,
    List<ChartSeries> series,
    double axisMin,
    double axisMax,
  ) {
    final cats = series.map((s) => s.values.length).fold<int>(0, math.max);
    final span = axisMax - axisMin;
    if (cats == 0 || span <= 0) return;
    final groupW = plot.width / cats;
    final barW = groupW * 0.72 / series.length;
    final zeroY = _yForValue(0, plot, axisMin, axisMax);
    for (var i = 0; i < cats; i++) {
      for (var s = 0; s < series.length; s++) {
        if (i >= series[s].values.length) continue;
        final value = series[s].values[i];
        if (value.isNaN) continue;
        final y = _yForValue(value, plot, axisMin, axisMax);
        final top = math.min(y, zeroY);
        final h = (y - zeroY).abs().clamp(0.5, plot.height);
        final r = Rect.fromLTWH(
          plot.left + i * groupW + groupW * 0.14 + s * barW,
          top,
          barW * 0.92,
          h,
        );
        final color = _seriesColors[s % _seriesColors.length];
        // Border via outer fill so outlines survive low-DPI tile rasterization.
        ops.add(FillRectOp(r.inflate(1.1), const Color(0xFF1F4E79)));
        ops.add(FillRectOp(r, color));
        // Data label outside the bar (above positives, below negatives).
        final labelTop = value >= 0
            ? (r.top - 14).clamp(plot.top, plot.bottom - 12)
            : (r.bottom + 1).clamp(plot.top, plot.bottom - 12);
        _text(
          ops,
          value == value.roundToDouble()
              ? value.round().toString()
              : value.toStringAsFixed(1),
          Rect.fromLTWH(r.left - 6, labelTop, r.width + 12, 13),
          bold: true,
          align: TextAlign.center,
        );
      }
    }
  }

  static double _legendColumnWidth(List<(String, Color)> items) {
    var maxChars = 0;
    for (final (name, _) in items) {
      if (name.length > maxChars) maxChars = name.length;
    }
    // Swatch + gap + approximate 9pt glyph width + trailing pad.
    return 10 + 6 + (maxChars * 6.2).clamp(40.0, 96.0) + 6;
  }

  void _swatch(List<DisplayOp> ops, Rect swatch, Color color) {
    ops.add(FillRectOp(swatch, color));
    ops.add(
      PathOp.of(
        PathData.rect(swatch),
        const PaintSpec(stroke: _axis, strokeWidth: 0.6),
      ),
    );
  }

  void _paintLegend(
    List<DisplayOp> ops,
    Rect box,
    List<(String, Color)> items, {
    bool vertical = false,
    bool alignEnd = false,
  }) {
    if (items.isEmpty) return;
    if (vertical) {
      const rowH = 18.0;
      final blockH = items.length * rowH;
      var y = box.top + ((box.height - blockH) / 2).clamp(0.0, box.height);
      for (final (name, color) in items) {
        _swatch(ops, Rect.fromLTWH(box.left, y + 4, 10, 10), color);
        _text(
          ops,
          name,
          Rect.fromLTWH(box.left + 14, y + 1, box.width - 16, 14),
        );
        y += rowH;
      }
      return;
    }
    if (alignEnd) {
      var cursor = box.right;
      for (var i = items.length - 1; i >= 0; i--) {
        final (name, color) = items[i];
        final textW = (name.length * 5.2).clamp(28.0, 90.0);
        cursor -= 10 + 4 + textW;
        _swatch(ops, Rect.fromLTWH(cursor, box.top + 4, 10, 10), color);
        _text(ops, name, Rect.fromLTWH(cursor + 14, box.top + 1, textW, 14));
        cursor -= 12;
      }
      return;
    }
    final slot = box.width / items.length;
    for (var i = 0; i < items.length; i++) {
      final (name, color) = items[i];
      final x = box.left + i * slot + slot / 2 - 40;
      _swatch(ops, Rect.fromLTWH(x, box.top + 5, 10, 10), color);
      _text(ops, name, Rect.fromLTWH(x + 14, box.top + 2, slot - 20, 14));
    }
  }

  void _paintLine(List<DisplayOp> ops, Rect plot, List<ChartSeries> series) {
    final domain = _valueDomain(series);
    final axisMin = domain.min;
    final axisMax = domain.max;
    final span = axisMax - axisMin;
    for (var s = 0; s < series.length; s++) {
      final values = series[s].values;
      if (span <= 0 || values.length < 2) continue;
      final path = PathBuilder();
      var started = false;
      for (var i = 0; i < values.length; i++) {
        final v = values[i];
        if (v.isNaN) {
          started = false;
          continue;
        }
        final x = plot.left + (i / (values.length - 1)) * plot.width;
        final y = _yForValue(v, plot, axisMin, axisMax);
        if (!started) {
          path.moveTo(x, y);
          started = true;
        } else {
          path.lineTo(x, y);
        }
      }
      if (started) {
        _stroke(
          ops,
          path.build(),
          _seriesColors[s % _seriesColors.length],
          1.75,
        );
      }
    }
  }

  void _paintPie(List<DisplayOp> ops, Rect plot, List<double> values) {
    final finite = [
      for (final v in values)
        if (!v.isNaN && v > 0) v,
    ];
    final total = finite.fold<double>(0, (a, b) => a + b);
    if (total <= 0) return;
    final cx = plot.center.dx;
    final cy = plot.center.dy;
    final r = math.min(plot.width, plot.height) / 2;
    var start = -math.pi / 2;
    for (var i = 0; i < finite.length; i++) {
      final sweep = (finite[i] / total) * math.pi * 2;
      final path = PathBuilder()
        ..moveTo(cx, cy)
        ..lineTo(cx + r * math.cos(start), cy + r * math.sin(start))
        ..arc(cx, cy, r, start, sweep)
        ..close();
      final data = path.build();
      ops.add(
        PathOp.of(
          data,
          PaintSpec(
            fill: _seriesColors[i % _seriesColors.length],
            stroke: _axis,
            strokeWidth: 0.75,
          ),
        ),
      );
      start += sweep;
    }
  }
}
