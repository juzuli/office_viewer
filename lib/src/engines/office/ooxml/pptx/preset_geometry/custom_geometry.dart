import 'dart:math' as math;

import 'package:xml/xml.dart';

import '../../../model/path_data.dart';
import '../pptx_ir.dart';
import 'geom_util.dart';

/// Parses an `a:custGeom` into a [PptxCustomGeometry].
///
/// [extWEmu] / [extHEmu] are the shape's extent in EMU: they stand in for
/// the `w` / `h` guide variables and for a path without its own `w` / `h`.
/// Guides (`a:gdLst`, shape guides and the `a:avLst` adjusts) are evaluated
/// with the DrawingML formula language (`*/ +- +/ ?: abs at2 cat2 cos max
/// min mod pin sat2 sin sqrt tan val`).
PptxCustomGeometry? parseCustomGeometry(
  XmlElement custGeom,
  double extWEmu,
  double extHEmu,
) {
  final env = GuideEnv(extWEmu, extHEmu);
  for (final c in custGeom.childElements) {
    if (c.name.local == 'avLst' || c.name.local == 'gdLst') {
      env.addGuides(c);
    }
  }
  final paths = <PptxGeomPath>[];
  for (final lst in custGeom.childElements) {
    if (lst.name.local != 'pathLst') continue;
    for (final p in lst.childElements) {
      if (p.name.local != 'path') continue;
      final g = _parsePath(p, env, extWEmu, extHEmu);
      if (g != null) paths.add(g);
    }
  }
  if (paths.isEmpty) return null;
  return PptxCustomGeometry(paths);
}

PptxGeomPath? _parsePath(
  XmlElement path,
  GuideEnv env,
  double extW,
  double extH,
) {
  var w = double.tryParse(path.getAttribute('w') ?? '') ?? 0;
  var h = double.tryParse(path.getAttribute('h') ?? '') ?? 0;
  if (w <= 0) w = extW;
  if (h <= 0) h = extH;
  if (w <= 0 || h <= 0) return null;
  // Guides see the path's own coordinate space as the shape.
  final local = env.withSize(w, h);

  final b = PathBuilder();
  double cx = 0, cy = 0, sx = 0, sy = 0;
  var open = false;

  (double, double) pt(XmlElement el) => (
    local.operand(el.getAttribute('x')),
    local.operand(el.getAttribute('y')),
  );

  for (final cmd in path.childElements) {
    switch (cmd.name.local) {
      case 'moveTo':
        final p = cmd.childElements.firstOrNull;
        if (p == null) continue;
        (cx, cy) = pt(p);
        sx = cx;
        sy = cy;
        b.moveTo(cx, cy);
        open = true;
      case 'lnTo':
        final p = cmd.childElements.firstOrNull;
        if (p == null) continue;
        (cx, cy) = pt(p);
        if (!open) {
          b.moveTo(cx, cy);
          open = true;
        } else {
          b.lineTo(cx, cy);
        }
      case 'quadBezTo':
        final ps = cmd.childElements.map(pt).toList();
        if (ps.length < 2) continue;
        b.quadTo(ps[0].$1, ps[0].$2, ps[1].$1, ps[1].$2);
        (cx, cy) = ps[1];
      case 'cubicBezTo':
        final ps = cmd.childElements.map(pt).toList();
        if (ps.length < 3) continue;
        b.cubicTo(ps[0].$1, ps[0].$2, ps[1].$1, ps[1].$2, ps[2].$1, ps[2].$2);
        (cx, cy) = ps[2];
      case 'arcTo':
        final wr = local.operand(cmd.getAttribute('wR'));
        final hr = local.operand(cmd.getAttribute('hR'));
        final st = local.operand(cmd.getAttribute('stAng')) / 60000;
        final sw = local.operand(cmd.getAttribute('swAng')) / 60000;
        if (wr <= 0 || hr <= 0) continue;
        final stRad = st * math.pi / 180;
        final swRad = sw * math.pi / 180;
        final t0 = visualToParam(stRad, wr, hr);
        final ecx = cx - wr * math.cos(t0);
        final ecy = cy - hr * math.sin(t0);
        arcVisual(b, ecx, ecy, wr, hr, stRad, swRad);
        final t1 = visualToParam(stRad + swRad, wr, hr);
        cx = ecx + wr * math.cos(t1);
        cy = ecy + hr * math.sin(t1);
      case 'close':
        b.close();
        cx = sx;
        cy = sy;
        open = false;
    }
  }
  final data = b.build();
  if (data.isEmpty) return null;
  return PptxGeomPath(
    path: data,
    width: w,
    height: h,
    fill: path.getAttribute('fill') != 'none',
    stroke:
        path.getAttribute('stroke') != '0' &&
        path.getAttribute('stroke') != 'false',
  );
}

/// Guide variables and their evaluation.
class GuideEnv {
  GuideEnv(double w, double h) : _vars = _builtins(w, h);

  GuideEnv._(this._vars);

  final Map<String, double> _vars;

  GuideEnv withSize(double w, double h) {
    final e = GuideEnv._(_builtins(w, h));
    // Keep user guides evaluated against the original size where they were
    // plain values (adjusts); formula guides were already folded.
    for (final k in _vars.keys) {
      if (!e._vars.containsKey(k)) e._vars[k] = _vars[k]!;
    }
    return e;
  }

  static Map<String, double> _builtins(double w, double h) {
    final ss = math.min(w, h), ls = math.max(w, h);
    return {
      'w': w,
      'h': h,
      'l': 0,
      't': 0,
      'r': w,
      'b': h,
      'hc': w / 2,
      'vc': h / 2,
      'wd2': w / 2,
      'wd3': w / 3,
      'wd4': w / 4,
      'wd5': w / 5,
      'wd6': w / 6,
      'wd8': w / 8,
      'wd10': w / 10,
      'wd12': w / 12,
      'wd32': w / 32,
      'hd2': h / 2,
      'hd3': h / 3,
      'hd4': h / 4,
      'hd5': h / 5,
      'hd6': h / 6,
      'hd8': h / 8,
      'hd10': h / 10,
      'hd12': h / 12,
      'hd32': h / 32,
      'ss': ss,
      'ls': ls,
      'ssd2': ss / 2,
      'ssd4': ss / 4,
      'ssd6': ss / 6,
      'ssd8': ss / 8,
      'ssd16': ss / 16,
      'ssd32': ss / 32,
      'cd2': 10800000,
      'cd4': 5400000,
      'cd8': 2700000,
      '3cd4': 16200000,
      '3cd8': 8100000,
      '5cd8': 13500000,
      '7cd8': 18900000,
    };
  }

  /// Adds the `a:gd` children of [list] in order.
  void addGuides(XmlElement list) {
    for (final gd in list.childElements) {
      if (gd.name.local != 'gd') continue;
      final name = gd.getAttribute('name');
      final fmla = gd.getAttribute('fmla');
      if (name == null || fmla == null) continue;
      _vars[name] = eval(fmla);
    }
  }

  /// A number or the value of a named guide (0 when unknown).
  double operand(String? token) {
    if (token == null || token.isEmpty) return 0;
    final n = double.tryParse(token);
    if (n != null) return n;
    return _vars[token] ?? 0;
  }

  /// Evaluates one formula such as `*/ w adj 100000`.
  double eval(String fmla) {
    final parts = fmla.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty) return 0;
    final op = parts.first;
    double x(int i) => i < parts.length ? operand(parts[i]) : 0;
    double rad(double a60000) => a60000 / 60000 * math.pi / 180;
    double deg60000(double radians) => radians * 180 / math.pi * 60000;
    switch (op) {
      case 'val':
        return x(1);
      case '*/':
        final z = x(3);
        return z == 0 ? 0 : x(1) * x(2) / z;
      case '+-':
        return x(1) + x(2) - x(3);
      case '+/':
        final z = x(3);
        return z == 0 ? 0 : (x(1) + x(2)) / z;
      case '?:':
        return x(1) > 0 ? x(2) : x(3);
      case 'abs':
        return x(1).abs();
      case 'at2':
        return deg60000(math.atan2(x(2), x(1)));
      case 'cat2':
        return x(1) * math.cos(math.atan2(x(3), x(2)));
      case 'sat2':
        return x(1) * math.sin(math.atan2(x(3), x(2)));
      case 'cos':
        return x(1) * math.cos(rad(x(2)));
      case 'sin':
        return x(1) * math.sin(rad(x(2)));
      case 'tan':
        return x(1) * math.tan(rad(x(2)));
      case 'max':
        return math.max(x(1), x(2));
      case 'min':
        return math.min(x(1), x(2));
      case 'mod':
        return math.sqrt(x(1) * x(1) + x(2) * x(2) + x(3) * x(3));
      case 'pin':
        return x(2) < x(1) ? x(1) : (x(2) > x(3) ? x(3) : x(2));
      case 'sqrt':
        final v = x(1);
        return v < 0 ? 0 : math.sqrt(v);
    }
    return 0;
  }
}
