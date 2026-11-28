import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color, Offset, Rect, Size, TextAlign;

import '../../../model/display_list.dart';
import '../../../model/path_data.dart';
import '../../../model/text_block.dart';
import '../../xlsx/number_format.dart';
import '../../theme/theme.dart';
import 'chart_model.dart';

export 'chart_model.dart' show ChartRangeResolver;

/// Paints a [ChartModel] into display-list ops (local coordinates, origin at
/// the chart's top-left). It never reads XML: parsing happened once, in the
/// worker, into the model.
///
/// Supported: clustered/stacked/percent-stacked columns and horizontal bars,
/// lines, areas, scatter, pie and doughnut, and combinations of those on a
/// shared category axis with an optional secondary value axis. Other chart
/// types fall back to columns.
class ChartPainter {
  const ChartPainter();

  static const _axisLine = Color(0xFF8C8C8C);
  static const _grid = Color(0xFFD9D9D9);
  static const _label = Color(0xFF404040);
  static final List<Color> _defaultAccents = [
    ThemeColorScheme.defaults.accent1,
    ThemeColorScheme.defaults.accent2,
    ThemeColorScheme.defaults.accent3,
    ThemeColorScheme.defaults.accent4,
    ThemeColorScheme.defaults.accent5,
    ThemeColorScheme.defaults.accent6,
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

  /// The default colour of series [i]: the theme accents, then darker and
  /// lighter variants of them.
  static Color defaultColor(List<Color> accents, int i) {
    final list = accents.isEmpty ? _defaultAccents : accents;
    final base = list[i % list.length];
    final cycle = i ~/ list.length;
    if (cycle == 0) return base;
    final f = cycle.isOdd ? 0.7 : 1.35;
    return chartHsl(base, lumMod: f.clamp(0.0, 1.0), lumOff: f > 1 ? 0.25 : 0);
  }

  /// The ops of [model] in a [size] box.
  List<DisplayOp> paint(ChartModel model, Size size) {
    final bg = model.background ?? const Color(0xFFFFFFFF);
    final ops = <DisplayOp>[
      if (bg.a > 0)
        FillRectOp(Rect.fromLTWH(0, 0, size.width, size.height), bg),
    ];
    try {
      _Run(model, size, ops).paint();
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
}

// --- drawing helpers ---------------------------------------------------------

void _text(
  List<DisplayOp> ops,
  String text,
  Rect box, {
  double size = 9,
  Color color = ChartPainter._label,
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

void _stroke(List<DisplayOp> ops, PathData path, Color color, double width) =>
    ops.add(PathOp.of(path, PaintSpec(stroke: color, strokeWidth: width)));

/// Column-major 4x4 matrix: rotate [radians] about ([cx], [cy]).
Float64List _rotationAbout(double cx, double cy, double radians) {
  final c = math.cos(radians);
  final s = math.sin(radians);
  return Float64List.fromList([
    c, s, 0, 0, //
    -s, c, 0, 0, //
    0, 0, 1, 0, //
    cx - c * cx + s * cy, cy - s * cx - c * cy, 0, 1,
  ]);
}

double _textW(String s, double fs, {bool bold = false}) =>
    s.length * fs * (bold ? 0.6 : 0.55);

/// A value axis scale: [min]..[max] in steps of [step].
class _Scale {
  _Scale(this.min, this.max, this.step);
  final double min;
  final double max;
  final double step;

  double get span => max - min;

  List<double> get ticks {
    final out = <double>[];
    if (step <= 0 || span <= 0) return [min, max];
    final n = ((max - min) / step).round();
    for (var i = 0; i <= n && i < 200; i++) {
      out.add(min + i * step);
    }
    return out;
  }

  double frac(double v) => span <= 0 ? 0 : ((v - min) / span);
}

double _niceStep(double raw) {
  if (raw <= 0 || raw.isNaN || raw.isInfinite) return 1;
  final exp = (math.log(raw) / math.ln10).floor();
  final base = math.pow(10, exp).toDouble();
  final n = raw / base;
  final nice = n <= 1
      ? 1.0
      : n <= 2
      ? 2.0
      : n <= 5
      ? 5.0
      : 10.0;
  return nice * base;
}

/// One paint of one chart: layout state plus the drawing methods.
class _Run {
  _Run(this.model, this.size, this.ops)
    : fs = (model.fontSizePt ?? 9).clamp(7.0, 14.0).toDouble(),
      groups = model.groups.isEmpty
          ? [ChartGroup(kind: _synthKind(model.kind))]
          : model.groups;

  final ChartModel model;
  final Size size;
  final List<DisplayOp> ops;
  final double fs;
  final List<ChartGroup> groups;

  static ChartKind _synthKind(ChartKind k) =>
      k == ChartKind.unknown ? ChartKind.bar : k;

  List<ChartSeries> get series => model.series;

  ChartGroup groupOf(ChartSeries s) =>
      groups[s.group.clamp(0, groups.length - 1)];

  Color colorOf(int index, ChartSeries s) =>
      s.color ?? ChartPainter.defaultColor(model.accents, index);

  bool get isPie =>
      groups.first.kind == ChartKind.pie ||
      groups.first.kind == ChartKind.doughnut;

  // --- top level ------------------------------------------------------------

  void paint() {
    var top = 8.0;
    final title = model.title;
    if (title != null && title.isNotEmpty) {
      _text(
        ops,
        title,
        Rect.fromLTWH(8, 6, size.width - 16, fs + 8),
        size: fs + 4,
        color: const Color(0xFF262626),
        bold: true,
        align: TextAlign.center,
      );
      top = fs + 18;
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

    // Legend: reserve its band, then lay the plot into what is left.
    final items = _legendItems();
    final pos = _legendPosition();
    var area = Rect.fromLTRB(4, top, size.width - 4, size.height - 4);
    if (model.showLegend && items.isNotEmpty) {
      switch (pos) {
        case 'r':
          final w = _legendWidth(items);
          _legendColumn(
            Rect.fromLTWH(area.right - w, area.top, w, area.height),
            items,
          );
          area = Rect.fromLTRB(
            area.left,
            area.top,
            area.right - w - 4,
            area.bottom,
          );
        case 'l':
          final w = _legendWidth(items);
          _legendColumn(
            Rect.fromLTWH(area.left, area.top, w, area.height),
            items,
          );
          area = Rect.fromLTRB(
            area.left + w + 4,
            area.top,
            area.right,
            area.bottom,
          );
        case 't':
          _legendRow(Rect.fromLTWH(area.left, area.top, area.width, 20), items);
          area = Rect.fromLTRB(
            area.left,
            area.top + 22,
            area.right,
            area.bottom,
          );
        default:
          _legendRow(
            Rect.fromLTWH(area.left, area.bottom - 20, area.width, 20),
            items,
          );
          area = Rect.fromLTRB(
            area.left,
            area.top,
            area.right,
            area.bottom - 22,
          );
      }
    }
    if (isPie) {
      _pie(area);
    } else {
      _cartesian(area);
    }
  }

  String _legendPosition() {
    final p = model.legendPos;
    // Axis titles imply an Excel-style right legend when the file is silent.
    final hasTitles =
        (model.xTitle?.isNotEmpty ?? false) ||
        (model.yTitle?.isNotEmpty ?? false);
    if (p == null) return hasTitles ? 'r' : 'b';
    return switch (p) {
      'tr' => 'r',
      'r' || 'l' || 't' || 'b' => p,
      _ => 'b',
    };
  }

  // --- legend ---------------------------------------------------------------

  List<_LegendItem> _legendItems() {
    if (isPie && series.isNotEmpty) {
      final s = series.first;
      final n = math.max(s.categories.length, s.values.length);
      return [
        for (var i = 0; i < n; i++)
          _LegendItem(
            i < s.categories.length ? s.categories[i] : '${i + 1}',
            s.pointColors[i] ?? ChartPainter.defaultColor(model.accents, i),
            _LegendShape.box,
          ),
      ];
    }
    return [
      for (var i = 0; i < series.length; i++)
        _LegendItem(series[i].name, colorOf(i, series[i]), switch (groupOf(
          series[i],
        ).kind) {
          ChartKind.line || ChartKind.scatter => _LegendShape.line,
          _ => _LegendShape.box,
        }),
    ];
  }

  double _legendWidth(List<_LegendItem> items) {
    var w = 0.0;
    for (final i in items) {
      w = math.max(w, _textW(i.name, fs));
    }
    return (w + 28).clamp(64.0, math.max(64.0, size.width * 0.35));
  }

  void _swatch(Rect r, _LegendItem item) {
    if (item.shape == _LegendShape.line) {
      _stroke(
        ops,
        PathData.line(r.left, r.center.dy, r.right, r.center.dy),
        item.color,
        2,
      );
    } else {
      ops.add(FillRectOp(r, item.color));
    }
  }

  void _legendColumn(Rect box, List<_LegendItem> items) {
    final rowH = fs + 8;
    final blockH = items.length * rowH;
    var y = box.top + math.max(0.0, (box.height - blockH) / 2);
    for (final item in items) {
      if (y + rowH > box.bottom + 1) break;
      _swatch(Rect.fromLTWH(box.left + 2, y + rowH / 2 - 4, 12, 8), item);
      _text(
        ops,
        item.name,
        Rect.fromLTWH(box.left + 18, y + 2, box.width - 20, fs + 5),
        size: fs,
      );
      y += rowH;
    }
  }

  void _legendRow(Rect box, List<_LegendItem> items) {
    // Entries side by side, centred; each slot as wide as its text.
    final widths = [for (final i in items) 18 + _textW(i.name, fs) + 12];
    var total = widths.fold<double>(0, (a, b) => a + b);
    var scale = 1.0;
    if (total > box.width) scale = box.width / total;
    total *= scale;
    var x = box.left + (box.width - total) / 2;
    for (var i = 0; i < items.length; i++) {
      final w = widths[i] * scale;
      _swatch(Rect.fromLTWH(x, box.center.dy - 4, 12, 8), items[i]);
      _text(
        ops,
        items[i].name,
        Rect.fromLTWH(x + 16, box.top + 2, w - 16, fs + 5),
        size: fs,
      );
      x += w;
    }
  }

  // --- value formatting -----------------------------------------------------

  String _fmt(double v, String? code) => NumberFormat.format(
    value: v,
    formatCode: code ?? 'General',
    date1904: false,
  ).text;

  /// The label format of a value axis.
  String? _axisFormat(ChartAxis? axis, List<ChartSeries> of, bool percent) {
    if (axis != null && !axis.sourceLinked && axis.numFmt != null) {
      return axis.numFmt;
    }
    if (percent && (axis == null || axis.numFmt == null)) return '0%';
    if (axis?.numFmt != null && !(axis?.sourceLinked ?? true)) {
      return axis!.numFmt;
    }
    for (final s in of) {
      if (s.numFmt != null) return s.numFmt;
    }
    return axis?.numFmt;
  }

  // --- scale ----------------------------------------------------------------

  _Scale _scaleFor(
    double lo,
    double hi,
    ChartAxis? axis,
    double extent, {
    bool zeroBased = true,
  }) {
    var minV = lo, maxV = hi;
    if (!minV.isFinite || !maxV.isFinite) {
      minV = 0;
      maxV = 1;
    }
    final fixedMin = axis?.min, fixedMax = axis?.max;
    if (fixedMin != null && fixedMax != null && fixedMax > fixedMin) {
      final step = axis?.majorUnit ?? _niceStep((fixedMax - fixedMin) / 5);
      return _Scale(fixedMin, fixedMax, step);
    }
    // Excel includes zero unless the data sits in the top sixth of its range.
    if (zeroBased && minV > 0 && (maxV - minV) / maxV > 1 / 6) minV = 0;
    if (zeroBased && maxV < 0 && (minV - maxV) / minV > 1 / 6) maxV = 0;
    if (maxV == minV) {
      maxV = minV == 0 ? 1 : minV + minV.abs() * 0.1;
      if (minV > 0) minV = 0;
    }
    final intervals = (extent / 36).round().clamp(3, 10);
    final step = axis?.majorUnit ?? _niceStep((maxV - minV) / intervals);
    // Headroom: 5% of the range above the data, rounded to the step.
    var mx = maxV > 0 ? maxV + (maxV - minV) * 0.05 : maxV;
    var mn = minV < 0 ? minV - (maxV - minV) * 0.05 : minV;
    mx = (mx / step).ceil() * step;
    mn = (mn / step).floor() * step;
    if (mx <= mn) mx = mn + step;
    return _Scale(fixedMin ?? mn, fixedMax ?? mx, step);
  }

  // --- cartesian charts -----------------------------------------------------

  void _cartesian(Rect area) {
    final scatter = groups.first.kind == ChartKind.scatter;
    final horizontal = groups.any(
      (g) => g.kind == ChartKind.bar && g.horizontal,
    );
    final hasBars = groups.any((g) => g.kind == ChartKind.bar);
    final hasSecondary = groups.any((g) => g.secondary) && !scatter;
    final catAxis = model.catAxis;
    final valAxis = model.valAxis;

    // Categories.
    var nCats = 0;
    List<String> catLabels = const [];
    if (!scatter) {
      for (final s in series) {
        nCats = math.max(nCats, math.max(s.categories.length, s.values.length));
        if (catLabels.isEmpty && s.categories.isNotEmpty) {
          catLabels = s.categories;
        }
      }
      if (nCats == 0) return;
    }
    // Lines and areas sit on the tick marks (areas) or slot centres (lines)
    // according to the value axis' `crossBetween`; any bar forces slots.
    final cross = valAxis?.crossBetween;
    final between =
        hasBars ||
        scatter ||
        cross == 'between' ||
        (cross == null && !groups.any((g) => g.kind == ChartKind.area));

    // Data domains.
    final prim = _Domain(this, secondary: false);
    final sec = _Domain(this, secondary: true);
    final percent = groups.any(
      (g) => !g.secondary && g.grouping == ChartGrouping.percentStacked,
    );
    final xs = <double>[];
    if (scatter) {
      for (final s in series) {
        xs.addAll(
          s.xValues ?? [for (var i = 0; i < s.values.length; i++) i + 1.0],
        );
      }
    }

    // Margins.
    final valFmt = _axisFormat(valAxis, [
      for (final s in series)
        if (!groupOf(s).secondary) s,
    ], percent);
    final secFmt = _axisFormat(
      model.valAxis2,
      [
        for (final s in series)
          if (groupOf(s).secondary) s,
      ],
      groups.any(
        (g) => g.secondary && g.grouping == ChartGrouping.percentStacked,
      ),
    );
    final valDeleted = valAxis?.deleted ?? false;
    final catDeleted = catAxis?.deleted ?? false;
    final xTitle = model.xTitle;
    final yTitle = model.yTitle;
    final y2Title = model.valAxis2?.title;

    // Provisional extents for tick counts, refined below.
    final provW = math.max(40.0, area.width - 60);
    final provH = math.max(40.0, area.height - 40);
    final catMargin = catDeleted ? 4.0 : fs + 8;
    final primScale0 = scatter
        ? _scaleFor(
            prim.min(series, groups),
            prim.max(series, groups),
            valAxis,
            provH,
          )
        : _scaleFor(
            prim.min(series, groups),
            prim.max(series, groups),
            valAxis,
            horizontal ? provW : provH,
          );
    final secScale0 = hasSecondary
        ? _scaleFor(
            sec.min(series, groups),
            sec.max(series, groups),
            model.valAxis2,
            provH,
          )
        : null;

    final primLabels = [for (final t in primScale0.ticks) _fmt(t, valFmt)];
    final secLabels = secScale0 == null
        ? const <String>[]
        : [for (final t in secScale0.ticks) _fmt(t, secFmt)];
    var valLabelW = 0.0;
    for (final l in primLabels) {
      valLabelW = math.max(valLabelW, _textW(l, fs));
    }
    var secLabelW = 0.0;
    for (final l in secLabels) {
      secLabelW = math.max(secLabelW, _textW(l, fs));
    }
    var catLabelW = 0.0;
    if (!scatter) {
      for (final l in catLabels) {
        catLabelW = math.max(catLabelW, _textW(l, fs));
      }
    }

    double left = 6, right = 12, bottom = 4, topPad = 6;
    if (horizontal) {
      // Category axis on the left, value axis along the bottom.
      if (!catDeleted) left += math.min(catLabelW, area.width * 0.3) + 6;
      if (xTitle != null && xTitle.isNotEmpty) left += fs + 8;
      if (!valDeleted) bottom += fs + 8;
      if (yTitle != null && yTitle.isNotEmpty) bottom += fs + 8;
    } else {
      if (!valDeleted) left += valLabelW + 6;
      if (yTitle != null && yTitle.isNotEmpty) left += fs + 8;
      if (!catDeleted || scatter) bottom += scatter ? fs + 8 : catMargin;
      if (xTitle != null && xTitle.isNotEmpty) bottom += fs + 8;
      if (hasSecondary) {
        right += secLabelW + 6;
        if (y2Title != null && y2Title.isNotEmpty) right += fs + 8;
      }
    }
    // Room for the half-label that spills over the first/last tick.
    topPad += fs / 2;
    final plot = Rect.fromLTRB(
      area.left + left,
      area.top + topPad,
      math.max(area.left + left + 40, area.right - right),
      math.max(area.top + topPad + 40, area.bottom - bottom),
    );

    // Final scales for the real plot size.
    final primScale = _scaleFor(
      prim.min(series, groups),
      prim.max(series, groups),
      scatter ? valAxis : valAxis,
      horizontal ? plot.width : plot.height,
    );
    final secScale = hasSecondary
        ? _scaleFor(
            sec.min(series, groups),
            sec.max(series, groups),
            model.valAxis2,
            plot.height,
          )
        : null;
    _Scale? xScale;
    if (scatter) {
      xScale = _scaleFor(
        xs.isEmpty ? 0 : xs.reduce(math.min),
        xs.isEmpty ? 1 : xs.reduce(math.max),
        model.xAxis,
        plot.width,
        zeroBased: false,
      );
    }

    final frame = _Frame(
      plot: plot,
      horizontal: horizontal,
      slots: scatter
          ? 1
          : between
          ? nCats
          : math.max(1, nCats - 1),
      reversed: catAxis?.reversed ?? false,
    );

    // Gridlines, axes.
    final majorGrid = valAxis?.majorGrid ?? (model.valAxis == null);
    _gridAndAxes(
      frame,
      primScale,
      secScale,
      xScale,
      majorGrid: majorGrid,
      valFmt: valFmt,
      secFmt: secFmt,
      xFmt: _axisFormat(model.xAxis, series, false),
      catLabels: catLabels,
      nCats: nCats,
      between: between,
      scatter: scatter,
      valDeleted: valDeleted,
      catDeleted: catDeleted,
    );

    // Series, in Excel's z-order: areas, bars, lines, scatter.
    final order = [
      ChartKind.area,
      ChartKind.bar,
      ChartKind.line,
      ChartKind.scatter,
    ];
    final labelJobs = <void Function()>[];
    for (final kind in order) {
      for (var gi = 0; gi < groups.length; gi++) {
        final g = groups[gi];
        if (g.kind != kind) continue;
        final members = [
          for (var i = 0; i < series.length; i++)
            if (series[i].group == gi || (model.groups.isEmpty && gi == 0)) i,
        ];
        if (members.isEmpty) continue;
        final scale = g.secondary ? secScale ?? primScale : primScale;
        switch (kind) {
          case ChartKind.bar:
            _bars(frame, g, members, scale, labelJobs);
          case ChartKind.line:
            _lines(frame, g, members, scale, between, labelJobs);
          case ChartKind.area:
            _areas(frame, g, members, scale, between);
          case ChartKind.scatter:
            _scatter(frame, g, members, scale, xScale!, labelJobs);
          default:
            break;
        }
      }
    }
    for (final job in labelJobs) {
      job();
    }

    // Axis titles.
    if (xTitle != null && xTitle.isNotEmpty) {
      if (horizontal) {
        _rotated(xTitle, area.left + 4 + fs / 2, plot.center.dy, plot.height);
      } else {
        _text(
          ops,
          xTitle,
          Rect.fromLTWH(plot.left, area.bottom - fs - 6, plot.width, fs + 5),
          size: fs,
          align: TextAlign.center,
        );
      }
    }
    if (yTitle != null && yTitle.isNotEmpty) {
      if (horizontal) {
        _text(
          ops,
          yTitle,
          Rect.fromLTWH(plot.left, area.bottom - fs - 6, plot.width, fs + 5),
          size: fs,
          align: TextAlign.center,
        );
      } else {
        _rotated(yTitle, area.left + 4 + fs / 2, plot.center.dy, plot.height);
      }
    }
    if (y2Title != null && y2Title.isNotEmpty && hasSecondary && !horizontal) {
      _rotated(y2Title, area.right - 4 - fs / 2, plot.center.dy, plot.height);
    }
  }

  void _rotated(String text, double cx, double cy, double length) {
    final box = Rect.fromLTWH(
      cx - length / 2,
      cy - (fs + 5) / 2,
      length,
      fs + 5,
    );
    ops.add(
      GroupOp(
        transform: _rotationAbout(cx, cy, -math.pi / 2),
        bounds: Rect.fromCenter(
          center: Offset(cx, cy),
          width: fs + 5,
          height: length,
        ),
        children: [
          TextOp(
            TextBlock.simple(
              text,
              sizePt: fs,
              color: ChartPainter._label,
              align: TextAlign.center,
            ),
            box,
          ),
        ],
      ),
    );
  }

  void _gridAndAxes(
    _Frame f,
    _Scale prim,
    _Scale? sec,
    _Scale? xScale, {
    required bool majorGrid,
    required String? valFmt,
    required String? secFmt,
    required String? xFmt,
    required List<String> catLabels,
    required int nCats,
    required bool between,
    required bool scatter,
    required bool valDeleted,
    required bool catDeleted,
  }) {
    final plot = f.plot;
    // Value gridlines and labels.
    for (final t in prim.ticks) {
      final p = f.valPx(prim.frac(t));
      if (majorGrid) {
        _stroke(
          ops,
          f.horizontal
              ? PathData.line(p, plot.top, p, plot.bottom)
              : PathData.line(plot.left, p, plot.right, p),
          ChartPainter._grid,
          0.75,
        );
      }
      if (valDeleted) continue;
      final label = _fmt(t, valFmt);
      if (f.horizontal) {
        _text(
          ops,
          label,
          Rect.fromLTWH(p - 30, plot.bottom + 3, 60, fs + 5),
          size: fs,
          align: TextAlign.center,
        );
      } else {
        _text(
          ops,
          label,
          Rect.fromLTWH(plot.left - 6 - 60, p - (fs + 5) / 2, 60, fs + 5),
          size: fs,
          align: TextAlign.right,
        );
      }
    }
    if (sec != null && !f.horizontal) {
      for (final t in sec.ticks) {
        final p = f.valPx(sec.frac(t));
        _text(
          ops,
          _fmt(t, secFmt),
          Rect.fromLTWH(plot.right + 6, p - (fs + 5) / 2, 60, fs + 5),
          size: fs,
        );
      }
    }

    if (scatter && xScale != null) {
      for (final t in xScale.ticks) {
        final x = plot.left + xScale.frac(t) * plot.width;
        _text(
          ops,
          _fmt(t, xFmt),
          Rect.fromLTWH(x - 30, plot.bottom + 3, 60, fs + 5),
          size: fs,
          align: TextAlign.center,
        );
      }
      // The Y axis line.
      final y0 = plot.left;
      _stroke(
        ops,
        PathData.line(y0, plot.top, y0, plot.bottom),
        ChartPainter._axisLine,
        1,
      );
    }

    // Category axis line at the value baseline.
    final base = prim.min <= 0 && prim.max >= 0 ? prim.frac(0) : 0.0;
    final basePx = f.valPx(base);
    if (!catDeleted || scatter) {
      _stroke(
        ops,
        f.horizontal
            ? PathData.line(basePx, plot.top, basePx, plot.bottom)
            : PathData.line(plot.left, basePx, plot.right, basePx),
        ChartPainter._axisLine,
        1,
      );
    }
    if (scatter || catDeleted) return;

    // Category labels, thinned when they would overlap.
    final slotPx = (f.horizontal ? plot.height : plot.width) / f.slots;
    var maxW = 0.0;
    for (final l in catLabels) {
      maxW = math.max(maxW, _textW(l, fs));
    }
    final stride = f.horizontal
        ? math.max(1, ((fs + 6) / slotPx).ceil())
        : math.max(1, ((maxW + 4) / slotPx).ceil());
    for (var i = 0; i < nCats; i += stride) {
      final label = i < catLabels.length ? catLabels[i] : '${i + 1}';
      final c = f.catPx(between ? i + 0.5 : i.toDouble());
      if (f.horizontal) {
        _text(
          ops,
          label,
          Rect.fromLTWH(plot.left - 6 - 120, c - (fs + 5) / 2, 120, fs + 5),
          size: fs,
          align: TextAlign.right,
        );
      } else {
        final w = math.max(slotPx * stride, maxW + 4);
        _text(
          ops,
          label,
          Rect.fromLTWH(c - w / 2, plot.bottom + 3, w, fs + 5),
          size: fs,
          align: TextAlign.center,
        );
      }
    }
  }

  // --- series ---------------------------------------------------------------

  /// Cumulative offsets for stacked groups: `base[member][category]`.
  ({List<List<double>> from, List<List<double>> to}) _stack(
    ChartGroup g,
    List<int> members,
    int nCats,
  ) {
    final from = [for (final _ in members) List<double>.filled(nCats, 0)];
    final to = [for (final _ in members) List<double>.filled(nCats, 0)];
    final percent = g.grouping == ChartGrouping.percentStacked;
    for (var c = 0; c < nCats; c++) {
      var pos = 0.0, neg = 0.0, total = 0.0;
      if (percent) {
        for (final m in members) {
          final v = c < series[m].values.length
              ? series[m].values[c]
              : double.nan;
          if (!v.isNaN) total += v.abs();
        }
      }
      for (var j = 0; j < members.length; j++) {
        var v = c < series[members[j]].values.length
            ? series[members[j]].values[c]
            : double.nan;
        if (v.isNaN) v = 0;
        if (percent) v = total == 0 ? 0 : v / total;
        if (v >= 0) {
          from[j][c] = pos;
          pos += v;
          to[j][c] = pos;
        } else {
          from[j][c] = neg;
          neg += v;
          to[j][c] = neg;
        }
      }
    }
    return (from: from, to: to);
  }

  int get _nCats {
    var n = 0;
    for (final s in series) {
      n = math.max(n, math.max(s.categories.length, s.values.length));
    }
    return n;
  }

  ChartLabels? _labelsOf(ChartSeries s, ChartGroup g) => s.labels ?? g.labels;

  void _bars(
    _Frame f,
    ChartGroup g,
    List<int> members,
    _Scale scale,
    List<void Function()> labelJobs,
  ) {
    final n = _nCats;
    final stacked =
        g.grouping == ChartGrouping.stacked ||
        g.grouping == ChartGrouping.percentStacked;
    final gap = g.gapWidth / 100;
    final ov = (g.overlap / 100).clamp(-1.0, 1.0);
    final k = members.length;
    final baseV = scale.min <= 0 && scale.max >= 0 ? 0.0 : scale.min;
    final st = stacked ? _stack(g, members, n) : null;
    final barW = stacked ? 1 / (1 + gap) : 1 / (1 + (k - 1) * (1 - ov) + gap);
    final groupW = stacked ? barW : barW * (1 + (k - 1) * (1 - ov));
    final start = (1 - groupW) / 2;
    final vary = g.varyColors && k == 1;
    for (var j = 0; j < k; j++) {
      final si = members[j];
      final s = series[si];
      for (var c = 0; c < n && c < s.values.length; c++) {
        final v = s.values[c];
        if (v.isNaN) continue;
        double v0, v1;
        if (stacked) {
          v0 = st!.from[j][c];
          v1 = st.to[j][c];
        } else {
          v0 = baseV;
          v1 = v;
        }
        final c0 = c + start + (stacked ? 0 : j * barW * (1 - ov));
        final r = Rect.fromPoints(
          f.pt(c0, scale.frac(v0)),
          f.pt(c0 + barW, scale.frac(v1)),
        );
        final color =
            s.pointColors[c] ??
            (vary
                ? ChartPainter.defaultColor(model.accents, c)
                : colorOf(si, s));
        if (color.a > 0 && r.width >= 0 && r.height >= 0) {
          ops.add(
            FillRectOp(
              Rect.fromLTRB(
                r.left,
                r.top,
                math.max(r.right, r.left + 0.5),
                math.max(r.bottom, r.top + 0.5),
              ),
              color,
            ),
          );
        }
        final labels = _labelsOf(s, g);
        if (labels != null && labels.any) {
          final text = _labelText(labels, s, c, v);
          final pos = labels.position ?? (stacked ? 'ctr' : 'outEnd');
          labelJobs.add(() => _barLabel(f, r, text, pos, v < 0));
        }
      }
    }
  }

  void _barLabel(_Frame f, Rect bar, String text, String pos, bool negative) {
    final w = _textW(text, fs) + 6;
    final h = fs + 5;
    final Rect box;
    if (f.horizontal) {
      final cy = bar.center.dy - h / 2;
      box = switch (pos) {
        'ctr' => Rect.fromLTWH(bar.center.dx - w / 2, cy, w, h),
        'inEnd' =>
          negative
              ? Rect.fromLTWH(bar.left + 2, cy, w, h)
              : Rect.fromLTWH(bar.right - w - 2, cy, w, h),
        'inBase' =>
          negative
              ? Rect.fromLTWH(bar.right - w - 2, cy, w, h)
              : Rect.fromLTWH(bar.left + 2, cy, w, h),
        _ =>
          negative
              ? Rect.fromLTWH(bar.left - w - 2, cy, w, h)
              : Rect.fromLTWH(bar.right + 2, cy, w, h),
      };
    } else {
      final cx = bar.center.dx - w / 2;
      box = switch (pos) {
        'ctr' => Rect.fromLTWH(cx, bar.center.dy - h / 2, w, h),
        'inEnd' =>
          negative
              ? Rect.fromLTWH(cx, bar.bottom - h - 1, w, h)
              : Rect.fromLTWH(cx, bar.top + 1, w, h),
        'inBase' =>
          negative
              ? Rect.fromLTWH(cx, bar.top + 1, w, h)
              : Rect.fromLTWH(cx, bar.bottom - h - 1, w, h),
        _ =>
          negative
              ? Rect.fromLTWH(cx, bar.bottom + 1, w, h)
              : Rect.fromLTWH(cx, bar.top - h - 1, w, h),
      };
    }
    _text(ops, text, box, size: fs, align: TextAlign.center);
  }

  String _labelText(
    ChartLabels l,
    ChartSeries s,
    int i,
    double v, {
    double? pct,
  }) {
    final parts = <String>[];
    if (l.showSeries) parts.add(s.name);
    if (l.showCategory) {
      parts.add(i < s.categories.length ? s.categories[i] : '${i + 1}');
    }
    if (l.showValue) parts.add(_fmt(v, l.numFmt ?? s.numFmt));
    if (l.showPercent && pct != null) {
      parts.add(
        _fmt(
          pct,
          l.numFmt != null && l.numFmt!.contains('%') ? l.numFmt : '0%',
        ),
      );
    }
    return parts.join(', ');
  }

  void _marker(Offset p, ChartMarker m, double size, Color color) {
    final r = math.max(2.0, size / 2);
    switch (m) {
      case ChartMarker.none:
        return;
      case ChartMarker.square:
        ops.add(
          FillRectOp(
            Rect.fromCenter(center: p, width: r * 2, height: r * 2),
            color,
          ),
        );
      case ChartMarker.diamond:
        ops.add(
          PathOp.of(
            (PathBuilder()
                  ..moveTo(p.dx, p.dy - r * 1.2)
                  ..lineTo(p.dx + r * 1.2, p.dy)
                  ..lineTo(p.dx, p.dy + r * 1.2)
                  ..lineTo(p.dx - r * 1.2, p.dy)
                  ..close())
                .build(),
            PaintSpec(fill: color),
          ),
        );
      case ChartMarker.triangle:
        ops.add(
          PathOp.of(
            (PathBuilder()
                  ..moveTo(p.dx, p.dy - r * 1.2)
                  ..lineTo(p.dx + r * 1.1, p.dy + r)
                  ..lineTo(p.dx - r * 1.1, p.dy + r)
                  ..close())
                .build(),
            PaintSpec(fill: color),
          ),
        );
      case ChartMarker.cross:
        _stroke(ops, PathData.line(p.dx - r, p.dy, p.dx + r, p.dy), color, 1.2);
        _stroke(ops, PathData.line(p.dx, p.dy - r, p.dx, p.dy + r), color, 1.2);
      case ChartMarker.x:
        _stroke(
          ops,
          PathData.line(p.dx - r, p.dy - r, p.dx + r, p.dy + r),
          color,
          1.2,
        );
        _stroke(
          ops,
          PathData.line(p.dx - r, p.dy + r, p.dx + r, p.dy - r),
          color,
          1.2,
        );
      case ChartMarker.auto:
      case ChartMarker.circle:
        ops.add(
          PathOp.of(
            PathData.oval(Rect.fromCircle(center: p, radius: r)),
            PaintSpec(fill: color),
          ),
        );
    }
  }

  /// A polyline or, when [smooth], a Catmull-Rom curve through [pts].
  PathData _curve(List<Offset> pts, bool smooth) {
    final b = PathBuilder()..moveTo(pts.first.dx, pts.first.dy);
    if (!smooth || pts.length < 3) {
      for (final p in pts.skip(1)) {
        b.lineTo(p.dx, p.dy);
      }
      return b.build();
    }
    for (var i = 0; i < pts.length - 1; i++) {
      final p0 = i == 0 ? pts[i] : pts[i - 1];
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p3 = i + 2 < pts.length ? pts[i + 2] : p2;
      b.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        p1.dy + (p2.dy - p0.dy) / 6,
        p2.dx - (p3.dx - p1.dx) / 6,
        p2.dy - (p3.dy - p1.dy) / 6,
        p2.dx,
        p2.dy,
      );
    }
    return b.build();
  }

  void _lines(
    _Frame f,
    ChartGroup g,
    List<int> members,
    _Scale scale,
    bool between,
    List<void Function()> labelJobs,
  ) {
    final n = _nCats;
    final stacked =
        g.grouping == ChartGrouping.stacked ||
        g.grouping == ChartGrouping.percentStacked;
    final st = stacked ? _stack(g, members, n) : null;
    for (var j = 0; j < members.length; j++) {
      final si = members[j];
      final s = series[si];
      final color = colorOf(si, s);
      // Runs of consecutive points (a gap splits the line).
      final runs = <List<Offset>>[];
      var cur = <Offset>[];
      final labelled = <(Offset, int, double)>[];
      for (var c = 0; c < n && c < s.values.length; c++) {
        final v = s.values[c];
        if (v.isNaN) {
          if (cur.isNotEmpty) runs.add(cur);
          cur = <Offset>[];
          continue;
        }
        final value = stacked ? st!.to[j][c] : v;
        final p = f.pt(between ? c + 0.5 : c.toDouble(), scale.frac(value));
        cur.add(p);
        labelled.add((p, c, v));
      }
      if (cur.isNotEmpty) runs.add(cur);
      final width = s.lineWidthPt ?? 2.0;
      final showMarker =
          s.marker != ChartMarker.none &&
          (s.marker != ChartMarker.auto || g.markers);
      for (final run in runs) {
        if (!s.noLine && run.length > 1) {
          _stroke(ops, _curve(run, s.smooth), color, width);
        }
        if (showMarker) {
          for (final p in run) {
            _marker(p, s.marker, s.markerSize, color);
          }
        }
      }
      final labels = _labelsOf(s, g);
      if (labels != null && labels.any) {
        final pos = labels.position ?? 't';
        for (final (p, c, v) in labelled) {
          final text = _labelText(labels, s, c, v);
          labelJobs.add(() => _pointLabel(p, text, pos));
        }
      }
    }
  }

  void _pointLabel(Offset p, String text, String pos) {
    final w = _textW(text, fs) + 6;
    final h = fs + 5;
    final box = switch (pos) {
      'b' => Rect.fromLTWH(p.dx - w / 2, p.dy + 4, w, h),
      'l' => Rect.fromLTWH(p.dx - w - 5, p.dy - h / 2, w, h),
      'r' => Rect.fromLTWH(p.dx + 5, p.dy - h / 2, w, h),
      'ctr' => Rect.fromLTWH(p.dx - w / 2, p.dy - h / 2, w, h),
      _ => Rect.fromLTWH(p.dx - w / 2, p.dy - h - 3, w, h),
    };
    _text(ops, text, box, size: fs, align: TextAlign.center);
  }

  void _areas(
    _Frame f,
    ChartGroup g,
    List<int> members,
    _Scale scale,
    bool between,
  ) {
    final n = _nCats;
    final stacked =
        g.grouping == ChartGrouping.stacked ||
        g.grouping == ChartGrouping.percentStacked;
    final st = stacked ? _stack(g, members, n) : null;
    final baseV = scale.min <= 0 && scale.max >= 0 ? 0.0 : scale.min;
    // Painted back to front so a standard area does not hide the others.
    final idxs = [for (var i = 0; i < members.length; i++) i];
    final order = stacked ? idxs : idxs.reversed.toList();
    for (final j in order) {
      final si = members[j];
      final s = series[si];
      final color = colorOf(si, s);
      final top = <Offset>[];
      final bottom = <Offset>[];
      for (var c = 0; c < n && c < s.values.length; c++) {
        final v = s.values[c];
        final x = between ? c + 0.5 : c.toDouble();
        final hi = stacked ? st!.to[j][c] : (v.isNaN ? baseV : v);
        final lo = stacked ? st!.from[j][c] : baseV;
        top.add(f.pt(x, scale.frac(hi)));
        bottom.add(f.pt(x, scale.frac(lo)));
      }
      if (top.length < 2) continue;
      final b = PathBuilder()..moveTo(top.first.dx, top.first.dy);
      for (final p in top.skip(1)) {
        b.lineTo(p.dx, p.dy);
      }
      for (final p in bottom.reversed) {
        b.lineTo(p.dx, p.dy);
      }
      b.close();
      ops.add(PathOp.of(b.build(), PaintSpec(fill: color)));
    }
  }

  void _scatter(
    _Frame f,
    ChartGroup g,
    List<int> members,
    _Scale yScale,
    _Scale xScale,
    List<void Function()> labelJobs,
  ) {
    for (final si in members) {
      final s = series[si];
      final color = colorOf(si, s);
      final pts = <Offset>[];
      final labelled = <(Offset, int, double)>[];
      final xs = s.xValues;
      for (var i = 0; i < s.values.length; i++) {
        final v = s.values[i];
        final x = xs != null && i < xs.length ? xs[i] : i + 1.0;
        if (v.isNaN || x.isNaN) continue;
        final p = Offset(
          f.plot.left + xScale.frac(x) * f.plot.width,
          f.plot.bottom - yScale.frac(v) * f.plot.height,
        );
        pts.add(p);
        labelled.add((p, i, v));
      }
      if (pts.isEmpty) continue;
      if (g.scatterLines && !s.noLine && pts.length > 1) {
        _stroke(ops, _curve(pts, s.smooth), color, s.lineWidthPt ?? 2.0);
      }
      final showMarker =
          s.marker != ChartMarker.none &&
          (s.marker != ChartMarker.auto || g.markers);
      if (showMarker) {
        for (final p in pts) {
          _marker(p, s.marker, s.markerSize, color);
        }
      }
      final labels = _labelsOf(s, g);
      if (labels != null && labels.any) {
        final pos = labels.position ?? 'r';
        for (final (p, i, v) in labelled) {
          final text = _labelText(labels, s, i, v);
          labelJobs.add(() => _pointLabel(p, text, pos));
        }
      }
    }
  }

  // --- pie and doughnut -----------------------------------------------------

  void _pie(Rect area) {
    final g = groups.first;
    final doughnut = g.kind == ChartKind.doughnut;
    final rings = doughnut
        ? series.where((s) => s.group == 0).toList()
        : [series.first];
    final any = rings.any((s) => (g.labels ?? s.labels)?.any ?? false);
    final margin = any ? 0.78 : 0.92;
    final r = math.min(area.width, area.height) / 2 * margin;
    final cx = area.center.dx, cy = area.center.dy;
    final hole = doughnut ? (g.holeSize / 100).clamp(0.1, 0.9) : 0.0;
    final inner0 = r * hole;
    final thick = (r - inner0) / rings.length;
    for (var ri = 0; ri < rings.length; ri++) {
      final s = rings[ri];
      final values = [
        for (final v in s.values)
          if (v.isNaN || v < 0) 0.0 else v,
      ];
      final total = values.fold<double>(0, (a, b) => a + b);
      if (total <= 0) continue;
      final rIn = inner0 + ri * thick;
      final rOut = rIn + thick;
      var start = -math.pi / 2 + g.firstSliceAngle * math.pi / 180;
      for (var i = 0; i < values.length; i++) {
        if (values[i] <= 0) continue;
        final sweep = values[i] / total * math.pi * 2;
        final color =
            s.pointColors[i] ?? ChartPainter.defaultColor(model.accents, i);
        final b = PathBuilder();
        if (rIn > 0.5) {
          b
            ..moveTo(cx + rOut * math.cos(start), cy + rOut * math.sin(start))
            ..arc(cx, cy, rOut, start, sweep)
            ..lineTo(
              cx + rIn * math.cos(start + sweep),
              cy + rIn * math.sin(start + sweep),
            )
            ..arc(cx, cy, rIn, start + sweep, -sweep)
            ..close();
        } else {
          b
            ..moveTo(cx, cy)
            ..lineTo(cx + rOut * math.cos(start), cy + rOut * math.sin(start))
            ..arc(cx, cy, rOut, start, sweep)
            ..close();
        }
        ops.add(
          PathOp.of(
            b.build(),
            PaintSpec(
              fill: color,
              stroke: const Color(0xFFFFFFFF),
              strokeWidth: 1,
            ),
          ),
        );
        final own = s.labels ?? g.labels;
        if (own != null && own.any) {
          final mid = start + sweep / 2;
          final pct = values[i] / total;
          final text = _labelText(own, s, i, s.values[i], pct: pct);
          final inside =
              own.position == 'ctr' ||
              own.position == 'inEnd' ||
              (own.position == null && doughnut);
          final rr = inside ? (rIn + rOut) / 2 : rOut + 4;
          final px = cx + rr * math.cos(mid), py = cy + rr * math.sin(mid);
          final w = _textW(text, fs) + 6, h = fs + 5;
          final box = inside
              ? Rect.fromLTWH(px - w / 2, py - h / 2, w, h)
              : Rect.fromLTWH(
                  math.cos(mid) >= 0 ? px : px - w,
                  py - h / 2,
                  w,
                  h,
                );
          _text(
            ops,
            text,
            box,
            size: fs,
            align: inside
                ? TextAlign.center
                : (math.cos(mid) >= 0 ? TextAlign.left : TextAlign.right),
            color: inside ? _contrast(color) : ChartPainter._label,
          );
        }
        start += sweep;
      }
    }
  }

  static Color _contrast(Color c) {
    final l = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
    return l > 0.6 ? const Color(0xFF262626) : const Color(0xFFFFFFFF);
  }
}

enum _LegendShape { box, line }

class _LegendItem {
  const _LegendItem(this.name, this.color, this.shape);
  final String name;
  final Color color;
  final _LegendShape shape;
}

/// Maps (category position, value fraction) to plot pixels for a vertical or
/// horizontal category axis.
class _Frame {
  _Frame({
    required this.plot,
    required this.horizontal,
    required this.slots,
    required this.reversed,
  });

  final Rect plot;
  final bool horizontal;
  final int slots;
  final bool reversed;

  /// Pixel along the category axis of slot position [pos] (0..slots).
  double catPx(double pos) {
    if (horizontal) {
      final h = plot.height / slots;
      return reversed ? plot.top + pos * h : plot.bottom - pos * h;
    }
    final w = plot.width / slots;
    return reversed ? plot.right - pos * w : plot.left + pos * w;
  }

  /// Pixel along the value axis of fraction [f] (0 = min, 1 = max).
  double valPx(double f) =>
      horizontal ? plot.left + f * plot.width : plot.bottom - f * plot.height;

  Offset pt(double pos, double valueFrac) => horizontal
      ? Offset(valPx(valueFrac), catPx(pos))
      : Offset(catPx(pos), valPx(valueFrac));
}

/// The data range of one value axis (primary or secondary).
class _Domain {
  _Domain(this.run, {required this.secondary});

  final _Run run;
  final bool secondary;

  ({double lo, double hi}) _range(
    List<ChartSeries> series,
    List<ChartGroup> groups,
  ) {
    var lo = double.infinity, hi = double.negativeInfinity;
    void add(double v) {
      if (v.isNaN) return;
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }

    final mine = <int>[
      for (var gi = 0; gi < groups.length; gi++)
        if (groups[gi].secondary == secondary) gi,
    ];
    for (final gi in mine) {
      final g = groups[gi];
      final members = [
        for (var i = 0; i < series.length; i++)
          if (series[i].group.clamp(0, groups.length - 1) == gi) i,
      ];
      if (members.isEmpty) continue;
      if (g.grouping == ChartGrouping.percentStacked) {
        add(0);
        add(1);
        continue;
      }
      if (g.grouping == ChartGrouping.stacked) {
        final n = members
            .map((m) => series[m].values.length)
            .fold<int>(0, math.max);
        for (var c = 0; c < n; c++) {
          var pos = 0.0, neg = 0.0;
          for (final m in members) {
            final v = c < series[m].values.length ? series[m].values[c] : 0.0;
            if (v.isNaN) continue;
            if (v >= 0) {
              pos += v;
            } else {
              neg += v;
            }
          }
          add(pos);
          add(neg);
        }
        continue;
      }
      for (final m in members) {
        series[m].values.forEach(add);
      }
    }
    if (lo == double.infinity) return (lo: 0, hi: 1);
    return (lo: lo, hi: hi);
  }

  double min(List<ChartSeries> series, List<ChartGroup> groups) =>
      _range(series, groups).lo;

  double max(List<ChartSeries> series, List<ChartGroup> groups) =>
      _range(series, groups).hi;
}
