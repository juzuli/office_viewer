import 'dart:math' as math;

import '../../../model/path_data.dart';

/// Elliptical arcs and polygons for preset and custom geometry.

/// Appends an elliptical arc about ([cx], [cy]) with radii ([rx], [ry]) from
/// the **parametric** angle [t0] sweeping [sweep] (radians, clockwise on
/// screen = positive), as cubic segments. When [move] is true the path first
/// moves to the arc's start, otherwise it continues from the current point
/// (which must be the arc's start).
@pragma('vm:never-inline')
void arcParam(
  PathBuilder b,
  double cx,
  double cy,
  double rx,
  double ry,
  double t0,
  double sweep, {
  bool move = false,
}) {
  if (rx <= 0 || ry <= 0 || sweep == 0) return;
  final n = math.max(1, (sweep.abs() / (math.pi / 2)).ceil());
  final step = sweep / n;
  final k = 4 / 3 * math.tan(step / 4);
  var t = t0;
  if (move) b.moveTo(cx + rx * math.cos(t), cy + ry * math.sin(t));
  for (var i = 0; i < n; i++) {
    final t1 = t + step;
    final x0 = cx + rx * math.cos(t), y0 = cy + ry * math.sin(t);
    final x1 = cx + rx * math.cos(t1), y1 = cy + ry * math.sin(t1);
    final dx0 = -rx * math.sin(t), dy0 = ry * math.cos(t);
    final dx1 = -rx * math.sin(t1), dy1 = ry * math.cos(t1);
    b.cubicTo(x0 + k * dx0, y0 + k * dy0, x1 - k * dx1, y1 - k * dy1, x1, y1);
    t = t1;
  }
}

/// Converts a **visual** angle (as in OOXML `stAng`: the direction from the
/// centre to the point, clockwise from +x) to the ellipse's parametric angle.
double visualToParam(double angle, double rx, double ry) =>
    math.atan2(rx * math.sin(angle), ry * math.cos(angle));

/// An elliptical arc by visual angles ([start], [sweep] in radians); the
/// sweep is carried over to parametric angles unchanged in sign and extent.
@pragma('vm:never-inline')
void arcVisual(
  PathBuilder b,
  double cx,
  double cy,
  double rx,
  double ry,
  double start,
  double sweep, {
  bool move = false,
}) {
  if (sweep.abs() < 1e-9) return;
  final t0 = visualToParam(start, rx, ry);
  var t1 = visualToParam(start + sweep, rx, ry);
  // Keep the sweep direction and unwrap to the right number of turns.
  var ds = t1 - t0;
  if (sweep >= 0) {
    while (ds < 0) {
      ds += 2 * math.pi;
    }
    while (ds - 2 * math.pi >= 0 && sweep < 2 * math.pi - 1e-9) {
      ds -= 2 * math.pi;
    }
    if (sweep >= 2 * math.pi - 1e-9) ds = sweep;
  } else {
    while (ds > 0) {
      ds -= 2 * math.pi;
    }
    if (sweep <= -2 * math.pi + 1e-9) ds = sweep;
  }
  t1 = t0 + ds;
  arcParam(b, cx, cy, rx, ry, t0, ds, move: move);
}

/// A closed polygon through [pts] (`x0, y0, x1, y1, …`).
@pragma('vm:never-inline')
void polygon(PathBuilder b, List<double> pts) {
  if (pts.length < 4) return;
  b.moveTo(pts[0], pts[1]);
  for (var i = 2; i + 1 < pts.length; i += 2) {
    b.lineTo(pts[i], pts[i + 1]);
  }
  b.close();
}

/// A closed ellipse subpath.
@pragma('vm:never-inline')
void ellipseSub(
  PathBuilder b,
  double cx,
  double cy,
  double rx,
  double ry, {
  bool reverse = false,
}) {
  arcParam(
    b,
    cx,
    cy,
    rx,
    ry,
    0,
    reverse ? -2 * math.pi : 2 * math.pi,
    move: true,
  );
  b.close();
}

/// A closed polygon whose vertices listed in [rounded] are rounded with
/// [radius] (each vertex's two edges are trimmed and joined by a quadratic).
@pragma('vm:never-inline')
void roundedPolygon(
  PathBuilder b,
  List<double> pts,
  Set<int> rounded,
  double radius,
) {
  final n = pts.length ~/ 2;
  if (n < 3) return;
  double px(int i) => pts[(i % n) * 2];
  double py(int i) => pts[(i % n) * 2 + 1];
  (double, double) toward(int from, int to, double d) {
    final dx = px(to) - px(from), dy = py(to) - py(from);
    final len = math.sqrt(dx * dx + dy * dy);
    if (len == 0) return (px(from), py(from));
    final t = math.min(d, len / 2) / len;
    return (px(from) + dx * t, py(from) + dy * t);
  }

  var started = false;
  for (var i = 0; i < n; i++) {
    if (rounded.contains(i)) {
      final (ax, ay) = toward(i, i - 1 + n, radius);
      final (bx, by) = toward(i, i + 1, radius);
      if (!started) {
        b.moveTo(ax, ay);
        started = true;
      } else {
        b.lineTo(ax, ay);
      }
      b.quadTo(px(i), py(i), bx, by);
    } else {
      if (!started) {
        b.moveTo(px(i), py(i));
        started = true;
      } else {
        b.lineTo(px(i), py(i));
      }
    }
  }
  b.close();
}
