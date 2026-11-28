import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../../../model/path_data.dart';

/// Builds a shape path for OOXML preset geometry names (bounds in points) as
/// sendable [PathData].
PathData presetPath(
  String? preset,
  Rect bounds, {
  Map<String, double> adjust = const {},
}) {
  final name = preset ?? 'rect';
  switch (name) {
    case 'rect':
    case 'flowChartProcess':
    case 'plainText':
      return PathData.rect(bounds);
    case 'roundRect':
      return _roundRect(bounds, adjust);
    case 'ellipse':
    case 'oval':
      return PathData.oval(bounds);
    case 'triangle':
      return _triangle(bounds);
    case 'rtTriangle':
      return _rightTriangle(bounds);
    case 'diamond':
      return _diamond(bounds);
    case 'rightArrow':
    case 'arrow':
      return _rightArrow(bounds);
    case 'line':
      return _line(bounds);
    default:
      return PathData.rect(bounds);
  }
}

PathData _roundRect(Rect r, Map<String, double> adjust) {
  final adj = adjust['adj'] ?? 16667;
  final radius = math.min(r.width, r.height) * (adj / 100000.0) * 0.5;
  return PathData.roundRect(r, radius);
}

PathData _triangle(Rect r) =>
    (PathBuilder()
          ..moveTo(r.left + r.width / 2, r.top)
          ..lineTo(r.right, r.bottom)
          ..lineTo(r.left, r.bottom)
          ..close())
        .build();

PathData _rightTriangle(Rect r) =>
    (PathBuilder()
          ..moveTo(r.left, r.top)
          ..lineTo(r.right, r.bottom)
          ..lineTo(r.left, r.bottom)
          ..close())
        .build();

PathData _diamond(Rect r) {
  final cx = r.left + r.width / 2;
  final cy = r.top + r.height / 2;
  return (PathBuilder()
        ..moveTo(cx, r.top)
        ..lineTo(r.right, cy)
        ..lineTo(cx, r.bottom)
        ..lineTo(r.left, cy)
        ..close())
      .build();
}

PathData _rightArrow(Rect r) {
  final shaftH = r.height * 0.5;
  final headW = r.width * 0.35;
  final shaftTop = r.top + (r.height - shaftH) / 2;
  final shaftBot = shaftTop + shaftH;
  final shaftRight = r.right - headW;
  return (PathBuilder()
        ..moveTo(r.left, shaftTop)
        ..lineTo(shaftRight, shaftTop)
        ..lineTo(shaftRight, r.top)
        ..lineTo(r.right, r.top + r.height / 2)
        ..lineTo(shaftRight, r.bottom)
        ..lineTo(shaftRight, shaftBot)
        ..lineTo(r.left, shaftBot)
        ..close())
      .build();
}

PathData _line(Rect r) =>
    PathData.line(r.left, r.top + r.height / 2, r.right, r.top + r.height / 2);
