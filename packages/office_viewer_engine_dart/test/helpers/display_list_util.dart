import 'dart:ui';

import 'package:flutter/widgets.dart' show MatrixUtils, Matrix4;
import 'package:office_viewer_engine_dart/office_viewer_engine_dart.dart';

/// Bounds (in page space) of every [FillPathOp], after applying the stack of
/// [PushTransformOp] matrices — i.e. where the shape really lands.
List<Rect> filledPathBounds(DisplayList list) {
  final stack = <Matrix4>[Matrix4.identity()];
  final out = <Rect>[];
  for (final op in list.ops) {
    switch (op) {
      case PushTransformOp(:final matrix):
        stack.add(stack.last.multiplied(Matrix4.fromFloat64List(matrix)));
      case PopTransformOp():
        stack.removeLast();
      case FillPathOp(:final path):
        out.add(MatrixUtils.transformRect(stack.last, path.getBounds()));
      default:
        break;
    }
  }
  return out;
}
