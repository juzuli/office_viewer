import 'dart:math' as math;
import 'dart:ui';

import '../model/display_list.dart';
import '../model/text_block.dart';
import 'image_store.dart';
import 'pattern_paint.dart';
import 'prepared_part.dart';
import 'visibility.dart';
import '../../../support/image_debug.dart';

/// Draws display-list ops onto a canvas from a [PreparedPart], culling by
/// bounds: groups and leaves that cannot touch the region are skipped, and
/// inside a transformed group the region is mapped into the group's space.
class DisplayListPainter {
  DisplayListPainter({required this.prepared, this.images = const {}});

  final PreparedPart prepared;

  /// Decoded images for this render, resolved beforehand (see
  /// [collectImages]); a missing or null image draws a grey placeholder.
  final Map<ImageRef, ImageLease> images;

  static const Color placeholderColor = Color(0xFFE0E0E0);

  /// Every [ImageRef] drawn in [region], with the destination width in part
  /// points, so the renderer can decode at a matching size.
  static Map<ImageRef, double> collectImages(List<DisplayOp> ops, Rect region) {
    final out = <ImageRef, double>{};
    void walk(List<DisplayOp> list, Rect r, double scale) {
      for (final op in list) {
        if (!meets(op.bounds, r)) continue;
        switch (op) {
          case GroupOp():
            final local = regionToLocal(r, op.transform);
            if (local == null) continue;
            final m = op.transform;
            final s = m == null
                ? 1.0
                : (m[0].abs() + m[1].abs()).clamp(0.01, 100);
            walk(op.children, local, scale * s);
          case ImageOp(:final image, :final dst):
            final w = dst.width * scale;
            final prev = out[image];
            if (prev == null || w > prev) out[image] = w;
          case ChartOp():
          case FillRectOp():
          case PathOp():
          case TextOp():
            break;
        }
      }
    }

    walk(ops, region, 1.0);
    return out;
  }

  void paint(Canvas canvas, List<DisplayOp> ops, Rect region) {
    for (final op in ops) {
      if (!meets(op.bounds, region)) continue;
      _paintOp(canvas, op, region);
    }
  }

  void _paintOp(Canvas canvas, DisplayOp op, Rect region) {
    switch (op) {
      case GroupOp():
        _paintGroup(canvas, op, region);
      case FillRectOp(:final rect, :final color):
        canvas.drawRect(rect, Paint()..color = color);
      case PathOp(:final path, :final paint):
        final p = prepared.pathFor(path);
        final gradient = paint.gradient;
        final pattern = paint.pattern;
        final fill = paint.fill;
        if (gradient != null) {
          canvas.drawPath(
            p,
            Paint()
              ..shader = _gradientShader(gradient)
              ..isAntiAlias = true,
          );
        } else if (pattern != null) {
          paintPattern(canvas, p, pattern, path.bounds);
        } else if (fill != null) {
          canvas.drawPath(p, Paint()..color = fill);
        }
        final stroke = paint.stroke;
        if (stroke != null && paint.strokeWidth > 0) {
          final line = Paint()
            ..color = stroke
            ..style = PaintingStyle.stroke
            ..strokeWidth = paint.strokeWidth
            ..strokeCap = switch (paint.cap) {
              'rnd' => StrokeCap.round,
              'sq' => StrokeCap.square,
              _ => StrokeCap.butt,
            }
            ..strokeJoin = switch (paint.join) {
              'round' => StrokeJoin.round,
              'bevel' => StrokeJoin.bevel,
              _ => StrokeJoin.miter,
            };
          final dash = paint.dash;
          if (dash != null && dash.isNotEmpty) {
            canvas.drawPath(
              dashPath(p, [for (final d in dash) d * paint.strokeWidth]),
              line,
            );
          } else {
            canvas.drawPath(p, line);
          }
        }
      case TextOp():
        _paintText(canvas, op);
      case ImageOp():
        _paintImage(canvas, op);
      case ChartOp():
        _paintChart(canvas, op, region);
    }
  }

  void _paintGroup(Canvas canvas, GroupOp g, Rect region) {
    final local = regionToLocal(region, g.transform);
    if (local == null) return;
    canvas.save();
    if (g.transform != null) canvas.transform(g.transform!);
    var r = local;
    if (g.clip != null) {
      canvas.clipRect(g.clip!);
      r = local.intersect(g.clip!);
    }
    final layered = g.opacity < 1.0;
    if (layered) {
      canvas.saveLayer(
        null,
        Paint()..color = Color.fromRGBO(255, 255, 255, g.opacity),
      );
    }
    paint(canvas, g.children, r);
    if (layered) canvas.restore();
    canvas.restore();
  }

  void _paintText(Canvas canvas, TextOp op) {
    final laid = prepared.layoutFor(op);
    final box = op.bounds;
    canvas.save();
    if (op.block.clip || op.block.lineRange != null) canvas.clipRect(box);
    var top = box.top;
    final spare = box.height - laid.contentHeight;
    switch (op.block.vAlign) {
      case TextVAlign.top:
        break;
      case TextVAlign.middle:
        if (spare > 0) top += spare / 2;
      case TextVAlign.bottom:
        if (spare > 0) top += spare;
    }
    for (final p in laid.paras) {
      final origin = Offset(box.left + p.dx, top + p.dy);
      canvas.drawParagraph(p.paragraph, origin);
      for (final o in p.overlays) {
        final clip = o.clip;
        if (clip != null) {
          canvas.save();
          canvas.clipRect(clip.shift(origin));
        }
        canvas.drawParagraph(o.paragraph, origin + o.offset);
        if (clip != null) canvas.restore();
      }
      final m = p.marker;
      if (m != null) {
        canvas.drawParagraph(m, Offset(box.left + p.markerDx, top + p.dy));
      }
    }
    canvas.restore();
  }

  void _paintImage(Canvas canvas, ImageOp op) {
    final image = images[op.image]?.image;
    if (image == null || imageDisposedInDebug(image)) {
      canvas.drawRect(op.dst, Paint()..color = placeholderColor);
      canvas.drawRect(
        op.dst.deflate(0.5),
        Paint()
          ..color = const Color(0xFFBDBDBD)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
      return;
    }
    final crop = op.srcCrop;
    final iw = image.width.toDouble(), ih = image.height.toDouble();
    final src = crop == null
        ? Rect.fromLTWH(0, 0, iw, ih)
        : Rect.fromLTRB(
            crop.left * iw,
            crop.top * ih,
            crop.right * iw,
            crop.bottom * ih,
          );
    final paint = Paint()
      ..color = Color.fromRGBO(255, 255, 255, op.opacity)
      ..filterQuality = FilterQuality.medium;
    final clip = op.clip;
    final tile = op.tile;
    if (clip != null || tile != null) canvas.save();
    if (clip != null) canvas.clipPath(prepared.pathFor(clip));
    if (tile != null && tile.tileW > 0 && tile.tileH > 0) {
      canvas.clipRect(op.dst);
      var n = 0;
      for (
        var y = op.dst.top + tile.offsetY - tile.tileH;
        y < op.dst.bottom;
        y += tile.tileH
      ) {
        for (
          var x = op.dst.left + tile.offsetX - tile.tileW;
          x < op.dst.right;
          x += tile.tileW
        ) {
          if (++n > 4096) break;
          canvas.drawImageRect(
            image,
            src,
            Rect.fromLTWH(x, y, tile.tileW, tile.tileH),
            paint,
          );
        }
      }
    } else {
      canvas.drawImageRect(image, src, op.dst, paint);
    }
    if (clip != null || tile != null) canvas.restore();
  }

  Shader _gradientShader(GradientPaint g) {
    final b = g.bounds;
    if (g.radial) {
      final f = g.focus;
      final cx = f == null ? 0.5 : (f.l + (1 - f.r)) / 2;
      final cy = f == null ? 0.5 : (f.t + (1 - f.b)) / 2;
      final center = Offset(b.left + b.width * cx, b.top + b.height * cy);
      // Reach the farthest corner.
      var radius = 0.0;
      for (final c in [b.topLeft, b.topRight, b.bottomLeft, b.bottomRight]) {
        final d = (c - center).distance;
        if (d > radius) radius = d;
      }
      return Gradient.radial(
        center,
        radius <= 0 ? 1 : radius,
        g.colors,
        g.stops,
      );
    }
    final rad = g.angleDeg * 3.141592653589793 / 180;
    final dx = _cos(rad), dy = _sin(rad);
    final half = (b.width * dx.abs() + b.height * dy.abs()) / 2;
    final c = b.center;
    return Gradient.linear(
      Offset(c.dx - dx * half, c.dy - dy * half),
      Offset(c.dx + dx * half, c.dy + dy * half),
      g.colors,
      g.stops,
    );
  }

  void _paintChart(Canvas canvas, ChartOp op, Rect region) {
    final ops = prepared.chartOps(op);
    final sub = DisplayListPainter(
      prepared: prepared.chartPart(ops),
      images: images,
    );
    canvas.save();
    canvas.translate(op.bounds.left, op.bounds.top);
    canvas.clipRect(Offset.zero & op.bounds.size);
    sub.paint(canvas, ops, region.shift(-op.bounds.topLeft));
    canvas.restore();
  }
}

double _cos(double a) => math.cos(a);
double _sin(double a) => math.sin(a);
