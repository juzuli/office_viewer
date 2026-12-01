import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:xml/xml.dart';

import 'cell_ref.dart';

/// A `dxf` (differential format) of the stylesheet: what a conditional rule
/// changes on top of the cell's own style. Null leaves the property alone.
class XlsxDxf {
  const XlsxDxf({
    this.fontColor,
    this.bold,
    this.italic,
    this.strike,
    this.underline,
    this.fill,
  });

  final Color? fontColor;
  final bool? bold;
  final bool? italic;
  final bool? strike;
  final bool? underline;
  final Color? fill;

  bool get isEmpty =>
      fontColor == null &&
      bold == null &&
      italic == null &&
      strike == null &&
      underline == null &&
      fill == null;
}

/// A conditional-format value object (`cfvo`).
class CfValue {
  const CfValue(this.type, this.val, {this.gte = true});

  /// `num`, `percent`, `percentile`, `min`, `max`, `formula`.
  final String type;
  final String? val;

  /// Icon sets: the threshold is `>=` (true) or `>` (false).
  final bool gte;
}

/// One `cfRule`.
class XlsxCfRule {
  const XlsxCfRule({
    required this.type,
    required this.priority,
    this.stopIfTrue = false,
    this.dxfId,
    this.operator,
    this.formulas = const [],
    this.colors = const [],
    this.cfvos = const [],
    this.iconSet,
    this.reverse = false,
    this.showValue = true,
    this.minLength = 10,
    this.maxLength = 90,
    this.gradient = true,
  });

  /// `cellIs`, `expression`, `colorScale`, `dataBar`, `iconSet`, ...
  final String type;
  final int priority;
  final bool stopIfTrue;
  final int? dxfId;

  /// `cellIs` operator: `equal`, `greaterThan`, `between`, ...
  final String? operator;
  final List<String> formulas;

  /// Colour-scale stops, or the single data-bar colour.
  final List<Color> colors;
  final List<CfValue> cfvos;

  /// Icon-set name such as `3Arrows` or `5Rating`.
  final String? iconSet;
  final bool reverse;
  final bool showValue;

  /// Data-bar length range, percent of the cell width.
  final int minLength;
  final int maxLength;
  final bool gradient;
}

/// A `conditionalFormatting` block: the rules over [ranges].
class XlsxCondFormat {
  const XlsxCondFormat({required this.ranges, required this.rules});

  final List<CellRange> ranges;
  final List<XlsxCfRule> rules;
}

/// What the rules decided for one cell. Plain data.
class CfEffect {
  Color? fontColor;
  bool? bold;
  bool? italic;
  bool? strike;
  bool? underline;
  Color? fill;
  CfBar? bar;
  CfIcon? icon;
  bool hideText = false;
  bool stopped = false;

  bool get changesStyle =>
      fontColor != null ||
      bold != null ||
      italic != null ||
      strike != null ||
      underline != null ||
      fill != null;
}

/// A data bar to draw in a cell: [fraction] of the cell width (0..1).
class CfBar {
  const CfBar(this.fraction, this.color, this.gradient);
  final double fraction;
  final Color color;
  final bool gradient;
}

/// An icon to draw at the left of a cell: icon [index] (0 = lowest) of a set
/// of [count] icons of [family].
class CfIcon {
  const CfIcon(this.family, this.index, this.count);
  final String family;
  final int index;
  final int count;
}

/// Parses `conditionalFormatting` elements.
List<XlsxCondFormat> parseConditionalFormats(
  Iterable<XmlElement> blocks,
  Color? Function(XmlElement colorEl) colorOf,
) {
  final out = <XlsxCondFormat>[];
  for (final block in blocks) {
    if (out.length >= 256) break;
    final ranges = <CellRange>[];
    for (final part in (block.getAttribute('sqref') ?? '').split(
      RegExp(r'\s+'),
    )) {
      final r = CellRange.parseRef(part.replaceAll(r'$', ''));
      if (r != null) ranges.add(r);
    }
    if (ranges.isEmpty) continue;
    final rules = <XlsxCfRule>[];
    for (final rule in block.childElements) {
      if (rule.name.local != 'cfRule') continue;
      final parsed = _rule(rule, colorOf);
      if (parsed != null) rules.add(parsed);
    }
    if (rules.isNotEmpty) {
      out.add(XlsxCondFormat(ranges: ranges, rules: rules));
    }
  }
  return out;
}

bool _on(String? v) => v == '1' || v == 'true';

XlsxCfRule? _rule(XmlElement rule, Color? Function(XmlElement) colorOf) {
  final type = rule.getAttribute('type') ?? '';
  final priority = int.tryParse(rule.getAttribute('priority') ?? '') ?? 1 << 20;
  final stop = _on(rule.getAttribute('stopIfTrue'));
  final dxfId = int.tryParse(rule.getAttribute('dxfId') ?? '');
  final formulas = [
    for (final f in rule.childElements)
      if (f.name.local == 'formula') f.innerText.trim(),
  ];

  List<CfValue> cfvos(XmlElement parent) => [
    for (final c in parent.childElements)
      if (c.name.local == 'cfvo')
        CfValue(
          c.getAttribute('type') ?? 'num',
          c.getAttribute('val'),
          gte: c.getAttribute('gte') != '0',
        ),
  ];
  List<Color> colors(XmlElement parent) => [
    for (final c in parent.childElements)
      if (c.name.local == 'color') colorOf(c) ?? const Color(0xFF000000),
  ];

  switch (type) {
    case 'cellIs':
    case 'expression':
      return XlsxCfRule(
        type: type,
        priority: priority,
        stopIfTrue: stop,
        dxfId: dxfId,
        operator: rule.getAttribute('operator'),
        formulas: formulas,
      );
    case 'colorScale':
      final cs = rule.childElements
          .where((e) => e.name.local == 'colorScale')
          .firstOrNull;
      if (cs == null) return null;
      return XlsxCfRule(
        type: type,
        priority: priority,
        stopIfTrue: stop,
        cfvos: cfvos(cs),
        colors: colors(cs),
      );
    case 'dataBar':
      final db = rule.childElements
          .where((e) => e.name.local == 'dataBar')
          .firstOrNull;
      if (db == null) return null;
      return XlsxCfRule(
        type: type,
        priority: priority,
        stopIfTrue: stop,
        cfvos: cfvos(db),
        colors: colors(db),
        showValue: db.getAttribute('showValue') != '0',
        minLength: int.tryParse(db.getAttribute('minLength') ?? '') ?? 10,
        maxLength: int.tryParse(db.getAttribute('maxLength') ?? '') ?? 90,
      );
    case 'iconSet':
      final icons = rule.childElements
          .where((e) => e.name.local == 'iconSet')
          .firstOrNull;
      if (icons == null) return null;
      return XlsxCfRule(
        type: type,
        priority: priority,
        stopIfTrue: stop,
        cfvos: cfvos(icons),
        iconSet: icons.getAttribute('iconSet') ?? '3TrafficLights1',
        reverse: _on(icons.getAttribute('reverse')),
        showValue: icons.getAttribute('showValue') != '0',
      );
    default:
      return null;
  }
}

/// A cell value as the rules see it: a number, a string, a bool or null.
typedef CfCellValue = Object?;

/// Evaluates the conditional formats of one sheet.
///
/// [valueAt] gives the value of a cell (null for blank). The result maps
/// `row * 16384 + col` to the [CfEffect] of every **stored** cell a rule
/// touched (blank cells are not painted by rules).
class CfEngine {
  CfEngine({
    required this.formats,
    required this.dxfs,
    required this.valueAt,
    required this.storedCells,
  });

  final List<XlsxCondFormat> formats;
  final List<XlsxDxf> dxfs;
  final CfCellValue Function(int col, int row) valueAt;

  /// The `(col, row)` of every stored cell.
  final Iterable<(int, int)> storedCells;

  static int key(int col, int row) => row * 16384 + col;

  Map<int, CfEffect> run() {
    final effects = <int, CfEffect>{};
    if (formats.isEmpty) return effects;
    // Rules in priority order (lower number wins), each with its blocks.
    final all = <(XlsxCfRule, XlsxCondFormat)>[
      for (final f in formats)
        for (final r in f.rules) (r, f),
    ]..sort((a, b) => a.$1.priority.compareTo(b.$1.priority));

    final cells = storedCells.toList();
    for (final (rule, fmt) in all) {
      final inRange = <(int, int)>[
        for (final (c, r) in cells)
          if (fmt.ranges.any((g) => g.contains(c, r))) (c, r),
      ];
      if (inRange.isEmpty) continue;
      switch (rule.type) {
        case 'cellIs':
          _cellIs(rule, fmt, inRange, effects);
        case 'expression':
          _expression(rule, fmt, inRange, effects);
        case 'colorScale':
          _colorScale(rule, inRange, effects);
        case 'dataBar':
          _dataBar(rule, inRange, effects);
        case 'iconSet':
          _iconSet(rule, inRange, effects);
      }
    }
    return effects;
  }

  CfEffect _fx(Map<int, CfEffect> m, int c, int r) =>
      m.putIfAbsent(key(c, r), CfEffect.new);

  void _applyDxf(XlsxCfRule rule, CfEffect e) {
    final id = rule.dxfId;
    if (id != null && id >= 0 && id < dxfs.length) {
      final d = dxfs[id];
      e.fontColor ??= d.fontColor;
      e.bold ??= d.bold;
      e.italic ??= d.italic;
      e.strike ??= d.strike;
      e.underline ??= d.underline;
      e.fill ??= d.fill;
    }
    if (rule.stopIfTrue) e.stopped = true;
  }

  void _cellIs(
    XlsxCfRule rule,
    XlsxCondFormat fmt,
    List<(int, int)> cells,
    Map<int, CfEffect> effects,
  ) {
    final origin = _origin(fmt);
    for (final (c, r) in cells) {
      final e = effects[key(c, r)];
      if (e != null && e.stopped) continue;
      final v = valueAt(c, r);
      final a = rule.formulas.isNotEmpty
          ? _Expr(rule.formulas[0], this, c, r, origin).eval()
          : null;
      final b = rule.formulas.length > 1
          ? _Expr(rule.formulas[1], this, c, r, origin).eval()
          : null;
      if (_cellIsMatch(rule.operator ?? 'equal', v, a, b)) {
        _applyDxf(rule, _fx(effects, c, r));
      }
    }
  }

  void _expression(
    XlsxCfRule rule,
    XlsxCondFormat fmt,
    List<(int, int)> cells,
    Map<int, CfEffect> effects,
  ) {
    if (rule.formulas.isEmpty) return;
    final origin = _origin(fmt);
    for (final (c, r) in cells) {
      final e = effects[key(c, r)];
      if (e != null && e.stopped) continue;
      final v = _Expr(rule.formulas[0], this, c, r, origin).eval();
      if (_truthy(v)) _applyDxf(rule, _fx(effects, c, r));
    }
  }

  /// Formulas are relative to the top-left cell of the first range.
  (int, int) _origin(XlsxCondFormat fmt) {
    final g = fmt.ranges.first;
    return (g.minCol, g.minRow);
  }

  // --- numeric rules ----------------------------------------------------------

  List<double> _numbersOf(List<(int, int)> cells) => [
    for (final (c, r) in cells)
      if (valueAt(c, r) case final double d when d.isFinite) d,
  ];

  double _threshold(CfValue v, List<double> sorted, double fallback) {
    if (sorted.isEmpty) return fallback;
    final lo = sorted.first, hi = sorted.last;
    switch (v.type) {
      case 'min':
        return lo;
      case 'max':
        return hi;
      case 'num':
        return double.tryParse(v.val ?? '') ?? fallback;
      case 'percent':
        final p = (double.tryParse(v.val ?? '') ?? 0) / 100;
        return lo + (hi - lo) * p;
      case 'percentile':
        final p = ((double.tryParse(v.val ?? '') ?? 0) / 100).clamp(0.0, 1.0);
        final pos = p * (sorted.length - 1);
        final i = pos.floor();
        final f = pos - i;
        return i + 1 < sorted.length
            ? sorted[i] + (sorted[i + 1] - sorted[i]) * f
            : sorted[i];
      default:
        return fallback;
    }
  }

  void _colorScale(
    XlsxCfRule rule,
    List<(int, int)> cells,
    Map<int, CfEffect> effects,
  ) {
    final nums = _numbersOf(cells)..sort();
    final stops = math.min(rule.cfvos.length, rule.colors.length);
    if (nums.isEmpty || stops < 2) return;
    final at = [
      for (var i = 0; i < stops; i++)
        _threshold(rule.cfvos[i], nums, nums.first),
    ];
    for (final (c, r) in cells) {
      final e = effects[key(c, r)];
      if (e != null && e.stopped) continue;
      final v = valueAt(c, r);
      if (v is! double || !v.isFinite) continue;
      Color color;
      if (v <= at.first) {
        color = rule.colors.first;
      } else if (v >= at[stops - 1]) {
        color = rule.colors[stops - 1];
      } else {
        var k = 0;
        while (k + 1 < stops - 1 && v > at[k + 1]) {
          k++;
        }
        final span = at[k + 1] - at[k];
        final t = span <= 0 ? 0.0 : (v - at[k]) / span;
        color = Color.lerp(rule.colors[k], rule.colors[k + 1], t)!;
      }
      final fx = _fx(effects, c, r);
      fx.fill ??= color;
      if (rule.stopIfTrue) fx.stopped = true;
    }
  }

  void _dataBar(
    XlsxCfRule rule,
    List<(int, int)> cells,
    Map<int, CfEffect> effects,
  ) {
    final nums = _numbersOf(cells)..sort();
    if (nums.isEmpty) return;
    final lo = rule.cfvos.isNotEmpty
        ? _threshold(rule.cfvos[0], nums, nums.first)
        : nums.first;
    final hi = rule.cfvos.length > 1
        ? _threshold(rule.cfvos[1], nums, nums.last)
        : nums.last;
    final color = rule.colors.isNotEmpty
        ? rule.colors.first
        : const Color(0xFF638EC6);
    final minL = rule.minLength / 100, maxL = rule.maxLength / 100;
    for (final (c, r) in cells) {
      final e = effects[key(c, r)];
      if (e != null && e.stopped) continue;
      final v = valueAt(c, r);
      if (v is! double || !v.isFinite) continue;
      final t = hi <= lo ? 1.0 : ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
      final fx = _fx(effects, c, r);
      fx.bar ??= CfBar(minL + (maxL - minL) * t, color, rule.gradient);
      if (!rule.showValue) fx.hideText = true;
      if (rule.stopIfTrue) fx.stopped = true;
    }
  }

  void _iconSet(
    XlsxCfRule rule,
    List<(int, int)> cells,
    Map<int, CfEffect> effects,
  ) {
    final name = rule.iconSet ?? '3TrafficLights1';
    final count = int.tryParse(name.substring(0, 1)) ?? 3;
    final family = name.substring(1);
    final nums = _numbersOf(cells)..sort();
    if (nums.isEmpty) return;
    // Threshold k (1..count-1) starts icon k.
    final thresholds = <double>[
      for (var k = 1; k < count; k++)
        k < rule.cfvos.length
            ? _threshold(rule.cfvos[k], nums, nums.last)
            : nums.first + (nums.last - nums.first) * k / count,
    ];
    for (final (c, r) in cells) {
      final e = effects[key(c, r)];
      if (e != null && e.stopped) continue;
      final v = valueAt(c, r);
      if (v is! double || !v.isFinite) continue;
      var idx = 0;
      for (var k = 0; k < thresholds.length; k++) {
        final gte = k + 1 < rule.cfvos.length ? rule.cfvos[k + 1].gte : true;
        if (gte ? v >= thresholds[k] : v > thresholds[k]) idx = k + 1;
      }
      if (rule.reverse) idx = count - 1 - idx;
      final fx = _fx(effects, c, r);
      fx.icon ??= CfIcon(family, idx, count);
      if (!rule.showValue) fx.hideText = true;
      if (rule.stopIfTrue) fx.stopped = true;
    }
  }
}

bool _truthy(Object? v) => switch (v) {
  bool b => b,
  double d => d != 0,
  String s => s.isNotEmpty && s.toUpperCase() == 'TRUE',
  _ => false,
};

int _compare(Object? a, Object? b) {
  // Excel order: numbers < text < booleans; blank counts as 0 / "".
  Object? norm(Object? o, Object? other) =>
      o ?? (other is String ? '' : (other is bool ? false : 0.0));
  final x = norm(a, b), y = norm(b, a);
  int rank(Object? o) => o is double ? 0 : (o is String ? 1 : 2);
  if (rank(x) != rank(y)) return rank(x).compareTo(rank(y));
  if (x is double && y is double) return x.compareTo(y);
  if (x is String && y is String) {
    return x.toLowerCase().compareTo(y.toLowerCase());
  }
  if (x is bool && y is bool) return (x ? 1 : 0).compareTo(y ? 1 : 0);
  return 0;
}

bool _cellIsMatch(String op, Object? v, Object? a, Object? b) {
  switch (op) {
    case 'equal':
      return _compare(v, a) == 0;
    case 'notEqual':
      return _compare(v, a) != 0;
    case 'greaterThan':
      return v != null && _compare(v, a) > 0;
    case 'greaterThanOrEqual':
      return v != null && _compare(v, a) >= 0;
    case 'lessThan':
      return v != null && _compare(v, a) < 0;
    case 'lessThanOrEqual':
      return v != null && _compare(v, a) <= 0;
    case 'between':
      return v != null && _compare(v, a) >= 0 && _compare(v, b) <= 0;
    case 'notBetween':
      return v != null && (_compare(v, a) < 0 || _compare(v, b) > 0);
    default:
      return false;
  }
}

// --- a small formula evaluator ----------------------------------------------

/// Evaluates the simple formulas conditional formats use: numbers, strings,
/// cell references (relative to the rule's origin), comparisons, arithmetic
/// and a few functions (`ROW`, `COLUMN`, `MOD`, `AND`, `OR`, `NOT`,
/// `ISBLANK`, `ISNUMBER`, `ISEVEN`, `ISODD`, `LEN`, `ABS`, `IF`). Anything
/// else evaluates to null (the rule does not apply).
class _Expr {
  _Expr(this.src, this.engine, this.col, this.row, this.origin);

  final String src;
  final CfEngine engine;
  final int col, row;
  final (int, int) origin;
  int _i = 0;

  Object? eval() {
    try {
      final v = _compare0();
      _ws();
      return _i >= src.length ? v : null;
    } on FormatException {
      return null;
    }
  }

  void _ws() {
    while (_i < src.length && src.codeUnitAt(_i) <= 32) {
      _i++;
    }
  }

  bool _eat(String s) {
    _ws();
    if (src.startsWith(s, _i)) {
      _i += s.length;
      return true;
    }
    return false;
  }

  Object? _compare0() {
    var left = _concat();
    while (true) {
      _ws();
      final String op;
      if (_eat('<>')) {
        op = '<>';
      } else if (_eat('<=')) {
        op = '<=';
      } else if (_eat('>=')) {
        op = '>=';
      } else if (_eat('<')) {
        op = '<';
      } else if (_eat('>')) {
        op = '>';
      } else if (_eat('=')) {
        op = '=';
      } else {
        return left;
      }
      final right = _concat();
      final c = _compare(left, right);
      left = switch (op) {
        '<>' => c != 0,
        '<=' => c <= 0,
        '>=' => c >= 0,
        '<' => c < 0,
        '>' => c > 0,
        _ => c == 0,
      };
    }
  }

  Object? _concat() {
    var left = _sum();
    while (_eat('&')) {
      final right = _sum();
      left = '${_text(left)}${_text(right)}';
    }
    return left;
  }

  String _text(Object? v) => v == null
      ? ''
      : (v is double && v == v.roundToDouble() ? '${v.round()}' : '$v');

  Object? _sum() {
    var left = _product();
    while (true) {
      if (_eat('+')) {
        left = _num(left) + _num(_product());
      } else if (_eat('-')) {
        left = _num(left) - _num(_product());
      } else {
        return left;
      }
    }
  }

  Object? _product() {
    var left = _unary();
    while (true) {
      if (_eat('*')) {
        left = _num(left) * _num(_unary());
      } else if (_eat('/')) {
        final d = _num(_unary());
        left = d == 0 ? double.nan : _num(left) / d;
      } else {
        return left;
      }
    }
  }

  double _num(Object? v) => switch (v) {
    double d => d,
    bool b => b ? 1 : 0,
    null => 0,
    String s => double.tryParse(s) ?? (throw const FormatException('#VALUE')),
    _ => 0,
  };

  Object? _unary() {
    if (_eat('-')) return -_num(_unary());
    if (_eat('+')) return _unary();
    return _atom();
  }

  Object? _atom() {
    _ws();
    if (_i >= src.length) throw const FormatException('eof');
    final ch = src[_i];
    if (ch == '(') {
      _i++;
      final v = _compare0();
      if (!_eat(')')) throw const FormatException(')');
      return v;
    }
    if (ch == '"') {
      final buf = StringBuffer();
      _i++;
      while (_i < src.length) {
        if (src[_i] == '"') {
          if (_i + 1 < src.length && src[_i + 1] == '"') {
            buf.write('"');
            _i += 2;
            continue;
          }
          _i++;
          return buf.toString();
        }
        buf.write(src[_i++]);
      }
      throw const FormatException('unterminated string');
    }
    final numMatch = RegExp(r'\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+')
        .matchAsPrefix(src, _i);
    if (numMatch != null) {
      _i = numMatch.end;
      return double.parse(numMatch.group(0)!);
    }
    final word = RegExp(r"\$?[A-Za-z_][A-Za-z0-9_.]*\$?\d*|'[^']+'!\S+")
        .matchAsPrefix(src, _i);
    if (word == null) throw const FormatException('token');
    final text = word.group(0)!;
    _i = word.end;
    _ws();
    if (_i < src.length && src[_i] == '(') {
      _i++;
      final args = <Object? Function()>[];
      final start = _i;
      var depth = 1;
      var j = _i;
      var inStr = false;
      var argStart = start;
      final argSrcs = <String>[];
      while (j < src.length && depth > 0) {
        final c = src[j];
        if (c == '"') inStr = !inStr;
        if (!inStr) {
          if (c == '(') depth++;
          if (c == ')') depth--;
          if (c == ',' && depth == 1) {
            argSrcs.add(src.substring(argStart, j));
            argStart = j + 1;
          }
        }
        j++;
      }
      if (depth != 0) throw const FormatException(')');
      final last = src.substring(argStart, j - 1);
      if (last.trim().isNotEmpty || argSrcs.isNotEmpty) argSrcs.add(last);
      _i = j;
      for (final a in argSrcs) {
        args.add(() => _Expr(a, engine, col, row, origin).eval());
      }
      return _call(text.toUpperCase(), argSrcs, args);
    }
    final upper = text.toUpperCase();
    if (upper == 'TRUE') return true;
    if (upper == 'FALSE') return false;
    return _ref(text);
  }

  Object? _ref(String text) {
    final m = RegExp(r'^(\$?)([A-Za-z]{1,3})(\$?)(\d+)$').firstMatch(text);
    if (m == null) throw const FormatException('ref');
    final ref = CellRef.parse('${m.group(2)}${m.group(4)}');
    if (ref == null) throw const FormatException('ref');
    final c = m.group(1) == r'$' ? ref.col : ref.col + (col - origin.$1);
    final r = m.group(3) == r'$' ? ref.row : ref.row + (row - origin.$2);
    if (c < 0 || r < 0) return null;
    return engine.valueAt(c, r);
  }

  Object? _call(
    String name,
    List<String> argSrcs,
    List<Object? Function()> args,
  ) {
    Object? a(int i) => i < args.length ? args[i]() : null;
    switch (name) {
      case 'ROW':
        if (argSrcs.isEmpty) return row + 1.0;
        final r = CellRef.parse(argSrcs[0].replaceAll(r'$', '').trim());
        return r == null ? null : r.row + 1.0;
      case 'COLUMN':
        if (argSrcs.isEmpty) return col + 1.0;
        final r = CellRef.parse(argSrcs[0].replaceAll(r'$', '').trim());
        return r == null ? null : r.col + 1.0;
      case 'MOD':
        final x = _num(a(0)), y = _num(a(1));
        if (y == 0) return null;
        return x - y * (x / y).floorToDouble();
      case 'AND':
        return [for (var i = 0; i < args.length; i++) _truthy(a(i))]
            .every((e) => e);
      case 'OR':
        return [for (var i = 0; i < args.length; i++) _truthy(a(i))]
            .any((e) => e);
      case 'NOT':
        return !_truthy(a(0));
      case 'ISBLANK':
        return a(0) == null;
      case 'ISNUMBER':
        return a(0) is double;
      case 'ISEVEN':
        return _num(a(0)).truncate().isEven;
      case 'ISODD':
        return _num(a(0)).truncate().isOdd;
      case 'LEN':
        return _text(a(0)).length.toDouble();
      case 'ABS':
        return _num(a(0)).abs();
      case 'IF':
        return _truthy(a(0)) ? a(1) : (args.length > 2 ? a(2) : false);
      default:
        throw const FormatException('function');
    }
  }
}
