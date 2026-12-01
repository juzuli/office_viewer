import 'dart:ui';

import '../model/display_list.dart';

/// Strokes a dashed copy of [source]: alternating on / off lengths from
/// [pattern] (points, at least two entries), restarting on every contour.
Path dashPath(Path source, List<double> pattern) {
  final p = [for (final d in pattern) d <= 0 ? 0.01 : d];
  if (p.length.isOdd) p.addAll(p);
  final out = Path();
  for (final metric in source.computeMetrics()) {
    var dist = 0.0;
    var i = 0;
    var guard = 0;
    while (dist < metric.length && guard++ < 20000) {
      final on = i.isEven;
      final next = dist + p[i % p.length];
      if (on) {
        out.addPath(
          metric.extractPath(dist, next.clamp(0.0, metric.length)),
          Offset.zero,
        );
      }
      dist = next;
      i++;
    }
  }
  return out;
}

/// Fills [path] with [spec]: the background colour, then the preset's
/// foreground marks clipped to the path. Marks are 1 pt wide on a 4 pt grid.
void paintPattern(Canvas canvas, Path path, PatternPaint spec, Rect bounds) {
  canvas.save();
  canvas.clipPath(path);
  canvas.drawRect(bounds, Paint()..color = spec.background);
  final fg = Paint()
    ..color = spec.foreground
    ..strokeWidth = 1
    ..style = PaintingStyle.stroke
    ..isAntiAlias = true;
  final dot = Paint()..color = spec.foreground;
  final name = spec.preset;
  const cell = 4.0;

  void lines(double dx, double dy, double step, {double width = 1}) {
    fg.strokeWidth = width;
    // Lines of direction (dx, dy) spaced [step] apart over the bounds.
    final w = bounds.width, h = bounds.height;
    if (dy == 0) {
      for (var y = bounds.top; y <= bounds.bottom; y += step) {
        canvas.drawLine(Offset(bounds.left, y), Offset(bounds.right, y), fg);
      }
    } else if (dx == 0) {
      for (var x = bounds.left; x <= bounds.right; x += step) {
        canvas.drawLine(Offset(x, bounds.top), Offset(x, bounds.bottom), fg);
      }
    } else {
      final slope = dy / dx; // +1 down-right, -1 up-right
      for (var k = -h; k <= w; k += step * 1.4142) {
        final x0 = bounds.left + k;
        if (slope > 0) {
          canvas.drawLine(
            Offset(x0, bounds.top),
            Offset(x0 + h, bounds.top + h),
            fg,
          );
        } else {
          canvas.drawLine(
            Offset(x0, bounds.bottom),
            Offset(x0 + h, bounds.bottom - h),
            fg,
          );
        }
      }
    }
  }

  void dots(double fraction) {
    // Ordered dots: [fraction] of the cells carry a 1 pt dot.
    final per = fraction <= 0.12
        ? 4
        : fraction <= 0.3
        ? 2
        : 1;
    var n = 0;
    for (var y = bounds.top; y < bounds.bottom; y += cell / 2) {
      for (var x = bounds.left; x < bounds.right; x += cell / 2) {
        n++;
        if (fraction >= 0.5 || n % per == 0) {
          canvas.drawRect(Rect.fromLTWH(x, y, 1, 1), dot);
        }
      }
    }
  }

  final pct = RegExp(r'^pct(\d+)$').firstMatch(name);
  if (pct != null) {
    dots(int.parse(pct.group(1)!) / 100);
  } else if (name.contains('Horz')) {
    lines(
      1,
      0,
      name.startsWith('dk') ? 2 : cell,
      width: name.startsWith('dk') ? 1.5 : 1,
    );
  } else if (name.contains('Vert')) {
    lines(
      0,
      1,
      name.startsWith('dk') ? 2 : cell,
      width: name.startsWith('dk') ? 1.5 : 1,
    );
  } else if (name.contains('UpDiag')) {
    lines(1, -1, name.startsWith('w') ? cell * 1.5 : cell);
  } else if (name.contains('DnDiag')) {
    lines(1, 1, name.startsWith('w') ? cell * 1.5 : cell);
  } else if (name == 'cross' || name.contains('Grid')) {
    lines(1, 0, cell * 2);
    lines(0, 1, cell * 2);
  } else if (name == 'diagCross' || name == 'smCheck' || name == 'lgCheck') {
    lines(1, 1, cell * 2);
    lines(1, -1, cell * 2);
  } else if (name.contains('Dot') || name.contains('Confetti')) {
    dots(0.25);
  } else {
    dots(0.5);
  }
  canvas.restore();
}
