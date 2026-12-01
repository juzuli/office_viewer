import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import '../../../model/path_data.dart';
import 'geom_util.dart';

/// Builds a shape path for OOXML preset geometry names (bounds in points) as
/// sendable [PathData], honouring the `avLst` adjust values (in the preset's
/// own units: thousandths of a percent, or 60000ths of a degree for angles).
PathData presetPath(
  String? preset,
  Rect bounds, {
  Map<String, double> adjust = const {},
}) {
  final b = PathBuilder();
  final g = _Geo(bounds, adjust);
  final build = _builders[preset ?? 'rect'];
  if (build == null) {
    polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]);
  } else {
    build(b, g);
  }
  return b.build();
}

/// Whether [preset] encloses an area (false for lines, connectors and open
/// arcs: those are stroked and never filled).
bool presetIsClosed(String? preset) {
  if (preset == null) return true;
  return !_openPresets.contains(preset) &&
      !preset.startsWith('bentConnector') &&
      !preset.startsWith('curvedConnector');
}

/// Whether [preset] is a known preset (otherwise it draws as a rectangle).
bool presetKnown(String? preset) => _builders.containsKey(preset ?? 'rect');

const _openPresets = {
  'line',
  'lineInv',
  'straightConnector1',
  'arc',
  'leftBracket',
  'rightBracket',
  'leftBrace',
  'rightBrace',
};

/// Geometry context: the bounds and the adjust values.
class _Geo {
  _Geo(this.rect, this.adj)
    : l = rect.left,
      t = rect.top,
      r = rect.right,
      b = rect.bottom,
      w = rect.width,
      h = rect.height;

  final Rect rect;
  final Map<String, double> adj;
  final double l, t, r, b, w, h;

  double get hc => l + w / 2;
  double get vc => t + h / 2;
  double get wd2 => w / 2;
  double get hd2 => h / 2;
  double get ss => math.min(w, h);
  double get ls => math.max(w, h);

  /// The adjust value [name] (default [def]) clamped to `[lo, hi]`.
  ///
  /// Never inlined: some 180 builders call it, and inlining the map lookup
  /// into each one cost about 100 KB of compiled code for no measurable
  /// speed (a preset path is built once per shape layout).
  @pragma('vm:never-inline')
  double a(String name, double def, [double lo = 0, double hi = 100000]) {
    final v = adj[name] ?? def;
    return v < lo ? lo : (v > hi ? hi : v);
  }
}

typedef _Build = void Function(PathBuilder b, _Geo g);

double _rad(double units60000) => units60000 / 60000 * math.pi / 180;

final Map<String, _Build> _builders = {
  // --- rectangles ---------------------------------------------------------
  'rect': (b, g) => polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]),
  'roundRect': (b, g) {
    final x = g.ss * g.a('adj', 16667, 0, 50000) / 100000;
    roundedPolygon(
      b,
      [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b],
      {0, 1, 2, 3},
      x,
    );
  },
  'snip1Rect': (b, g) {
    final d = g.ss * g.a('adj', 16667, 0, 50000) / 100000;
    polygon(b, [g.l, g.t, g.r - d, g.t, g.r, g.t + d, g.r, g.b, g.l, g.b]);
  },
  'snip2SameRect': (b, g) {
    final d1 = g.ss * g.a('adj1', 16667, 0, 50000) / 100000;
    final d2 = g.ss * g.a('adj2', 0, 0, 50000) / 100000;
    polygon(b, [
      g.l + d1,
      g.t,
      g.r - d1,
      g.t,
      g.r,
      g.t + d1,
      g.r,
      g.b - d2,
      g.r - d2,
      g.b,
      g.l + d2,
      g.b,
      g.l,
      g.b - d2,
      g.l,
      g.t + d1,
    ]);
  },
  'snip2DiagRect': (b, g) {
    final d1 = g.ss * g.a('adj1', 0, 0, 50000) / 100000;
    final d2 = g.ss * g.a('adj2', 16667, 0, 50000) / 100000;
    polygon(b, [
      g.l + d1,
      g.t,
      g.r - d2,
      g.t,
      g.r,
      g.t + d2,
      g.r,
      g.b - d1,
      g.r - d1,
      g.b,
      g.l + d2,
      g.b,
      g.l,
      g.b - d2,
      g.l,
      g.t + d1,
    ]);
  },
  'snipRoundRect': (b, g) {
    final d1 = g.ss * g.a('adj1', 16667, 0, 50000) / 100000;
    final d2 = g.ss * g.a('adj2', 16667, 0, 50000) / 100000;
    roundedPolygon(
      b,
      [g.l, g.t, g.r - d2, g.t, g.r, g.t + d2, g.r, g.b, g.l, g.b],
      {0},
      d1,
    );
  },
  'round1Rect': (b, g) {
    final d = g.ss * g.a('adj', 16667, 0, 50000) / 100000;
    roundedPolygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b], {1}, d);
  },
  'round2SameRect': (b, g) {
    final d1 = g.ss * g.a('adj1', 16667, 0, 50000) / 100000;
    final d2 = g.ss * g.a('adj2', 0, 0, 50000) / 100000;
    _roundCorners(b, g, [d1, d1, d2, d2]);
  },
  'round2DiagRect': (b, g) {
    final d1 = g.ss * g.a('adj1', 16667, 0, 50000) / 100000;
    final d2 = g.ss * g.a('adj2', 0, 0, 50000) / 100000;
    _roundCorners(b, g, [d1, d2, d1, d2]);
  },
  // --- ellipses and arcs ----------------------------------------------------
  'ellipse': (b, g) => ellipseSub(b, g.hc, g.vc, g.wd2, g.hd2),
  'donut': (b, g) {
    final dr = g.ss * g.a('adj', 25000, 0, 50000) / 100000;
    ellipseSub(b, g.hc, g.vc, g.wd2, g.hd2);
    ellipseSub(
      b,
      g.hc,
      g.vc,
      math.max(0.1, g.wd2 - dr),
      math.max(0.1, g.hd2 - dr),
      reverse: true,
    );
  },
  'noSmoking': (b, g) {
    final dr = g.ss * g.a('adj', 18750, 0, 50000) / 100000;
    ellipseSub(b, g.hc, g.vc, g.wd2, g.hd2);
    final rx = math.max(0.1, g.wd2 - dr), ry = math.max(0.1, g.hd2 - dr);
    ellipseSub(b, g.hc, g.vc, rx, ry, reverse: true);
    // The slash: a band across the hole at -45 degrees.
    final c = math.cos(math.pi / 4), s = math.sin(math.pi / 4);
    final half = dr / 2;
    final ax = -rx * c, ay = -ry * s, bx = rx * c, by = ry * s;
    final nx = -s * half, ny = c * half;
    polygon(b, [
      g.hc + ax + nx,
      g.vc + ay + ny,
      g.hc + bx + nx,
      g.vc + by + ny,
      g.hc + bx - nx,
      g.vc + by - ny,
      g.hc + ax - nx,
      g.vc + ay - ny,
    ]);
  },
  'arc': (b, g) {
    final st = _rad(g.a('adj1', 16200000, 0, 21599999));
    final en = _rad(g.a('adj2', 0, 0, 21599999));
    var sw = en - st;
    if (sw <= 0) sw += 2 * math.pi;
    arcVisual(b, g.hc, g.vc, g.wd2, g.hd2, st, sw, move: true);
  },
  'pie': (b, g) {
    final st = _rad(g.a('adj1', 0, 0, 21599999));
    final en = _rad(g.a('adj2', 16200000, 0, 21599999));
    var sw = en - st;
    if (sw <= 0) sw += 2 * math.pi;
    b.moveTo(g.hc, g.vc);
    final t0 = visualToParam(st, g.wd2, g.hd2);
    b.lineTo(g.hc + g.wd2 * math.cos(t0), g.vc + g.hd2 * math.sin(t0));
    arcVisual(b, g.hc, g.vc, g.wd2, g.hd2, st, sw);
    b.close();
  },
  'chord': (b, g) {
    final st = _rad(g.a('adj1', 2700000, 0, 21599999));
    final en = _rad(g.a('adj2', 16200000, 0, 21599999));
    var sw = en - st;
    if (sw <= 0) sw += 2 * math.pi;
    arcVisual(b, g.hc, g.vc, g.wd2, g.hd2, st, sw, move: true);
    b.close();
  },
  'blockArc': (b, g) {
    final st = _rad(g.a('adj1', 10800000, 0, 21599999));
    final en = _rad(g.a('adj2', 0, 0, 21599999));
    final dr = g.ss * g.a('adj3', 25000, 0, 50000) / 100000;
    var sw = en - st;
    if (sw <= 0) sw += 2 * math.pi;
    final irx = math.max(0.1, g.wd2 - dr), iry = math.max(0.1, g.hd2 - dr);
    arcVisual(b, g.hc, g.vc, g.wd2, g.hd2, st, sw, move: true);
    final te = visualToParam(en, irx, iry);
    b.lineTo(g.hc + irx * math.cos(te), g.vc + iry * math.sin(te));
    arcVisual(b, g.hc, g.vc, irx, iry, en, -sw);
    b.close();
  },
  'moon': (b, g) {
    final a = g.a('adj', 50000, 0, 87500);
    final inner = g.w * (1 - a / 100000);
    // Outer: left half of an ellipse centred on the right edge.
    arcParam(b, g.r, g.vc, g.w, g.hd2, -math.pi / 2, -math.pi, move: true);
    arcParam(b, g.r, g.vc, inner, g.hd2, math.pi / 2, math.pi);
    b.close();
  },
  'teardrop': (b, g) {
    final k = g.a('adj', 100000, 0, 200000) / 100000;
    final tx = g.hc + g.wd2 * k, ty = g.vc - g.hd2 * k;
    arcParam(b, g.hc, g.vc, g.wd2, g.hd2, 0, 1.5 * math.pi, move: true);
    b.lineTo(math.min(tx, g.r), math.max(ty, g.t));
    b.close();
  },
  // --- triangles and polygons ------------------------------------------------
  'triangle': (b, g) {
    final x = g.l + g.w * g.a('adj', 50000) / 100000;
    polygon(b, [x, g.t, g.r, g.b, g.l, g.b]);
  },
  'rtTriangle': (b, g) => polygon(b, [g.l, g.t, g.r, g.b, g.l, g.b]),
  'diamond': (b, g) => polygon(b, [g.hc, g.t, g.r, g.vc, g.hc, g.b, g.l, g.vc]),
  'parallelogram': (b, g) {
    final x = g.ss * g.a('adj', 25000, 0, 100000 * g.w / g.ss) / 100000;
    polygon(b, [g.l, g.b, g.l + x, g.t, g.r, g.t, g.r - x, g.b]);
  },
  'trapezoid': (b, g) {
    final x = g.ss * g.a('adj', 25000, 0, 50000 * g.w / g.ss) / 100000;
    polygon(b, [g.l, g.b, g.l + x, g.t, g.r - x, g.t, g.r, g.b]);
  },
  'pentagon': (b, g) => _regular(b, g, 5, 105146, 110557),
  'hexagon': (b, g) {
    final x = g.ss * g.a('adj', 25000, 0, 50000 * g.w / g.ss) / 100000;
    final dy = math.sin(math.pi / 3) * g.hd2 * g.a('vf', 115470) / 100000;
    polygon(b, [
      g.l,
      g.vc,
      g.l + x,
      g.vc - dy,
      g.r - x,
      g.vc - dy,
      g.r,
      g.vc,
      g.r - x,
      g.vc + dy,
      g.l + x,
      g.vc + dy,
    ]);
  },
  'heptagon': (b, g) => _regular(b, g, 7, 102572, 105210),
  'octagon': (b, g) {
    final x = g.ss * g.a('adj', 29289, 0, 50000) / 100000;
    polygon(b, [
      g.l,
      g.t + x,
      g.l + x,
      g.t,
      g.r - x,
      g.t,
      g.r,
      g.t + x,
      g.r,
      g.b - x,
      g.r - x,
      g.b,
      g.l + x,
      g.b,
      g.l,
      g.b - x,
    ]);
  },
  'decagon': (b, g) => _regular(b, g, 10, 105146, 110557),
  'dodecagon': (b, g) => _regular(b, g, 12, 100000, 100000, start: 0),
  'chevron': (b, g) {
    final x = g.ss * g.a('adj', 50000, 0, 100000 * g.w / g.ss) / 100000;
    polygon(b, [
      g.l,
      g.t,
      g.r - x,
      g.t,
      g.r,
      g.vc,
      g.r - x,
      g.b,
      g.l,
      g.b,
      g.l + x,
      g.vc,
    ]);
  },
  'homePlate': (b, g) {
    final x = g.ss * g.a('adj', 50000, 0, 100000 * g.w / g.ss) / 100000;
    polygon(b, [g.l, g.t, g.r - x, g.t, g.r, g.vc, g.r - x, g.b, g.l, g.b]);
  },
  'plus': (b, g) {
    final x = g.ss * g.a('adj', 25000, 0, 50000) / 100000;
    polygon(b, [
      g.l,
      g.t + x,
      g.l + x,
      g.t + x,
      g.l + x,
      g.t,
      g.r - x,
      g.t,
      g.r - x,
      g.t + x,
      g.r,
      g.t + x,
      g.r,
      g.b - x,
      g.r - x,
      g.b - x,
      g.r - x,
      g.b,
      g.l + x,
      g.b,
      g.l + x,
      g.b - x,
      g.l,
      g.b - x,
    ]);
  },
  'frame': (b, g) {
    final x = g.ss * g.a('adj1', 12500, 0, 50000) / 100000;
    polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]);
    polygon(b, [
      g.l + x,
      g.t + x,
      g.l + x,
      g.b - x,
      g.r - x,
      g.b - x,
      g.r - x,
      g.t + x,
    ]);
  },
  'halfFrame': (b, g) {
    final dy = g.ss * g.a('adj1', 33333, 0, 100000) / 100000;
    final dx = g.ss * g.a('adj2', 33333, 0, 100000) / 100000;
    polygon(b, [
      g.l,
      g.t,
      g.r,
      g.t,
      g.r - dx,
      g.t + dy,
      g.l + dx,
      g.t + dy,
      g.l + dx,
      g.b - dy,
      g.l,
      g.b,
    ]);
  },
  'corner': (b, g) {
    final dy = g.ss * g.a('adj1', 50000, 0, 100000) / 100000;
    final dx = g.ss * g.a('adj2', 50000, 0, 100000) / 100000;
    polygon(b, [
      g.l,
      g.t,
      g.l + dx,
      g.t,
      g.l + dx,
      g.b - dy,
      g.r,
      g.b - dy,
      g.r,
      g.b,
      g.l,
      g.b,
    ]);
  },
  'diagStripe': (b, g) {
    final x = g.w * g.a('adj', 50000) / 100000;
    polygon(b, [
      g.l,
      g.b,
      g.l,
      g.t + g.h - g.h * g.a('adj', 50000) / 100000,
      g.l + x,
      g.t,
      g.r,
      g.t,
      g.l,
      g.b,
    ]);
  },
  'plaque': (b, g) {
    final x = g.ss * g.a('adj', 16667, 0, 50000) / 100000;
    b.moveTo(g.l, g.t + x);
    arcParam(b, g.l, g.t, x, x, math.pi / 2, -math.pi / 2);
    b.lineTo(g.r - x, g.t);
    arcParam(b, g.r, g.t, x, x, math.pi, -math.pi / 2);
    b.lineTo(g.r, g.b - x);
    arcParam(b, g.r, g.b, x, x, -math.pi / 2, -math.pi / 2);
    b.lineTo(g.l + x, g.b);
    arcParam(b, g.l, g.b, x, x, 0, -math.pi / 2);
    b.close();
  },
  'bevel': (b, g) {
    final x = g.ss * g.a('adj', 12500, 0, 50000) / 100000;
    polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]);
    polygon(b, [
      g.l + x,
      g.t + x,
      g.r - x,
      g.t + x,
      g.r - x,
      g.b - x,
      g.l + x,
      g.b - x,
    ]);
    for (final p in [
      [g.l, g.t, g.l + x, g.t + x],
      [g.r, g.t, g.r - x, g.t + x],
      [g.r, g.b, g.r - x, g.b - x],
      [g.l, g.b, g.l + x, g.b - x],
    ]) {
      b
        ..moveTo(p[0], p[1])
        ..lineTo(p[2], p[3]);
    }
  },
  'cube': (b, g) {
    final y1 = g.ss * g.a('adj', 25000, 0, 100000) / 100000;
    final x4 = g.r - y1, y4 = g.b - y1;
    polygon(b, [g.l, g.t + y1, x4, g.t + y1, x4, g.b, g.l, g.b]);
    polygon(b, [g.l, g.t + y1, g.l + y1, g.t, g.r, g.t, x4, g.t + y1]);
    polygon(b, [x4, g.t + y1, g.r, g.t, g.r, y4, x4, g.b]);
  },
  'can': (b, g) => _can(b, g, g.a('adj', 25000, 0, 50000 * g.h / g.ss)),
  'foldedCorner': (b, g) {
    final d = g.ss * g.a('adj', 16667, 0, 50000) / 100000;
    polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b - d, g.r - d, g.b, g.l, g.b]);
    b
      ..moveTo(g.r - d, g.b)
      ..lineTo(g.r - d, g.b - d)
      ..lineTo(g.r, g.b - d);
  },
  'smileyFace': (b, g) {
    final k = g.a('adj', 4653, -4653, 4653) / 100000;
    ellipseSub(b, g.hc, g.vc, g.wd2, g.hd2);
    // Eyes and mouth are holes (opposite winding).
    ellipseSub(
      b,
      g.l + g.w * 0.3,
      g.t + g.h * 0.35,
      g.w * 0.06,
      g.h * 0.07,
      reverse: true,
    );
    ellipseSub(
      b,
      g.l + g.w * 0.7,
      g.t + g.h * 0.35,
      g.w * 0.06,
      g.h * 0.07,
      reverse: true,
    );
    final my = g.t + g.h * 0.65;
    final dip = g.h * (0.22 + k * 2);
    b
      ..moveTo(g.l + g.w * 0.25, my)
      ..quadTo(g.hc, my + dip * 2, g.l + g.w * 0.75, my)
      ..quadTo(g.hc, my + dip * 2 - g.h * 0.04, g.l + g.w * 0.25, my)
      ..close();
  },
  'heart': (b, g) {
    double x(double u) => g.l + g.w * u / 100;
    double y(double v) => g.t + g.h * v / 100;
    b.moveTo(x(50), y(100));
    b.cubicTo(x(25), y(80), x(0), y(60), x(0), y(33));
    b.cubicTo(x(0), y(12), x(15), y(0), x(28), y(0));
    b.cubicTo(x(40), y(0), x(48), y(8), x(50), y(20));
    b.cubicTo(x(52), y(8), x(60), y(0), x(72), y(0));
    b.cubicTo(x(85), y(0), x(100), y(12), x(100), y(33));
    b.cubicTo(x(100), y(60), x(75), y(80), x(50), y(100));
    b.close();
  },
  'lightningBolt': (b, g) {
    const u = [
      0.39, 0, 0.60, 0.28, 0.51, 0.31, 0.78, 0.56, //
      0.68, 0.60, 1.0, 1.0, 0.46, 0.69, 0.55, 0.66, 0.13, 0.31, 0.30, 0.27,
    ];
    polygon(b, [
      for (var i = 0; i < u.length; i += 2) ...[
        g.l + g.w * u[i],
        g.t + g.h * u[i + 1],
      ],
    ]);
  },
  'sun': (b, g) {
    final a = g.a('adj', 25000, 12500, 46875) / 100000;
    final rx = g.wd2 * (1 - 2 * a) * 0.9, ry = g.hd2 * (1 - 2 * a) * 0.9;
    ellipseSub(b, g.hc, g.vc, rx * 0.8, ry * 0.8);
    for (var i = 0; i < 8; i++) {
      final ang = i * math.pi / 4;
      final c = math.cos(ang), s = math.sin(ang);
      final bx = g.hc + g.wd2 * 0.78 * c, by = g.vc + g.hd2 * 0.78 * s;
      final tx = g.hc + g.wd2 * c, ty = g.vc + g.hd2 * s;
      final px = -s * g.wd2 * 0.1, py = c * g.hd2 * 0.1;
      polygon(b, [bx + px, by + py, tx, ty, bx - px, by - py]);
    }
  },
  'cloud': (b, g) {
    // A scalloped outline: bumps along an ellipse, each bulging outwards.
    const n = 9;
    final cx = g.hc, cy = g.vc;
    final rx = g.wd2 * 0.82, ry = g.hd2 * 0.78;
    Offset pt(int i, double scale) {
      final a = (i % n) * 2 * math.pi / n - math.pi / 2;
      return Offset(
        cx + rx * scale * math.cos(a),
        cy + ry * scale * math.sin(a),
      );
    }

    final start = pt(0, 1);
    b.moveTo(start.dx, start.dy);
    for (var i = 0; i < n; i++) {
      final p0 = pt(i, 1), p1 = pt(i + 1, 1);
      final aMid = ((i + 0.5) * 2 * math.pi / n) - math.pi / 2;
      final bulge = Offset(
        cx + rx * 1.42 * math.cos(aMid),
        cy + ry * 1.42 * math.sin(aMid),
      );
      // Control points pulled between the chord ends and the bulge apex.
      final c1 = Offset(
        p0.dx + (bulge.dx - p0.dx) * 0.9,
        p0.dy + (bulge.dy - p0.dy) * 0.9,
      );
      final c2 = Offset(
        p1.dx + (bulge.dx - p1.dx) * 0.9,
        p1.dy + (bulge.dy - p1.dy) * 0.9,
      );
      b.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p1.dx, p1.dy);
    }
    b.close();
  },
  // --- stars ------------------------------------------------------------------
  'star4': (b, g) =>
      _star(b, g, 4, g.a('adj', 12500, 0, 50000), 100000, 100000),
  'star5': (b, g) =>
      _star(b, g, 5, g.a('adj', 19098, 0, 50000), 105146, 110557),
  'star6': (b, g) =>
      _star(b, g, 6, g.a('adj', 28868, 0, 50000), 115470, 100000),
  'star7': (b, g) =>
      _star(b, g, 7, g.a('adj', 34601, 0, 50000), 102572, 105210),
  'star8': (b, g) =>
      _star(b, g, 8, g.a('adj', 37500, 0, 50000), 100000, 100000),
  'star10': (b, g) =>
      _star(b, g, 10, g.a('adj', 42533, 0, 50000), 105146, 110557),
  'star12': (b, g) =>
      _star(b, g, 12, g.a('adj', 37500, 0, 50000), 100000, 100000),
  'star16': (b, g) =>
      _star(b, g, 16, g.a('adj', 37500, 0, 50000), 100000, 100000),
  'star24': (b, g) =>
      _star(b, g, 24, g.a('adj', 37500, 0, 50000), 100000, 100000),
  'star32': (b, g) =>
      _star(b, g, 32, g.a('adj', 37500, 0, 50000), 100000, 100000),
  // --- arrows -----------------------------------------------------------------
  'rightArrow': (b, g) {
    final dx = g.ss * g.a('adj2', 50000, 0, 100000 * g.w / g.ss) / 100000;
    final dy = g.h * g.a('adj1', 50000) / 200000;
    final x1 = g.r - dx;
    polygon(b, [
      g.l,
      g.vc - dy,
      x1,
      g.vc - dy,
      x1,
      g.t,
      g.r,
      g.vc,
      x1,
      g.b,
      x1,
      g.vc + dy,
      g.l,
      g.vc + dy,
    ]);
  },
  'leftArrow': (b, g) {
    final dx = g.ss * g.a('adj2', 50000, 0, 100000 * g.w / g.ss) / 100000;
    final dy = g.h * g.a('adj1', 50000) / 200000;
    final x1 = g.l + dx;
    polygon(b, [
      g.l,
      g.vc,
      x1,
      g.t,
      x1,
      g.vc - dy,
      g.r,
      g.vc - dy,
      g.r,
      g.vc + dy,
      x1,
      g.vc + dy,
      x1,
      g.b,
    ]);
  },
  'upArrow': (b, g) {
    final dy = g.ss * g.a('adj2', 50000, 0, 100000 * g.h / g.ss) / 100000;
    final dx = g.w * g.a('adj1', 50000) / 200000;
    final y1 = g.t + dy;
    polygon(b, [
      g.l,
      y1,
      g.hc,
      g.t,
      g.r,
      y1,
      g.hc + dx,
      y1,
      g.hc + dx,
      g.b,
      g.hc - dx,
      g.b,
      g.hc - dx,
      y1,
    ]);
  },
  'downArrow': (b, g) {
    final dy = g.ss * g.a('adj2', 50000, 0, 100000 * g.h / g.ss) / 100000;
    final dx = g.w * g.a('adj1', 50000) / 200000;
    final y1 = g.b - dy;
    polygon(b, [
      g.hc - dx,
      g.t,
      g.hc + dx,
      g.t,
      g.hc + dx,
      y1,
      g.r,
      y1,
      g.hc,
      g.b,
      g.l,
      y1,
      g.hc - dx,
      y1,
    ]);
  },
  'leftRightArrow': (b, g) {
    final dx = g.ss * g.a('adj2', 50000, 0, 50000 * g.w / g.ss) / 100000;
    final dy = g.h * g.a('adj1', 50000) / 200000;
    polygon(b, [
      g.l,
      g.vc,
      g.l + dx,
      g.t,
      g.l + dx,
      g.vc - dy,
      g.r - dx,
      g.vc - dy,
      g.r - dx,
      g.t,
      g.r,
      g.vc,
      g.r - dx,
      g.b,
      g.r - dx,
      g.vc + dy,
      g.l + dx,
      g.vc + dy,
      g.l + dx,
      g.b,
    ]);
  },
  'upDownArrow': (b, g) {
    final dy = g.ss * g.a('adj2', 50000, 0, 50000 * g.h / g.ss) / 100000;
    final dx = g.w * g.a('adj1', 50000) / 200000;
    polygon(b, [
      g.hc,
      g.t,
      g.r,
      g.t + dy,
      g.hc + dx,
      g.t + dy,
      g.hc + dx,
      g.b - dy,
      g.r,
      g.b - dy,
      g.hc,
      g.b,
      g.l,
      g.b - dy,
      g.hc - dx,
      g.b - dy,
      g.hc - dx,
      g.t + dy,
      g.l,
      g.t + dy,
    ]);
  },
  'quadArrow': (b, g) {
    final sw = g.ss * g.a('adj1', 22500, 0, 50000) / 200000;
    final hw = g.ss * g.a('adj2', 22500, 0, 50000) / 100000;
    final hl = g.ss * g.a('adj3', 22500, 0, 50000) / 100000;
    polygon(b, [
      g.hc,
      g.t,
      g.hc + hw,
      g.t + hl,
      g.hc + sw,
      g.t + hl,
      g.hc + sw,
      g.vc - sw,
      g.r - hl,
      g.vc - sw,
      g.r - hl,
      g.vc - hw,
      g.r,
      g.vc,
      g.r - hl,
      g.vc + hw,
      g.r - hl,
      g.vc + sw,
      g.hc + sw,
      g.vc + sw,
      g.hc + sw,
      g.b - hl,
      g.hc + hw,
      g.b - hl,
      g.hc,
      g.b,
      g.hc - hw,
      g.b - hl,
      g.hc - sw,
      g.b - hl,
      g.hc - sw,
      g.vc + sw,
      g.l + hl,
      g.vc + sw,
      g.l + hl,
      g.vc + hw,
      g.l,
      g.vc,
      g.l + hl,
      g.vc - hw,
      g.l + hl,
      g.vc - sw,
      g.hc - sw,
      g.vc - sw,
      g.hc - sw,
      g.t + hl,
      g.hc - hw,
      g.t + hl,
    ]);
  },
  'bentArrow': (b, g) => _bentArrow(b, g, upright: false),
  'bentUpArrow': (b, g) => _bentArrow(b, g, upright: true),
  'uturnArrow': (b, g) {
    final th = g.ss * g.a('adj1', 25000, 0, 25000) / 100000;
    final aw2 = g.ss * g.a('adj2', 25000, 0, 25000) / 100000;
    final ah = g.ss * g.a('adj3', 25000, 0, 25000) / 100000;
    var bd = g.ss * g.a('adj4', 43750, 0, 100000) / 100000;
    final tipY = g.t + g.h * g.a('adj5', 75000, 25000, 100000) / 100000;
    final xrOut = g.r - aw2 + th / 2;
    final xrIn = g.r - aw2 - th / 2;
    bd = math.max(th + 0.1, math.min(bd, (xrOut - g.l) / 2));
    final ri = math.max(0.0, bd - th);
    b.moveTo(g.l, g.b);
    b.lineTo(g.l, g.t + bd);
    arcParam(b, g.l + bd, g.t + bd, bd, bd, math.pi, math.pi / 2);
    b.lineTo(xrOut - bd, g.t);
    arcParam(b, xrOut - bd, g.t + bd, bd, bd, -math.pi / 2, math.pi / 2);
    b.lineTo(xrOut, tipY - ah);
    b.lineTo(g.r, tipY - ah);
    b.lineTo(g.r - aw2, tipY);
    b.lineTo(g.r - 2 * aw2, tipY - ah);
    b.lineTo(xrIn, tipY - ah);
    b.lineTo(xrIn, g.t + th + ri);
    if (ri > 0) arcParam(b, xrIn - ri, g.t + th + ri, ri, ri, 0, -math.pi / 2);
    b.lineTo(g.l + th + ri, g.t + th);
    if (ri > 0) {
      arcParam(
        b,
        g.l + th + ri,
        g.t + th + ri,
        ri,
        ri,
        -math.pi / 2,
        -math.pi / 2,
      );
    }
    b.lineTo(g.l + th, g.b);
    b.close();
  },
  'curvedRightArrow': (b, g) => _builders['rightArrow']!(b, g),
  'curvedLeftArrow': (b, g) => _builders['leftArrow']!(b, g),
  'curvedUpArrow': (b, g) => _builders['upArrow']!(b, g),
  'curvedDownArrow': (b, g) => _builders['downArrow']!(b, g),
  'notchedRightArrow': (b, g) {
    final dx = g.ss * g.a('adj2', 50000, 0, 100000 * g.w / g.ss) / 100000;
    final dy = g.h * g.a('adj1', 50000) / 200000;
    final x1 = g.r - dx;
    final notch = dy * 1.0;
    polygon(b, [
      g.l,
      g.vc - dy,
      x1,
      g.vc - dy,
      x1,
      g.t,
      g.r,
      g.vc,
      x1,
      g.b,
      x1,
      g.vc + dy,
      g.l,
      g.vc + dy,
      g.l + notch,
      g.vc,
    ]);
  },
  // --- callouts -----------------------------------------------------------------
  'wedgeRectCallout': (b, g) => _wedge(b, g, rounded: false),
  'wedgeRoundRectCallout': (b, g) => _wedge(b, g, rounded: true),
  'wedgeEllipseCallout': (b, g) {
    final dx = g.w * g.a('adj1', -20833, -1000000, 1000000) / 100000;
    final dy = g.h * g.a('adj2', 62500, -1000000, 1000000) / 100000;
    final xp = g.hc + dx, yp = g.vc + dy;
    final ang = math.atan2(dy / g.hd2, dx / g.wd2);
    const half = 0.2;
    final t0 = ang + half;
    arcParam(
      b,
      g.hc,
      g.vc,
      g.wd2,
      g.hd2,
      t0,
      2 * math.pi - 2 * half,
      move: true,
    );
    b.lineTo(xp, yp);
    b.close();
  },
  'borderCallout1': (b, g) => _lineCallout(b, g),
  'callout1': (b, g) => _lineCallout(b, g),
  'accentCallout1': (b, g) => _lineCallout(b, g),
  'accentBorderCallout1': (b, g) => _lineCallout(b, g),
  'borderCallout2': (b, g) => _lineCallout(b, g),
  'borderCallout3': (b, g) => _lineCallout(b, g),
  // --- brackets ---------------------------------------------------------------
  'leftBracket': (b, g) {
    final y = math.min(
      g.ss * g.a('adj', 8333, 0, 50000 * g.h / g.ss) / 100000,
      g.hd2,
    );
    b.moveTo(g.r, g.b);
    b.quadTo(g.l, g.b, g.l, g.b - y);
    b.lineTo(g.l, g.t + y);
    b.quadTo(g.l, g.t, g.r, g.t);
  },
  'rightBracket': (b, g) {
    final y = math.min(
      g.ss * g.a('adj', 8333, 0, 50000 * g.h / g.ss) / 100000,
      g.hd2,
    );
    b.moveTo(g.l, g.t);
    b.quadTo(g.r, g.t, g.r, g.t + y);
    b.lineTo(g.r, g.b - y);
    b.quadTo(g.r, g.b, g.l, g.b);
  },
  'bracketPair': (b, g) {
    final y = math.min(g.ss * g.a('adj', 16667, 0, 50000) / 100000, g.hd2);
    roundedPolygon(
      b,
      [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b],
      {0, 1, 2, 3},
      y,
    );
  },
  'leftBrace': (b, g) => _brace(b, g, left: true),
  'rightBrace': (b, g) => _brace(b, g, left: false),
  'bracePair': (b, g) {
    final y = math.min(g.ss * g.a('adj', 8333, 0, 25000) / 100000, g.hd2);
    roundedPolygon(
      b,
      [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b],
      {0, 1, 2, 3},
      y,
    );
  },
  // --- lines and connectors ---------------------------------------------------
  'line': (b, g) => b
    ..moveTo(g.l, g.t)
    ..lineTo(g.r, g.b),
  'lineInv': (b, g) => b
    ..moveTo(g.l, g.b)
    ..lineTo(g.r, g.t),
  'straightConnector1': (b, g) => b
    ..moveTo(g.l, g.t)
    ..lineTo(g.r, g.b),
  'bentConnector2': (b, g) => b
    ..moveTo(g.l, g.t)
    ..lineTo(g.r, g.t)
    ..lineTo(g.r, g.b),
  'bentConnector3': (b, g) {
    final x = g.l + g.w * g.a('adj1', 50000, -1000000, 2000000) / 100000;
    b
      ..moveTo(g.l, g.t)
      ..lineTo(x, g.t)
      ..lineTo(x, g.b)
      ..lineTo(g.r, g.b);
  },
  'bentConnector4': (b, g) {
    final x = g.l + g.w * g.a('adj1', 50000, -1000000, 2000000) / 100000;
    final y = g.t + g.h * g.a('adj2', 50000, -1000000, 2000000) / 100000;
    b
      ..moveTo(g.l, g.t)
      ..lineTo(x, g.t)
      ..lineTo(x, y)
      ..lineTo(g.r, y)
      ..lineTo(g.r, g.b);
  },
  'bentConnector5': (b, g) {
    final x1 = g.l + g.w * g.a('adj1', 50000, -1000000, 2000000) / 100000;
    final y2 = g.t + g.h * g.a('adj2', 50000, -1000000, 2000000) / 100000;
    final x3 = g.l + g.w * g.a('adj3', 50000, -1000000, 2000000) / 100000;
    b
      ..moveTo(g.l, g.t)
      ..lineTo(x1, g.t)
      ..lineTo(x1, y2)
      ..lineTo(x3, y2)
      ..lineTo(x3, g.b)
      ..lineTo(g.r, g.b);
  },
  'curvedConnector2': (b, g) => b
    ..moveTo(g.l, g.t)
    ..cubicTo(g.hc, g.t, g.r, g.vc, g.r, g.b),
  'curvedConnector3': (b, g) {
    final x2 = g.l + g.w * g.a('adj1', 50000, -1000000, 2000000) / 100000;
    final x1 = (g.l + x2) / 2, x3 = (g.r + x2) / 2;
    b
      ..moveTo(g.l, g.t)
      ..cubicTo(x1, g.t, x2, g.t + g.h / 4, x2, g.vc)
      ..cubicTo(x2, g.t + g.h * 3 / 4, x3, g.b, g.r, g.b);
  },
  'curvedConnector4': (b, g) {
    final x = g.l + g.w * g.a('adj1', 50000, -1000000, 2000000) / 100000;
    final y = g.t + g.h * g.a('adj2', 50000, -1000000, 2000000) / 100000;
    _smooth(b, [g.l, g.t, x, g.t, x, y, g.r, y, g.r, g.b]);
  },
  'curvedConnector5': (b, g) {
    final x1 = g.l + g.w * g.a('adj1', 50000, -1000000, 2000000) / 100000;
    final y2 = g.t + g.h * g.a('adj2', 50000, -1000000, 2000000) / 100000;
    final x3 = g.l + g.w * g.a('adj3', 50000, -1000000, 2000000) / 100000;
    _smooth(b, [g.l, g.t, x1, g.t, x1, y2, x3, y2, x3, g.b, g.r, g.b]);
  },
  // --- flow chart ---------------------------------------------------------------
  'flowChartProcess': (b, g) =>
      polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]),
  'flowChartAlternateProcess': (b, g) {
    roundedPolygon(
      b,
      [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b],
      {0, 1, 2, 3},
      g.ss / 6,
    );
  },
  'flowChartDecision': (b, g) =>
      polygon(b, [g.hc, g.t, g.r, g.vc, g.hc, g.b, g.l, g.vc]),
  'flowChartInputOutput': (b, g) => polygon(b, [
    g.l + g.w * 0.2,
    g.t,
    g.r,
    g.t,
    g.r - g.w * 0.2,
    g.b,
    g.l,
    g.b,
  ]),
  'flowChartData': (b, g) => polygon(b, [
    g.l + g.w * 0.2,
    g.t,
    g.r,
    g.t,
    g.r - g.w * 0.2,
    g.b,
    g.l,
    g.b,
  ]),
  'flowChartPredefinedProcess': (b, g) {
    polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]);
    final x1 = g.l + g.w / 8, x2 = g.r - g.w / 8;
    b
      ..moveTo(x1, g.t)
      ..lineTo(x1, g.b)
      ..moveTo(x2, g.t)
      ..lineTo(x2, g.b);
  },
  'flowChartInternalStorage': (b, g) {
    polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]);
    final x = g.l + g.w / 8, y = g.t + g.h / 8;
    b
      ..moveTo(x, g.t)
      ..lineTo(x, g.b)
      ..moveTo(g.l, y)
      ..lineTo(g.r, y);
  },
  'flowChartDocument': (b, g) {
    double x(double u) => g.l + g.w * u / 21600;
    double y(double v) => g.t + g.h * v / 21600;
    b
      ..moveTo(x(0), y(0))
      ..lineTo(x(21600), y(0))
      ..lineTo(x(21600), y(17322))
      ..cubicTo(x(10800), y(17322), x(10800), y(23922), x(0), y(20172))
      ..close();
  },
  'flowChartMultidocument': (b, g) {
    double x(double u) => g.l + g.w * u / 21600;
    double y(double v) => g.t + g.h * v / 21600;
    b
      ..moveTo(x(0), y(3600))
      ..lineTo(x(18000), y(3600))
      ..lineTo(x(18000), y(17000))
      ..cubicTo(x(9000), y(17000), x(9000), y(22000), x(0), y(19500))
      ..close()
      ..moveTo(x(3000), y(3600))
      ..lineTo(x(3000), y(1800))
      ..lineTo(x(21000), y(1800))
      ..lineTo(x(21000), y(15200))
      ..lineTo(x(18000), y(15200))
      ..moveTo(x(6000), y(1800))
      ..lineTo(x(6000), y(0))
      ..lineTo(x(21600), y(0))
      ..lineTo(x(21600), y(13400))
      ..lineTo(x(21000), y(13400));
  },
  'flowChartTerminator': (b, g) {
    roundedPolygon(
      b,
      [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b],
      {0, 1, 2, 3},
      g.h / 2,
    );
  },
  'flowChartPreparation': (b, g) => polygon(b, [
    g.l,
    g.vc,
    g.l + g.w * 0.2,
    g.t,
    g.r - g.w * 0.2,
    g.t,
    g.r,
    g.vc,
    g.r - g.w * 0.2,
    g.b,
    g.l + g.w * 0.2,
    g.b,
  ]),
  'flowChartManualInput': (b, g) =>
      polygon(b, [g.l, g.t + g.h * 0.2, g.r, g.t, g.r, g.b, g.l, g.b]),
  'flowChartManualOperation': (b, g) => polygon(b, [
    g.l,
    g.t,
    g.r,
    g.t,
    g.r - g.w * 0.2,
    g.b,
    g.l + g.w * 0.2,
    g.b,
  ]),
  'flowChartConnector': (b, g) => ellipseSub(b, g.hc, g.vc, g.wd2, g.hd2),
  'flowChartOffpageConnector': (b, g) => polygon(b, [
    g.l,
    g.t,
    g.r,
    g.t,
    g.r,
    g.t + g.h * 0.8,
    g.hc,
    g.b,
    g.l,
    g.t + g.h * 0.8,
  ]),
  'flowChartDelay': (b, g) {
    b.moveTo(g.l, g.t);
    b.lineTo(g.hc, g.t);
    arcParam(b, g.hc, g.vc, g.wd2, g.hd2, -math.pi / 2, math.pi);
    b.lineTo(g.l, g.b);
    b.close();
  },
  'flowChartDisplay': (b, g) {
    final x1 = g.l + g.w / 6, x2 = g.r - g.w / 6;
    b.moveTo(g.l, g.vc);
    b.lineTo(x1, g.t);
    b.lineTo(x2, g.t);
    arcParam(b, x2, g.vc, g.r - x2, g.hd2, -math.pi / 2, math.pi);
    b.lineTo(x1, g.b);
    b.close();
  },
  'flowChartExtract': (b, g) => polygon(b, [g.hc, g.t, g.r, g.b, g.l, g.b]),
  'flowChartMerge': (b, g) => polygon(b, [g.l, g.t, g.r, g.t, g.hc, g.b]),
  'flowChartCollate': (b, g) =>
      polygon(b, [g.l, g.t, g.r, g.t, g.l, g.b, g.r, g.b]),
  'flowChartSort': (b, g) {
    polygon(b, [g.hc, g.t, g.r, g.vc, g.hc, g.b, g.l, g.vc]);
    b
      ..moveTo(g.l, g.vc)
      ..lineTo(g.r, g.vc);
  },
  'flowChartSummingJunction': (b, g) {
    ellipseSub(b, g.hc, g.vc, g.wd2, g.hd2);
    final dx = g.wd2 * math.sqrt(0.5), dy = g.hd2 * math.sqrt(0.5);
    b
      ..moveTo(g.hc - dx, g.vc - dy)
      ..lineTo(g.hc + dx, g.vc + dy)
      ..moveTo(g.hc + dx, g.vc - dy)
      ..lineTo(g.hc - dx, g.vc + dy);
  },
  'flowChartOr': (b, g) {
    ellipseSub(b, g.hc, g.vc, g.wd2, g.hd2);
    b
      ..moveTo(g.hc, g.t)
      ..lineTo(g.hc, g.b)
      ..moveTo(g.l, g.vc)
      ..lineTo(g.r, g.vc);
  },
  'flowChartMagneticDisk': (b, g) => _can(b, g, 33333),
  'flowChartPunchedCard': (b, g) => polygon(b, [
    g.l + g.w * 0.2,
    g.t,
    g.r,
    g.t,
    g.r,
    g.b,
    g.l,
    g.b,
    g.l,
    g.t + g.h * 0.2,
  ]),
  'flowChartPunchedTape': (b, g) {
    b.moveTo(g.l, g.t + g.h * 0.1);
    b.cubicTo(
      g.l + g.w * 0.25,
      g.t - g.h * 0.1,
      g.l + g.w * 0.25,
      g.t + g.h * 0.2,
      g.hc,
      g.t + g.h * 0.1,
    );
    b.cubicTo(
      g.l + g.w * 0.75,
      g.t,
      g.l + g.w * 0.75,
      g.t + g.h * 0.2,
      g.r,
      g.t + g.h * 0.1,
    );
    b.lineTo(g.r, g.b - g.h * 0.1);
    b.cubicTo(
      g.l + g.w * 0.75,
      g.b + g.h * 0.1,
      g.l + g.w * 0.75,
      g.b - g.h * 0.2,
      g.hc,
      g.b - g.h * 0.1,
    );
    b.cubicTo(
      g.l + g.w * 0.25,
      g.b,
      g.l + g.w * 0.25,
      g.b - g.h * 0.2,
      g.l,
      g.b - g.h * 0.1,
    );
    b.close();
  },
  // --- math ---------------------------------------------------------------------
  'mathPlus': (b, g) {
    final t = g.ss * g.a('adj1', 23520, 0, 73490) / 200000;
    final dx = g.w * 0.5 * 0.735, dy = g.h * 0.5 * 0.735;
    polygon(b, [
      g.hc - t,
      g.vc - dy,
      g.hc + t,
      g.vc - dy,
      g.hc + t,
      g.vc - t,
      g.hc + dx,
      g.vc - t,
      g.hc + dx,
      g.vc + t,
      g.hc + t,
      g.vc + t,
      g.hc + t,
      g.vc + dy,
      g.hc - t,
      g.vc + dy,
      g.hc - t,
      g.vc + t,
      g.hc - dx,
      g.vc + t,
      g.hc - dx,
      g.vc - t,
      g.hc - t,
      g.vc - t,
    ]);
  },
  'mathMinus': (b, g) {
    final t = g.h * g.a('adj1', 23520, 0, 100000) / 200000;
    final dx = g.w * 0.5 * 0.735;
    polygon(b, [
      g.hc - dx,
      g.vc - t,
      g.hc + dx,
      g.vc - t,
      g.hc + dx,
      g.vc + t,
      g.hc - dx,
      g.vc + t,
    ]);
  },
  'mathEqual': (b, g) {
    final t = g.h * g.a('adj1', 23520, 0, 50000) / 200000;
    final gap = g.h * g.a('adj2', 11760, 0, 100000) / 200000;
    final dx = g.w * 0.5 * 0.735;
    for (final s in [-1.0, 1.0]) {
      final cy = g.vc + s * (gap + t);
      polygon(b, [
        g.hc - dx,
        cy - t,
        g.hc + dx,
        cy - t,
        g.hc + dx,
        cy + t,
        g.hc - dx,
        cy + t,
      ]);
    }
  },
  'mathMultiply': (b, g) {
    final t = g.ss * g.a('adj1', 23520, 0, 51965) / 100000 / 2;
    final dx = g.wd2 * 0.8, dy = g.hd2 * 0.8;
    // One X outline: two crossing bars of half-thickness [t] at 45 degrees.
    final k = t * math.sqrt(2) / 2;
    polygon(b, [
      g.hc, g.vc - 2 * k, //
      g.hc + dx - 2 * k, g.vc - dy, //
      g.hc + dx, g.vc - dy + 2 * k, //
      g.hc + 2 * k, g.vc, //
      g.hc + dx, g.vc + dy - 2 * k, //
      g.hc + dx - 2 * k, g.vc + dy, //
      g.hc, g.vc + 2 * k, //
      g.hc - dx + 2 * k, g.vc + dy, //
      g.hc - dx, g.vc + dy - 2 * k, //
      g.hc - 2 * k, g.vc, //
      g.hc - dx, g.vc - dy + 2 * k, //
      g.hc - dx + 2 * k, g.vc - dy, //
    ]);
  },
};

void _roundCorners(PathBuilder b, _Geo g, List<double> r) {
  // r: top-left, top-right, bottom-right, bottom-left.
  final tl = r[0], tr = r[1], br = r[2], bl = r[3];
  b.moveTo(g.l, g.t + tl);
  if (tl > 0) arcParam(b, g.l + tl, g.t + tl, tl, tl, math.pi, math.pi / 2);
  b.lineTo(g.r - tr, g.t);
  if (tr > 0) {
    arcParam(b, g.r - tr, g.t + tr, tr, tr, -math.pi / 2, math.pi / 2);
  }
  b.lineTo(g.r, g.b - br);
  if (br > 0) arcParam(b, g.r - br, g.b - br, br, br, 0, math.pi / 2);
  b.lineTo(g.l + bl, g.b);
  if (bl > 0) arcParam(b, g.l + bl, g.b - bl, bl, bl, math.pi / 2, math.pi / 2);
  b.close();
}

void _regular(
  PathBuilder b,
  _Geo g,
  int n,
  double hf,
  double vf, {
  double start = -90,
}) {
  final swd2 = g.wd2 * hf / 100000, shd2 = g.hd2 * vf / 100000;
  final cy = g.vc * 0 + g.t + g.h * 0.5 * vf / 100000;
  final pts = <double>[];
  for (var i = 0; i < n; i++) {
    final a = (start + i * 360 / n) * math.pi / 180;
    pts
      ..add(g.hc + swd2 * math.cos(a))
      ..add(cy + shd2 * math.sin(a));
  }
  polygon(b, pts);
}

void _star(PathBuilder b, _Geo g, int n, double adj, double hf, double vf) {
  final swd2 = g.wd2 * hf / 100000, shd2 = g.hd2 * vf / 100000;
  final cy = g.t + g.h * 0.5 * vf / 100000;
  final ratio = adj / 50000;
  final pts = <double>[];
  for (var i = 0; i < n * 2; i++) {
    final a = (-90 + i * 180 / n) * math.pi / 180;
    final k = i.isEven ? 1.0 : ratio;
    pts
      ..add(g.hc + swd2 * k * math.cos(a))
      ..add(cy + shd2 * k * math.sin(a));
  }
  polygon(b, pts);
}

void _can(PathBuilder b, _Geo g, double adj) {
  final y1 = g.ss * adj / 200000;
  final y3 = g.b - y1;
  // Body: top ellipse back edge, sides, bottom ellipse front edge.
  b.moveTo(g.l, g.t + y1);
  arcParam(b, g.hc, g.t + y1, g.wd2, y1, math.pi, math.pi);
  b.lineTo(g.r, y3);
  arcParam(b, g.hc, y3, g.wd2, y1, 0, math.pi);
  b.close();
  // The visible rim of the lid.
  b.moveTo(g.l, g.t + y1);
  arcParam(b, g.hc, g.t + y1, g.wd2, y1, math.pi, -math.pi);
}

void _bentArrow(PathBuilder b, _Geo g, {required bool upright}) {
  final th = g.ss * g.a('adj1', 25000, 0, 100000) / 100000;
  final aw2 = g.ss * g.a('adj2', 25000, 0, 50000) / 100000;
  final ah = g.ss * g.a('adj3', 25000, 0, 50000) / 100000;
  final bd = math.min(
    g.ss * g.a('adj4', 43750, 0, 100000) / 100000,
    math.min(g.w, g.h),
  );
  final dh2 = aw2 - th / 2;
  if (!upright) {
    final bw = g.r - ah;
    b.moveTo(g.l, g.b);
    b.lineTo(g.l, g.t + dh2 + bd);
    b.quadTo(g.l, g.t + dh2, g.l + bd, g.t + dh2);
    b.lineTo(bw, g.t + dh2);
    b.lineTo(bw, g.t);
    b.lineTo(g.r, g.t + aw2);
    b.lineTo(bw, g.t + 2 * aw2);
    b.lineTo(bw, g.t + dh2 + th);
    b.lineTo(g.l + th + math.max(0.0, bd - th), g.t + dh2 + th);
    b.quadTo(
      g.l + th,
      g.t + dh2 + th,
      g.l + th,
      g.t + dh2 + th + math.max(0.0, bd - th),
    );
    b.lineTo(g.l + th, g.b);
    b.close();
  } else {
    // Rotate the arrow: vertical shaft on the right, head pointing up.
    final bh = g.t + ah;
    b.moveTo(g.l, g.b);
    b.lineTo(g.r - dh2 - bd, g.b);
    b.quadTo(g.r - dh2, g.b, g.r - dh2, g.b - bd);
    b.lineTo(g.r - dh2, bh);
    b.lineTo(g.r, bh);
    b.lineTo(g.r - aw2, g.t);
    b.lineTo(g.r - 2 * aw2, bh);
    b.lineTo(g.r - dh2 - th, bh);
    b.lineTo(g.r - dh2 - th, g.b - th - math.max(0.0, bd - th));
    b.quadTo(
      g.r - dh2 - th,
      g.b - th,
      g.r - dh2 - th - math.max(0.0, bd - th),
      g.b - th,
    );
    b.lineTo(g.l, g.b - th);
    b.close();
  }
}

void _wedge(PathBuilder b, _Geo g, {required bool rounded}) {
  final dxPos = g.w * g.a('adj1', -20833, -1000000, 1000000) / 100000;
  final dyPos = g.h * g.a('adj2', 62500, -1000000, 1000000) / 100000;
  final xPos = g.hc + dxPos, yPos = g.vc + dyPos;
  final dq = dxPos * g.h / math.max(g.w, 1e-6);
  final dz = dyPos.abs() - dq.abs();
  final x1 = g.l + g.w * (dxPos > 0 ? 7 : 2) / 12;
  final x2 = g.l + g.w * (dxPos > 0 ? 10 : 5) / 12;
  final y1 = g.t + g.h * (dyPos > 0 ? 7 : 2) / 12;
  final y2 = g.t + g.h * (dyPos > 0 ? 10 : 5) / 12;
  final t1 = dxPos > 0 ? g.l : xPos;
  final xl = dz > 0 ? g.l : t1;
  final t2 = dyPos > 0 ? x1 : xPos;
  final xt = dz > 0 ? t2 : x1;
  final t3 = dxPos > 0 ? xPos : g.r;
  final xr = dz > 0 ? g.r : t3;
  final t4 = dyPos > 0 ? xPos : x1;
  final xb = dz > 0 ? t4 : x1;
  final t5 = dxPos > 0 ? y1 : yPos;
  final yl = dz > 0 ? y1 : t5;
  final t6 = dyPos > 0 ? g.t : yPos;
  final yt = dz > 0 ? t6 : g.t;
  final t7 = dxPos > 0 ? yPos : y1;
  final yr = dz > 0 ? y1 : t7;
  final t8 = dyPos > 0 ? yPos : g.b;
  final yb = dz > 0 ? t8 : g.b;
  final pts = <double>[
    g.l, g.t, // 0
    x1, g.t,
    xt, yt,
    x2, g.t,
    g.r, g.t, // 4
    g.r, y1,
    xr, yr,
    g.r, y2,
    g.r, g.b, // 8
    x2, g.b,
    xb, yb,
    x1, g.b,
    g.l, g.b, // 12
    g.l, y2,
    xl, yl,
    g.l, y1,
  ];
  if (rounded) {
    final r = g.ss * g.a('adj3', 16667, 0, 50000) / 100000;
    roundedPolygon(b, pts, {0, 4, 8, 12}, r);
  } else {
    polygon(b, pts);
  }
}

void _lineCallout(PathBuilder b, _Geo g) {
  polygon(b, [g.l, g.t, g.r, g.t, g.r, g.b, g.l, g.b]);
  final y1 = g.t + g.h * g.a('adj1', 18750, -1000000, 1000000) / 100000;
  final x1 = g.l + g.w * g.a('adj2', -8333, -1000000, 1000000) / 100000;
  final y2 = g.t + g.h * g.a('adj3', 112500, -1000000, 1000000) / 100000;
  final x2 = g.l + g.w * g.a('adj4', -38333, -1000000, 1000000) / 100000;
  b
    ..moveTo(x1, y1)
    ..lineTo(x2, y2);
}

void _brace(PathBuilder b, _Geo g, {required bool left}) {
  final y1 = math.min(g.ss * g.a('adj1', 8333, 0, 25000) / 100000, g.hd2 / 2);
  final yc = g.t + g.h * g.a('adj2', 50000) / 100000;
  final xs = left ? g.r : g.l; // outer end x
  final xe = left ? g.l : g.r; // tip x
  final xm = g.hc;
  b.moveTo(xs, g.t);
  b.quadTo(xm, g.t, xm, g.t + y1);
  b.lineTo(xm, yc - y1);
  b.quadTo(xm, yc, xe, yc);
  b.quadTo(xm, yc, xm, yc + y1);
  b.lineTo(xm, g.b - y1);
  b.quadTo(xm, g.b, xs, g.b);
}

/// An open polyline through [pts] with its interior vertices smoothed
/// (curved connectors 4 and 5).
void _smooth(PathBuilder b, List<double> pts) {
  final n = pts.length ~/ 2;
  b.moveTo(pts[0], pts[1]);
  for (var i = 1; i < n - 1; i++) {
    final mx0 = (pts[(i - 1) * 2] + pts[i * 2]) / 2;
    final my0 = (pts[(i - 1) * 2 + 1] + pts[i * 2 + 1]) / 2;
    final mx1 = (pts[i * 2] + pts[(i + 1) * 2]) / 2;
    final my1 = (pts[i * 2 + 1] + pts[(i + 1) * 2 + 1]) / 2;
    b.lineTo(mx0, my0);
    b.quadTo(pts[i * 2], pts[i * 2 + 1], mx1, my1);
  }
  b.lineTo(pts[(n - 1) * 2], pts[(n - 1) * 2 + 1]);
}
