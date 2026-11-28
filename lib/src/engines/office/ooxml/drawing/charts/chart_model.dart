import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:xml/xml.dart';

/// Resolves chart formula references (e.g. `'Data'!\$B\$2:\$B\$7`) to values.
abstract class ChartRangeResolver {
  List<String> strings(String formula);
  List<double> numbers(String formula);
}

enum ChartKind { bar, line, pie, unknown }

class ChartSeries {
  const ChartSeries({
    required this.name,
    required this.categories,
    required this.values,
  });

  final String name;
  final List<String> categories;

  /// One slot per category; missing points are NaN.
  final List<double> values;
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

  int get byteSize {
    var n = 128;
    for (final s in series) {
      n += 64 + s.values.length * 8;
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
  /// placeholder (`parseFailed`).
  static ChartModel parse(
    String chartXml, {
    ChartRangeResolver? rangeResolver,
    String? titleFallback,
  }) {
    debugParseCount++;
    try {
      final doc = XmlDocument.parse(chartXml);
      final legendPos = _readLegendPos(doc);
      final axis = _readAxisTitles(doc);
      return ChartModel(
        kind: _detectKind(doc),
        series: _readSeries(doc, rangeResolver),
        title: _readTitle(doc),
        xTitle: axis.x,
        yTitle: axis.y,
        showLegend: _els(doc, 'legend').isNotEmpty,
        legendPos: legendPos,
        fallbackTitle: titleFallback,
      );
    } catch (_) {
      return ChartModel(
        kind: ChartKind.unknown,
        series: const [],
        fallbackTitle: titleFallback ?? 'Chart',
        parseFailed: true,
      );
    }
  }

  /// `package:xml` requires an explicit namespace (or `*`) for prefixed OOXML.
  static Iterable<XmlElement> _els(XmlNode root, String local) =>
      root.findAllElements(local, namespace: '*');

  static String? _readTitle(XmlDocument doc) {
    for (final title in _els(doc, 'title')) {
      // Skip axis titles nested under catAx/valAx — only chart-level title.
      final parent = title.parent;
      if (parent is XmlElement &&
          (parent.name.local == 'catAx' ||
              parent.name.local == 'valAx' ||
              parent.name.local == 'dateAx')) {
        continue;
      }
      final text = _titleText(title);
      if (text != null) return text;
    }
    return null;
  }

  static ({String? x, String? y}) _readAxisTitles(XmlDocument doc) {
    String? x;
    String? y;
    for (final ax in _els(doc, 'catAx')) {
      x ??= _axisTitleIn(ax);
    }
    for (final ax in _els(doc, 'dateAx')) {
      x ??= _axisTitleIn(ax);
    }
    for (final ax in _els(doc, 'valAx')) {
      y ??= _axisTitleIn(ax);
    }
    return (x: x, y: y);
  }

  static String? _readLegendPos(XmlDocument doc) {
    for (final legend in _els(doc, 'legend')) {
      for (final pos in legend.findElements('legendPos', namespace: '*')) {
        final v = pos.getAttribute('val')?.trim();
        if (v != null && v.isNotEmpty) return v;
      }
    }
    return null;
  }

  static List<String> _indexedStrings(XmlElement cache) {
    final byIdx = <int, String>{};
    var next = 0;
    for (final pt in _els(cache, 'pt')) {
      final rawIdx = pt.getAttribute('idx');
      final idx = rawIdx != null ? (int.tryParse(rawIdx) ?? next) : next;
      final v = pt.findElements('v', namespace: '*');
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
      final v = pt.findElements('v', namespace: '*');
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

  static String? _axisTitleIn(XmlElement axis) {
    for (final title in axis.findElements('title', namespace: '*')) {
      final text = _titleText(title);
      if (text != null) return text;
    }
    return null;
  }

  static String? _titleText(XmlElement title) {
    for (final v in _els(title, 'v')) {
      final t = v.innerText.trim();
      if (t.isNotEmpty) return t;
    }
    for (final tEl in _els(title, 't')) {
      final t = tEl.innerText.trim();
      if (t.isNotEmpty) return t;
    }
    return null;
  }

  static List<ChartSeries> _readSeries(
    XmlDocument doc,
    ChartRangeResolver? resolver,
  ) {
    final out = <ChartSeries>[];
    for (final ser in _els(doc, 'ser')) {
      var name = 'Series ${out.length + 1}';
      for (final tx in ser.findElements('tx', namespace: '*')) {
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
            final resolved = resolver.strings(f.innerText.trim());
            if (resolved.isNotEmpty) {
              name = resolved.first;
              break;
            }
          }
        }
      }

      final categories = <String>[];
      for (final cat in ser.findElements('cat', namespace: '*')) {
        // Prefer string categories; do not also append numCache (avoids doubling).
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
            categories.addAll(resolver.strings(f.innerText.trim()));
          }
        }
      }

      final values = <double>[];
      for (final val in ser.findElements('val', namespace: '*')) {
        for (final cache in _els(val, 'numCache')) {
          values.addAll(_indexedNumbers(cache));
        }
        if (values.isEmpty && resolver != null) {
          for (final f in _els(val, 'f')) {
            values.addAll(resolver.numbers(f.innerText.trim()));
          }
        }
      }
      if (values.isEmpty || values.every((v) => v.isNaN)) continue;
      out.add(ChartSeries(name: name, categories: categories, values: values));
    }

    // Fallback: flat numCache list when `c:ser` is absent.
    if (out.isEmpty) {
      for (final cache in _els(doc, 'numCache')) {
        final pts = _indexedNumbers(cache);
        if (pts.isNotEmpty && pts.any((v) => !v.isNaN)) {
          out.add(
            ChartSeries(
              name: 'Series ${out.length + 1}',
              categories: const [],
              values: pts,
            ),
          );
        }
      }
    }
    return out;
  }

  static ChartKind _detectKind(XmlDocument doc) {
    if (_els(doc, 'pieChart').isNotEmpty ||
        _els(doc, 'doughnutChart').isNotEmpty) {
      return ChartKind.pie;
    }
    if (_els(doc, 'lineChart').isNotEmpty) return ChartKind.line;
    if (_els(doc, 'barChart').isNotEmpty ||
        _els(doc, 'bar3DChart').isNotEmpty) {
      return ChartKind.bar;
    }
    return ChartKind.unknown;
  }
}
