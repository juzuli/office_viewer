import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:meta/meta.dart';
import 'package:xml/xml.dart';

import '../../theme/theme.dart';

/// Resolves chart formula references (e.g. `'Data'!\$B\$2:\$B\$7`) to values.
abstract class ChartRangeResolver {
  List<String> strings(String formula);
  List<double> numbers(String formula);
}

/// The kind of a chart group. For a chart with several groups (a combo chart)
/// [ChartModel.kind] is the kind of the first one.
enum ChartKind { bar, line, pie, unknown, area, scatter, doughnut }

/// `c:grouping`: how the series of a group combine.
enum ChartGrouping { standard, clustered, stacked, percentStacked }

/// `c:marker/c:symbol`.
enum ChartMarker { none, auto, circle, square, diamond, triangle, cross, x }

/// `c:dLbls`: which parts of a data label are shown. Nothing is shown unless
/// the file turns it on.
class ChartLabels {
  const ChartLabels({
    this.showValue = false,
    this.showPercent = false,
    this.showCategory = false,
    this.showSeries = false,
    this.numFmt,
    this.position,
  });

  final bool showValue;
  final bool showPercent;
  final bool showCategory;
  final bool showSeries;

  /// `c:numFmt/@formatCode` of the labels, when not linked to the source.
  final String? numFmt;

  /// `c:dLblPos`: `outEnd`, `inEnd`, `ctr`, `inBase`, `t`, `b`, `l`, `r`,
  /// `bestFit`.
  final String? position;

  bool get any => showValue || showPercent || showCategory || showSeries;
}

/// One axis: scaling, number format and the parts the file hides or shows.
class ChartAxis {
  const ChartAxis({
    this.min,
    this.max,
    this.majorUnit,
    this.numFmt,
    this.sourceLinked = true,
    this.title,
    this.deleted = false,
    this.reversed = false,
    this.majorGrid = false,
    this.logBase,
    this.crossBetween,
  });

  final double? min;
  final double? max;
  final double? majorUnit;

  /// `c:numFmt/@formatCode`.
  final String? numFmt;

  /// `c:numFmt/@sourceLinked`: the cells' format is used for the labels.
  final bool sourceLinked;
  final String? title;

  /// `c:delete`: no line and no labels.
  final bool deleted;

  /// `c:scaling/c:orientation` is `maxMin`.
  final bool reversed;

  /// `c:majorGridlines` is present.
  final bool majorGrid;
  final double? logBase;

  /// `c:crossBetween` of a value axis: `between` or `midCat`.
  final String? crossBetween;
}

/// One `c:barChart`, `c:lineChart`, ... of the plot area.
class ChartGroup {
  const ChartGroup({
    required this.kind,
    this.horizontal = false,
    this.grouping = ChartGrouping.clustered,
    this.secondary = false,
    this.gapWidth = 150,
    this.overlap = 0,
    this.holeSize = 50,
    this.firstSliceAngle = 0,
    this.varyColors = false,
    this.labels,
    this.markers = false,
    this.scatterLines = true,
  });

  final ChartKind kind;

  /// `c:barDir` is `bar` (horizontal bars).
  final bool horizontal;
  final ChartGrouping grouping;

  /// Plotted against the secondary value axis.
  final bool secondary;

  /// Gap between clusters, % of a bar.
  final double gapWidth;

  /// Overlap of the bars of a cluster, % (-100..100).
  final double overlap;

  /// Doughnut hole, % of the radius.
  final double holeSize;

  /// Pie start angle, degrees clockwise from the top.
  final double firstSliceAngle;
  final bool varyColors;

  /// Group-wide data labels; a series' own labels win.
  final ChartLabels? labels;

  /// Line chart `c:marker val=1`: the series show markers by default.
  final bool markers;

  /// Scatter style draws lines between the points.
  final bool scatterLines;
}

class ChartSeries {
  const ChartSeries({
    required this.name,
    required this.categories,
    required this.values,
    this.color,
    this.group = 0,
    this.xValues,
    this.marker = ChartMarker.auto,
    this.markerSize = 5,
    this.noLine = false,
    this.lineWidthPt,
    this.smooth = false,
    this.pointColors = const {},
    this.labels,
    this.numFmt,
  });

  final String name;
  final List<String> categories;

  /// One slot per category; missing points are NaN.
  final List<double> values;

  /// The series colour: the fill of bars, areas and slices, the line of
  /// lines. Null picks the default accent.
  final Color? color;

  /// Index into [ChartModel.groups].
  final int group;

  /// X values of a scatter series.
  final List<double>? xValues;
  final ChartMarker marker;
  final double markerSize;

  /// `a:ln/a:noFill`: markers only.
  final bool noLine;
  final double? lineWidthPt;
  final bool smooth;

  /// `c:dPt` colours by point index (pie slices, single bars).
  final Map<int, Color> pointColors;
  final ChartLabels? labels;

  /// The number format of the cells the values came from (`c:formatCode`).
  final String? numFmt;
}

/// A chart parsed **once** from its `c:chartSpace` XML (in the worker).
///
/// Plain sendable data (strings, numbers): the painter draws from the model and
/// never touches XML. Sheet references are resolved at parse time through a
/// [ChartRangeResolver].
class ChartModel {
  const ChartModel({
    required this.kind,
    required this.series,
    this.title,
    this.xTitle,
    this.yTitle,
    this.showLegend = false,
    this.legendPos,
    this.fallbackTitle,
    this.parseFailed = false,
    this.groups = const [],
    this.catAxis,
    this.valAxis,
    this.valAxis2,
    this.xAxis,
    this.background,
    this.fontSizePt,
    this.accents = const [],
  });

  final ChartKind kind;
  final List<ChartSeries> series;
  final String? title;
  final String? xTitle;
  final String? yTitle;
  final bool showLegend;

  /// OOXML `c:legendPos`: `b` | `tr` | `l` | `r` | `t`.
  final String? legendPos;

  /// Shown when there are no cached values or the XML did not parse.
  final String? fallbackTitle;
  final bool parseFailed;

  /// The chart groups in file order. Empty for a hand-built model: the
  /// painter then derives one group from [kind].
  final List<ChartGroup> groups;

  /// The category axis, the (primary) value axis, the secondary value axis
  /// and, for scatter charts, the X axis; null when the file has none.
  final ChartAxis? catAxis;
  final ChartAxis? valAxis;
  final ChartAxis? valAxis2;
  final ChartAxis? xAxis;

  /// Chart area fill; null is white, a fully transparent colour is none.
  final Color? background;

  /// Base text size from `c:txPr`, points.
  final double? fontSizePt;

  /// The theme accent colours the default series colours cycle through.
  final List<Color> accents;

  int get byteSize {
    var n = 128;
    for (final s in series) {
      n += 64 + s.values.length * 8 + (s.xValues?.length ?? 0) * 8;
      for (final c in s.categories) {
        n += 16 + c.length * 2;
      }
    }
    return n;
  }

  /// How many charts this isolate parsed (tests: charts are parsed once).
  @visibleForTesting
  static int debugParseCount = 0;

  /// Parses [chartXml]. Never throws: a broken chart becomes a titled
  /// placeholder (`parseFailed`). [theme] resolves scheme colours (the
  /// workbook theme); the Office default when null.
  static ChartModel parse(
    String chartXml, {
    ChartRangeResolver? rangeResolver,
    String? titleFallback,
    ThemeColorScheme? theme,
  }) {
    debugParseCount++;
    try {
      final doc = XmlDocument.parse(chartXml);
      return _Parser(
        doc,
        rangeResolver,
        theme ?? ThemeColorScheme.defaults,
      ).build(titleFallback);
    } catch (_) {
      return ChartModel(
        kind: ChartKind.unknown,
        series: const [],
        fallbackTitle: titleFallback ?? 'Chart',
        parseFailed: true,
      );
    }
  }
}

// --- parsing ---------------------------------------------------------------

Iterable<XmlElement> _kids(XmlElement? e, String local) sync* {
  if (e == null) return;
  for (final c in e.childElements) {
    if (c.name.local == local) yield c;
  }
}

XmlElement? _kid(XmlElement? e, String local) {
  for (final c in _kids(e, local)) {
    return c;
  }
  return null;
}

/// A boolean child element (`<c:showVal val="1"/>`): present without `val`
/// means true.
bool? _boolKid(XmlElement? e, String local) {
  final k = _kid(e, local);
  if (k == null) return null;
  final v = k.getAttribute('val');
  return v == null || v == '1' || v == 'true';
}

double? _numKid(XmlElement? e, String local) =>
    double.tryParse(_kid(e, local)?.getAttribute('val') ?? '');

class _Parser {
  _Parser(this.doc, this.resolver, this.theme);

  final XmlDocument doc;
  final ChartRangeResolver? resolver;
  final ThemeColorScheme theme;

  /// Descendants of [root] named [local] in any namespace.
  static Iterable<XmlElement> _els(XmlNode root, String local) => root
      .descendants
      .whereType<XmlElement>()
      .where((e) => e.name.local == local);

  late final List<Color> _accents = [
    theme.accent1,
    theme.accent2,
    theme.accent3,
    theme.accent4,
    theme.accent5,
    theme.accent6,
  ];

  ChartModel build(String? titleFallback) {
    final chartSpace = doc.rootElement;
    final chart = _kid(chartSpace, 'chart');
    final plotArea = _kid(chart, 'plotArea');
    final groups = <ChartGroup>[];
    final series = <ChartSeries>[];

    // The value axes by id, to tell secondary-axis groups apart.
    final valAxes = <XmlElement>[
      if (plotArea != null) ..._kids(plotArea, 'valAx'),
    ];
    final catAxes = <XmlElement>[
      if (plotArea != null) ..._kids(plotArea, 'catAx'),
      if (plotArea != null) ..._kids(plotArea, 'dateAx'),
    ];
    String? primaryValId;

    if (plotArea != null) {
      for (final el in plotArea.childElements) {
        final kind = _kindOf(el.name.local);
        if (kind == null) continue;
        final axIds = [
          for (final a in _kids(el, 'axId')) a.getAttribute('val') ?? '',
        ];
        // The value axis of a group is the one of its two axes that is a
        // `c:valAx` (both for scatter: the Y axis is the second).
        String? valId;
        for (final id in axIds.reversed) {
          if (valAxes.any((v) => _kid(v, 'axId')?.getAttribute('val') == id)) {
            valId = id;
            break;
          }
        }
        primaryValId ??= valId;
        final secondary =
            kind != ChartKind.pie &&
            kind != ChartKind.doughnut &&
            valId != null &&
            primaryValId != null &&
            valId != primaryValId;
        final gi = groups.length;
        final group = _group(el, kind, secondary);
        groups.add(group);
        var order = 0;
        for (final ser in _kids(el, 'ser')) {
          final s = _series(ser, kind, gi, group, series.length, order++);
          if (s != null) series.add(s);
        }
      }
    }

    // Flat fallback when no `c:ser` carried values.
    if (series.isEmpty) {
      for (final cache in _els(doc, 'numCache')) {
        final pts = _indexedNumbers(cache);
        if (pts.isNotEmpty && pts.any((v) => !v.isNaN)) {
          series.add(
            ChartSeries(
              name: 'Series ${series.length + 1}',
              categories: const [],
              values: pts,
            ),
          );
        }
      }
    }

    final axes = _axes(valAxes, catAxes, primaryValId, groups);
    final firstKind = groups.isEmpty ? ChartKind.unknown : groups.first.kind;
    final legend = _kid(chart, 'legend');
    final legendPos = _kid(legend, 'legendPos')?.getAttribute('val')?.trim();
    final txPrSize = double.tryParse(
      _els(
            _kid(chartSpace, 'txPr') ?? chartSpace,
            'defRPr',
          ).firstOrNull?.getAttribute('sz') ??
          '',
    );

    final spPr = _kid(chartSpace, 'spPr');
    Color? background;
    if (spPr != null) {
      if (_kid(spPr, 'noFill') != null) {
        background = const Color(0x00FFFFFF);
      } else {
        background = _fillColor(spPr);
      }
    }

    return ChartModel(
      kind: firstKind,
      series: series,
      title: _chartTitle(chart),
      xTitle: axes.cat?.title ?? axes.x?.title,
      yTitle: axes.val?.title,
      showLegend: legend != null && _boolKid(legend, 'delete') != true,
      legendPos: legendPos != null && legendPos.isNotEmpty ? legendPos : null,
      fallbackTitle: titleFallback,
      groups: groups,
      catAxis: axes.cat,
      valAxis: axes.val,
      valAxis2: axes.val2,
      xAxis: axes.x,
      background: background,
      fontSizePt: txPrSize == null ? null : txPrSize / 100,
      accents: _accents,
    );
  }

  static ChartKind? _kindOf(String name) => switch (name) {
    'barChart' || 'bar3DChart' => ChartKind.bar,
    'lineChart' || 'line3DChart' || 'stockChart' => ChartKind.line,
    'areaChart' || 'area3DChart' => ChartKind.area,
    'pieChart' || 'pie3DChart' || 'ofPieChart' => ChartKind.pie,
    'doughnutChart' => ChartKind.doughnut,
    'scatterChart' || 'bubbleChart' => ChartKind.scatter,
    _ => null,
  };

  ChartGroup _group(XmlElement el, ChartKind kind, bool secondary) {
    final grouping = switch (_kid(el, 'grouping')?.getAttribute('val')) {
      'stacked' => ChartGrouping.stacked,
      'percentStacked' => ChartGrouping.percentStacked,
      'standard' =>
        kind == ChartKind.bar
            ? ChartGrouping.clustered
            : ChartGrouping.standard,
      _ =>
        kind == ChartKind.bar
            ? ChartGrouping.clustered
            : ChartGrouping.standard,
    };
    final stacked =
        grouping == ChartGrouping.stacked ||
        grouping == ChartGrouping.percentStacked;
    final scatterStyle = _kid(el, 'scatterStyle')?.getAttribute('val');
    return ChartGroup(
      kind: kind,
      horizontal: _kid(el, 'barDir')?.getAttribute('val') == 'bar',
      grouping: grouping,
      secondary: secondary,
      gapWidth: _numKid(el, 'gapWidth') ?? 150,
      overlap: _numKid(el, 'overlap') ?? (stacked ? 100 : 0),
      holeSize: _numKid(el, 'holeSize') ?? 50,
      firstSliceAngle: _numKid(el, 'firstSliceAng') ?? 0,
      varyColors: _boolKid(el, 'varyColors') ?? false,
      labels: _labels(_kid(el, 'dLbls')),
      markers: kind == ChartKind.scatter
          ? (scatterStyle != 'line' && scatterStyle != 'smooth')
          : (_boolKid(el, 'marker') ?? false),
      scatterLines: scatterStyle != 'marker',
    );
  }

  ChartLabels? _labels(XmlElement? dLbls) {
    if (dLbls == null) return null;
    if (_boolKid(dLbls, 'delete') == true) return const ChartLabels();
    final fmt = _kid(dLbls, 'numFmt');
    final linked = fmt?.getAttribute('sourceLinked');
    return ChartLabels(
      showValue: _boolKid(dLbls, 'showVal') ?? false,
      showPercent: _boolKid(dLbls, 'showPercent') ?? false,
      showCategory: _boolKid(dLbls, 'showCatName') ?? false,
      showSeries: _boolKid(dLbls, 'showSerName') ?? false,
      numFmt: linked == '1' || linked == 'true'
          ? null
          : fmt?.getAttribute('formatCode'),
      position: _kid(dLbls, 'dLblPos')?.getAttribute('val'),
    );
  }

  ChartSeries? _series(
    XmlElement ser,
    ChartKind kind,
    int group,
    ChartGroup g,
    int position,
    int order,
  ) {
    var name = 'Series ${position + 1}';
    final tx = _kid(ser, 'tx');
    if (tx != null) {
      var found = false;
      for (final v in _els(tx, 'v')) {
        final t = v.innerText.trim();
        if (t.isNotEmpty) {
          name = t;
          found = true;
          break;
        }
      }
      if (!found && resolver != null) {
        for (final f in _els(tx, 'f')) {
          final resolved = resolver!.strings(f.innerText.trim());
          if (resolved.isNotEmpty) {
            name = resolved.first;
            break;
          }
        }
      }
    }

    final scatter = kind == ChartKind.scatter;
    final categories = <String>[];
    List<double>? xValues;
    final cat = _kid(ser, scatter ? 'xVal' : 'cat');
    if (cat != null) {
      if (scatter) {
        xValues = _numbers(cat);
      } else {
        // Prefer string categories; do not also append numCache.
        for (final cache in _els(cat, 'strCache')) {
          categories.addAll(_indexedStrings(cache));
        }
        if (categories.isEmpty) {
          for (final cache in _els(cat, 'numCache')) {
            categories.addAll(_indexedStrings(cache));
          }
        }
        if (categories.isEmpty && resolver != null) {
          for (final f in _els(cat, 'f')) {
            categories.addAll(resolver!.strings(f.innerText.trim()));
          }
        }
      }
    }

    final val = _kid(ser, scatter ? 'yVal' : 'val');
    final values = val == null ? <double>[] : _numbers(val);
    if (values.isEmpty || values.every((v) => v.isNaN)) return null;

    String? numFmt;
    if (val != null) {
      for (final fc in _els(val, 'formatCode')) {
        final t = fc.innerText.trim();
        if (t.isNotEmpty) numFmt = t;
        break;
      }
    }

    // Colours: bars, areas and slices fill; lines and scatter stroke.
    final spPr = _kid(ser, 'spPr');
    final ln = _kid(spPr, 'ln');
    final lineLike = kind == ChartKind.line || kind == ChartKind.scatter;
    Color? color;
    var noLine = false;
    if (lineLike) {
      color = _fillColor(ln) ?? _fillColor(_kid(_kid(ser, 'marker'), 'spPr'));
      noLine = ln != null && _kid(ln, 'noFill') != null;
    } else {
      color = _fillColor(spPr);
      if (spPr != null && _kid(spPr, 'noFill') != null) {
        color = const Color(0x00FFFFFF);
      }
    }
    final lineW = double.tryParse(ln?.getAttribute('w') ?? '');

    final marker = _kid(ser, 'marker');
    final symbol = _kid(marker, 'symbol')?.getAttribute('val');
    final markerSize = double.tryParse(
      _kid(marker, 'size')?.getAttribute('val') ?? '',
    );

    final points = <int, Color>{};
    for (final dPt in _kids(ser, 'dPt')) {
      final idx = int.tryParse(_kid(dPt, 'idx')?.getAttribute('val') ?? '');
      final c = _fillColor(_kid(dPt, 'spPr'));
      if (idx != null && c != null) points[idx] = c;
    }

    return ChartSeries(
      name: name,
      categories: categories,
      values: values,
      color: color,
      group: group,
      xValues: xValues,
      marker: _marker(symbol),
      markerSize: markerSize ?? 5,
      noLine: noLine,
      lineWidthPt: lineW == null ? null : lineW / 12700,
      smooth: _boolKid(ser, 'smooth') ?? false,
      pointColors: points,
      labels: _labels(_kid(ser, 'dLbls')),
      numFmt: numFmt,
    );
  }

  static ChartMarker _marker(String? s) => switch (s) {
    null => ChartMarker.auto,
    'none' => ChartMarker.none,
    'circle' => ChartMarker.circle,
    'square' => ChartMarker.square,
    'diamond' => ChartMarker.diamond,
    'triangle' => ChartMarker.triangle,
    'plus' || 'star' => ChartMarker.cross,
    'x' => ChartMarker.x,
    _ => ChartMarker.auto,
  };

  /// A `numRef`/`numLit` child: cached points, else the referenced cells.
  List<double> _numbers(XmlElement holder) {
    final out = <double>[];
    for (final cache in _els(holder, 'numCache')) {
      out.addAll(_indexedNumbers(cache));
    }
    if (out.isEmpty) {
      for (final lit in _els(holder, 'numLit')) {
        out.addAll(_indexedNumbers(lit));
      }
    }
    if (out.isEmpty && resolver != null) {
      for (final f in _els(holder, 'f')) {
        out.addAll(resolver!.numbers(f.innerText.trim()));
      }
    }
    return out;
  }

  ({ChartAxis? cat, ChartAxis? val, ChartAxis? val2, ChartAxis? x}) _axes(
    List<XmlElement> valAxes,
    List<XmlElement> catAxes,
    String? primaryValId,
    List<ChartGroup> groups,
  ) {
    final scatter = groups.isNotEmpty && groups.first.kind == ChartKind.scatter;
    ChartAxis? cat, val, val2, x;
    for (final ax in valAxes) {
      final id = _kid(ax, 'axId')?.getAttribute('val');
      final spec = _axis(ax);
      if (id == primaryValId || (primaryValId == null && val == null)) {
        // For scatter the first valAx is X (bottom) and the other is Y.
        if (scatter && _kid(ax, 'axPos')?.getAttribute('val') == 'b') {
          x = spec;
        } else {
          val ??= spec;
        }
      } else if (scatter && x == null) {
        x = spec;
      } else {
        val2 ??= spec;
      }
    }
    if (scatter && x == null && valAxes.length >= 2) {
      x = _axis(valAxes.first);
    }
    if (catAxes.isNotEmpty) cat = _axis(catAxes.first);
    return (cat: cat, val: val, val2: val2, x: x);
  }

  ChartAxis _axis(XmlElement ax) {
    final scaling = _kid(ax, 'scaling');
    final fmt = _kid(ax, 'numFmt');
    final linked = fmt?.getAttribute('sourceLinked');
    return ChartAxis(
      min: _numKid(scaling, 'min'),
      max: _numKid(scaling, 'max'),
      majorUnit: _numKid(ax, 'majorUnit'),
      numFmt: fmt?.getAttribute('formatCode'),
      sourceLinked: fmt == null || linked == '1' || linked == 'true',
      title: _axisTitle(ax),
      deleted: _boolKid(ax, 'delete') == true,
      reversed: _kid(scaling, 'orientation')?.getAttribute('val') == 'maxMin',
      majorGrid: _kid(ax, 'majorGridlines') != null,
      logBase: _numKid(scaling, 'logBase'),
      crossBetween: _kid(ax, 'crossBetween')?.getAttribute('val'),
    );
  }

  // --- titles --------------------------------------------------------------

  String? _chartTitle(XmlElement? chart) {
    final title = _kid(chart, 'title');
    if (title == null) return null;
    return _titleText(title);
  }

  String? _axisTitle(XmlElement axis) {
    final title = _kid(axis, 'title');
    return title == null ? null : _titleText(title);
  }

  static String? _titleText(XmlElement title) {
    for (final v in _els(title, 'v')) {
      final t = v.innerText.trim();
      if (t.isNotEmpty) return t;
    }
    final buf = StringBuffer();
    for (final p in _els(title, 'p')) {
      if (buf.isNotEmpty) buf.write(' ');
      for (final tEl in _els(p, 't')) {
        buf.write(tEl.innerText);
      }
    }
    final t = buf.toString().trim();
    return t.isEmpty ? null : t;
  }

  // --- caches --------------------------------------------------------------

  static List<String> _indexedStrings(XmlElement cache) {
    final byIdx = <int, String>{};
    var next = 0;
    for (final pt in _els(cache, 'pt')) {
      final rawIdx = pt.getAttribute('idx');
      final idx = rawIdx != null ? (int.tryParse(rawIdx) ?? next) : next;
      final v = _kids(pt, 'v');
      byIdx[idx] = v.isEmpty ? '' : v.first.innerText;
      next = idx + 1;
    }
    if (byIdx.isEmpty) return const [];
    final maxIdx = byIdx.keys.reduce(math.max);
    return [for (var i = 0; i <= maxIdx; i++) byIdx[i] ?? ''];
  }

  static List<double> _indexedNumbers(XmlElement cache) {
    final byIdx = <int, double>{};
    var next = 0;
    for (final pt in _els(cache, 'pt')) {
      final rawIdx = pt.getAttribute('idx');
      final idx = rawIdx != null ? (int.tryParse(rawIdx) ?? next) : next;
      final v = _kids(pt, 'v');
      if (v.isNotEmpty) {
        final n = double.tryParse(v.first.innerText);
        if (n != null) byIdx[idx] = n;
      }
      next = idx + 1;
    }
    if (byIdx.isEmpty) return const [];
    final maxIdx = byIdx.keys.reduce(math.max);
    return [for (var i = 0; i <= maxIdx; i++) byIdx[i] ?? double.nan];
  }

  // --- colours -------------------------------------------------------------

  /// The colour of the `a:solidFill` (or first gradient stop) under [holder].
  Color? _fillColor(XmlElement? holder) {
    if (holder == null) return null;
    final solid = _kid(holder, 'solidFill');
    if (solid != null) return _colorIn(solid);
    final grad = _kid(holder, 'gradFill');
    if (grad != null) {
      final stop = _kids(_kid(grad, 'gsLst'), 'gs').firstOrNull;
      if (stop != null) return _colorIn(stop);
    }
    return null;
  }

  Color? _colorIn(XmlElement parent) {
    for (final c in parent.childElements) {
      Color? base;
      switch (c.name.local) {
        case 'srgbClr':
          final v = int.tryParse(c.getAttribute('val') ?? '', radix: 16);
          if (v != null) base = Color(0xFF000000 | v);
        case 'schemeClr':
          base = _scheme(c.getAttribute('val') ?? '');
        case 'sysClr':
          final last = int.tryParse(c.getAttribute('lastClr') ?? '', radix: 16);
          base = last != null
              ? Color(0xFF000000 | last)
              : _scheme(c.getAttribute('val') ?? 'dk1');
        case 'prstClr':
          base = switch (c.getAttribute('val')) {
            'white' => const Color(0xFFFFFFFF),
            'red' => const Color(0xFFFF0000),
            'green' => const Color(0xFF00FF00),
            'blue' => const Color(0xFF0000FF),
            'gray' || 'grey' => const Color(0xFF808080),
            _ => const Color(0xFF000000),
          };
        case 'scrgbClr':
          double ch(String a) =>
              ((double.tryParse(c.getAttribute(a) ?? '') ?? 0) / 100000).clamp(
                0.0,
                1.0,
              );
          base = Color.from(
            alpha: 1,
            red: ch('r'),
            green: ch('g'),
            blue: ch('b'),
          );
        default:
          continue;
      }
      if (base == null) return null;
      return _modify(base, c.childElements);
    }
    return null;
  }

  Color _scheme(String name) => switch (name) {
    'phClr' => _accents.first,
    _ => theme.resolveScheme(name),
  };

  static Color _modify(Color base, Iterable<XmlElement> mods) {
    var c = base;
    for (final m in mods) {
      final v =
          (double.tryParse(m.getAttribute('val') ?? '') ?? 100000) / 100000;
      switch (m.name.local) {
        case 'lumMod':
          c = chartHsl(c, lumMod: v);
        case 'lumOff':
          c = chartHsl(c, lumOff: v);
        case 'tint':
          c = Color.from(
            alpha: c.a,
            red: c.r * v + (1 - v),
            green: c.g * v + (1 - v),
            blue: c.b * v + (1 - v),
          );
        case 'shade':
          c = Color.from(
            alpha: c.a,
            red: c.r * v,
            green: c.g * v,
            blue: c.b * v,
          );
        case 'alpha':
          c = c.withValues(alpha: v.clamp(0.0, 1.0));
      }
    }
    return c;
  }
}

/// [c] with its HSL luminance multiplied by [lumMod] and then raised by
/// [lumOff] (DrawingML `a:lumMod` / `a:lumOff`).
Color chartHsl(Color c, {double lumMod = 1, double lumOff = 0}) {
  final r = c.r, g = c.g, b = c.b;
  final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
  var l = (mx + mn) / 2;
  var h = 0.0, s = 0.0;
  final d = mx - mn;
  if (d > 1e-9) {
    s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
    if (mx == r) {
      h = ((g - b) / d + (g < b ? 6 : 0));
    } else if (mx == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    h /= 6;
  }
  l = (l * lumMod + lumOff).clamp(0.0, 1.0);
  double hue(double p, double q, double t) {
    var tt = t;
    if (tt < 0) tt += 1;
    if (tt > 1) tt -= 1;
    if (tt < 1 / 6) return p + (q - p) * 6 * tt;
    if (tt < 1 / 2) return q;
    if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
    return p;
  }

  if (s == 0) {
    return Color.from(alpha: c.a, red: l, green: l, blue: l);
  }
  final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
  final p = 2 * l - q;
  return Color.from(
    alpha: c.a,
    red: hue(p, q, h + 1 / 3),
    green: hue(p, q, h),
    blue: hue(p, q, h - 1 / 3),
  );
}
