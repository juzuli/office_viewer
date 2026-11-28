import 'dart:ui';

import 'package:flutter/widgets.dart' show MatrixUtils, Matrix4;
import 'package:office_viewer/src/engines/office/model/style.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

/// A [TextOp] with its box in page space (group transforms applied).
class PlacedText {
  PlacedText(this.op, this.rect);

  final TextOp op;
  final Rect rect;

  String get text => op.block.plainText;
  TextAlign get align => op.block.paras.first.style.alignment;
  ComputedRunStyle get run => op.block.paras.first.firstStyle;
  bool get underline => run.underline;
}

/// Every text of [list] in page space, charts expanded into their labels.
List<PlacedText> placedTexts(DisplayList list) {
  final out = <PlacedText>[];
  void walk(List<DisplayOp> ops, Matrix4 m) {
    for (final op in ops) {
      switch (op) {
        case GroupOp(:final children, :final transform):
          walk(
            children,
            transform == null
                ? m
                : m.multiplied(Matrix4.fromFloat64List(transform)),
          );
        case TextOp(:final bounds):
          out.add(PlacedText(op, MatrixUtils.transformRect(m, bounds)));
        case ChartOp(:final model, :final bounds):
          walk(
            const ChartPainter().paint(model, bounds.size),
            m.multiplied(Matrix4.translationValues(bounds.left, bounds.top, 0)),
          );
        case FillRectOp():
        case PathOp():
        case ImageOp():
          break;
      }
    }
  }

  walk(list.ops, Matrix4.identity());
  return out;
}

PlacedText textContaining(DisplayList list, String needle) =>
    placedTexts(list).firstWhere((t) => t.text.contains(needle));

/// Bounds (in page space) of every filled [PathOp], after the group
/// transforms: where the shape really lands.
List<Rect> filledPathBounds(DisplayList list) {
  final out = <Rect>[];
  void walk(List<DisplayOp> ops, Matrix4 m) {
    for (final op in ops) {
      switch (op) {
        case GroupOp(:final children, :final transform):
          walk(
            children,
            transform == null
                ? m
                : m.multiplied(Matrix4.fromFloat64List(transform)),
          );
        case PathOp(:final path, :final paint):
          if (paint.fill != null) {
            out.add(MatrixUtils.transformRect(m, path.bounds));
          }
        case FillRectOp():
        case TextOp():
        case ImageOp():
        case ChartOp():
          break;
      }
    }
  }

  walk(list.ops, Matrix4.identity());
  return out;
}
