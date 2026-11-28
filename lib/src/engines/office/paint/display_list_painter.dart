import 'dart:ui';

import '../model/display_list.dart';
import '../model/text_block.dart';
import 'image_store.dart';
import 'prepared_part.dart';
import 'visibility.dart';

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
        final fill = paint.fill;
        if (fill != null) canvas.drawPath(p, Paint()..color = fill);
        final stroke = paint.stroke;
        if (stroke != null && paint.strokeWidth > 0) {
          canvas.drawPath(
            p,
            Paint()
              ..color = stroke
              ..style = PaintingStyle.stroke
              ..strokeWidth = paint.strokeWidth,
          );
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
    if (image == null || image.debugDisposed) {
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
    canvas.drawImageRect(
      image,
      src,
      op.dst,
      Paint()
        ..color = Color.fromRGBO(255, 255, 255, op.opacity)
        ..filterQuality = FilterQuality.medium,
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
