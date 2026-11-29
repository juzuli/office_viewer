import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

/// Path commands, stored as ints in [PathData.verbs].
abstract final class PathVerb {
  static const int moveTo = 0; // 2 coords
  static const int lineTo = 1; // 2 coords
  static const int quadTo = 2; // 4 coords
  static const int cubicTo = 3; // 6 coords
  static const int close = 4; // 0 coords
}

/// A vector path as plain typed data: sendable between isolates and free of
/// `dart:ui` objects. The UI isolate turns it into a `ui.Path` lazily (see
/// `paint/prepared_part.dart`).
class PathData {
  PathData(this.verbs, this.coords);

  /// A rectangle.
  factory PathData.rect(Rect r) =>
      (PathBuilder()
            ..moveTo(r.left, r.top)
            ..lineTo(r.right, r.top)
            ..lineTo(r.right, r.bottom)
            ..lineTo(r.left, r.bottom)
            ..close())
          .build();

  /// An axis-aligned ellipse inscribed in [r] (four cubic arcs).
  factory PathData.oval(Rect r) {
    const k = 0.5522847498307936;
    final cx = r.center.dx, cy = r.center.dy;
    final rx = r.width / 2, ry = r.height / 2;
    return (PathBuilder()
          ..moveTo(cx + rx, cy)
          ..cubicTo(cx + rx, cy + ry * k, cx + rx * k, cy + ry, cx, cy + ry)
          ..cubicTo(cx - rx * k, cy + ry, cx - rx, cy + ry * k, cx - rx, cy)
          ..cubicTo(cx - rx, cy - ry * k, cx - rx * k, cy - ry, cx, cy - ry)
          ..cubicTo(cx + rx * k, cy - ry, cx + rx, cy - ry * k, cx + rx, cy)
          ..close())
        .build();
  }

  /// A rounded rectangle with circular corners of [radius].
  factory PathData.roundRect(Rect r, double radius) {
    final rad = math.max(
      0.0,
      math.min(radius, math.min(r.width, r.height) / 2),
    );
    if (rad <= 0) return PathData.rect(r);
    const k = 0.5522847498307936;
    final c = rad * k;
    return (PathBuilder()
          ..moveTo(r.left + rad, r.top)
          ..lineTo(r.right - rad, r.top)
          ..cubicTo(
            r.right - rad + c,
            r.top,
            r.right,
            r.top + rad - c,
            r.right,
            r.top + rad,
          )
          ..lineTo(r.right, r.bottom - rad)
          ..cubicTo(
            r.right,
            r.bottom - rad + c,
            r.right - rad + c,
            r.bottom,
            r.right - rad,
            r.bottom,
          )
          ..lineTo(r.left + rad, r.bottom)
          ..cubicTo(
            r.left + rad - c,
            r.bottom,
            r.left,
            r.bottom - rad + c,
            r.left,
            r.bottom - rad,
          )
          ..lineTo(r.left, r.top + rad)
          ..cubicTo(
            r.left,
            r.top + rad - c,
            r.left + rad - c,
            r.top,
            r.left + rad,
            r.top,
          )
          ..close())
        .build();
  }

  /// A straight line.
  factory PathData.line(double x0, double y0, double x1, double y1) =>
      (PathBuilder()
            ..moveTo(x0, y0)
            ..lineTo(x1, y1))
          .build();

  final Uint8List verbs;
  final Float64List coords;

  bool get isEmpty => verbs.isEmpty;

  /// Bounds of all points, control points included (a conservative cull box).
  Rect get bounds {
    if (coords.length < 2) return Rect.zero;
    var l = coords[0], t = coords[1], r = l, b = t;
    for (var i = 2; i + 1 < coords.length; i += 2) {
      final x = coords[i], y = coords[i + 1];
      if (x < l) l = x;
      if (x > r) r = x;
      if (y < t) t = y;
      if (y > b) b = y;
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// Bytes held, for cache accounting.
  int get byteSize => verbs.lengthInBytes + coords.lengthInBytes;
}

/// Builds a [PathData].
// The path verbs are never inlined: the preset shapes alone call them from
// some 180 builders, and inlined list growth in each cost far more code than
// a call costs time.
class PathBuilder {
  final List<int> _verbs = [];
  final List<double> _coords = [];

  @pragma('vm:never-inline')
  void moveTo(double x, double y) {
    _verbs.add(PathVerb.moveTo);
    _coords
      ..add(x)
      ..add(y);
  }

  @pragma('vm:never-inline')
  void lineTo(double x, double y) {
    _verbs.add(PathVerb.lineTo);
    _coords
      ..add(x)
      ..add(y);
  }

  @pragma('vm:never-inline')
  void quadTo(double x1, double y1, double x, double y) {
    _verbs.add(PathVerb.quadTo);
    _coords
      ..add(x1)
      ..add(y1)
      ..add(x)
      ..add(y);
  }

  @pragma('vm:never-inline')
  void cubicTo(double x1, double y1, double x2, double y2, double x, double y) {
    _verbs.add(PathVerb.cubicTo);
    _coords
      ..add(x1)
      ..add(y1)
      ..add(x2)
      ..add(y2)
      ..add(x)
      ..add(y);
  }

  @pragma('vm:never-inline')
  void close() => _verbs.add(PathVerb.close);

  /// Appends a circular arc about ([cx], [cy]) from [start] sweeping [sweep]
  /// radians, as cubic segments (continuing from the current point).
  @pragma('vm:never-inline')
  void arc(double cx, double cy, double r, double start, double sweep) {
    final n = math.max(1, (sweep.abs() / (math.pi / 2)).ceil());
    final step = sweep / n;
    final k = 4 / 3 * math.tan(step / 4);
    var a = start;
    for (var i = 0; i < n; i++) {
      final a2 = a + step;
      final x0 = cx + r * math.cos(a), y0 = cy + r * math.sin(a);
      final x3 = cx + r * math.cos(a2), y3 = cy + r * math.sin(a2);
      cubicTo(
        x0 - k * r * math.sin(a),
        y0 + k * r * math.cos(a),
        x3 + k * r * math.sin(a2),
        y3 - k * r * math.cos(a2),
        x3,
        y3,
      );
      a = a2;
    }
  }

  PathData build() =>
      PathData(Uint8List.fromList(_verbs), Float64List.fromList(_coords));
}
