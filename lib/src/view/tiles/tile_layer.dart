import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../api/parts.dart';
import '../part_decoration.dart';
import '../viewport/viewport_controller.dart';
import '../viewport/viewport_transform.dart';
import 'lod.dart';
import 'tile_key.dart';
import 'tile_pipeline.dart';

/// Paints the document: for every visible part its shadow and page colour, a
/// scaled low-resolution base image, then the exact tiles of the current
/// level (or, while one is missing, the nearest cached level, clipped to the
/// tile). Panning only repaints; nothing is rebuilt.
class TileLayer extends LeafRenderObjectWidget {
  const TileLayer({
    super.key,
    required this.viewport,
    required this.pipeline,
    required this.decoration,
    required this.devicePixelRatio,
  });

  final ViewportController viewport;
  final TilePipeline pipeline;
  final OfficePartDecoration decoration;
  final double devicePixelRatio;

  @override
  RenderTileLayer createRenderObject(BuildContext context) => RenderTileLayer(
    viewport: viewport,
    pipeline: pipeline,
    decoration: decoration,
    devicePixelRatio: devicePixelRatio,
  );

  @override
  void updateRenderObject(BuildContext context, RenderTileLayer renderObject) {
    renderObject
      ..viewport = viewport
      ..pipeline = pipeline
      ..decoration = decoration
      ..devicePixelRatio = devicePixelRatio;
  }
}

/// The render object behind [TileLayer].
class RenderTileLayer extends RenderBox {
  RenderTileLayer({
    required ViewportController viewport,
    required TilePipeline pipeline,
    required OfficePartDecoration decoration,
    required double devicePixelRatio,
  }) : _viewport = viewport, // ignore: prefer_initializing_formals
       _pipeline = pipeline, // ignore: prefer_initializing_formals
       _decoration = decoration, // ignore: prefer_initializing_formals
       _dpr = devicePixelRatio;

  ViewportController _viewport;
  TilePipeline _pipeline;
  OfficePartDecoration _decoration;
  double _dpr;

  /// Visible tile slots in the last paint that had nothing to show: no exact
  /// tile, no tile of another level and no base image. After a zoom commit
  /// this is 0 once the base images are cached (no white flash).
  int debugUncoveredSlots = 0;

  /// Visible tile slots in the last paint, covered or not.
  int debugVisibleSlots = 0;

  /// Visible slots drawn from the exact level in the last paint.
  int debugExactSlots = 0;

  set viewport(ViewportController v) {
    if (identical(v, _viewport)) return;
    if (attached) _viewport.removeListener(markNeedsPaint);
    _viewport = v;
    if (attached) _viewport.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  set pipeline(TilePipeline v) {
    if (identical(v, _pipeline)) return;
    if (attached) _pipeline.removeListener(markNeedsPaint);
    _pipeline = v;
    if (attached) _pipeline.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  set decoration(OfficePartDecoration v) {
    if (v == _decoration) return;
    _decoration = v;
    markNeedsPaint();
  }

  set devicePixelRatio(double v) {
    if (v == _dpr) return;
    _dpr = v;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _viewport.addListener(markNeedsPaint);
    _pipeline.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _viewport.removeListener(markNeedsPaint);
    _pipeline.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => false;

  double _snap(double v) => (v * _dpr).roundToDouble() / _dpr;

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.clipRect(Offset.zero & size);
    debugUncoveredSlots = 0;
    debugVisibleSlots = 0;
    debugExactSlots = 0;
    final geo = _viewport.geometry;
    if (geo != null && _viewport.isInitialized) {
      _paintDocument(canvas, geo);
    }
    canvas.restore();
  }

  void _paintDocument(Canvas canvas, DocumentGeometry geo) {
    final t = geo.transform;
    final layout = geo.layout;
    final visible = t.visibleDocRect(size);
    final range = layout.visibleRange(visible.inflate(24 / t.scale));
    final parts = _viewport.parts;
    if (range != null) {
      for (var i = range.$1; i <= range.$2 && i < parts.length; i++) {
        _paintPart(canvas, geo, visible, i, parts[i], layout.partRect(i));
      }
    }
    final ghost = layout.pendingRect;
    if (ghost != null) {
      final r = _snapRect(t.docRectToViewport(ghost));
      _paintDecoration(canvas, r);
      _paintBorder(canvas, r);
    }
  }

  Rect _snapRect(Rect r) => Rect.fromLTRB(
    _snap(r.left),
    _snap(r.top),
    _snap(r.right),
    _snap(r.bottom),
  );

  void _paintDecoration(Canvas canvas, Rect r) {
    for (final s in _decoration.shadow) {
      canvas.drawRect(r.shift(s.offset).inflate(s.spreadRadius), s.toPaint());
    }
    canvas.drawRect(r, Paint()..color = _decoration.pageColor);
  }

  // The outline goes over the content so tiles never cover it.
  void _paintBorder(Canvas canvas, Rect r) {
    final b = _decoration.border;
    if (b == null || b.style == BorderStyle.none) return;
    canvas.drawRect(
      r.deflate(b.width / 2),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = b.width
        ..color = b.color,
    );
  }

  void _paintPart(
    Canvas canvas,
    DocumentGeometry geo,
    Rect visibleDoc,
    int index,
    PartInfo part,
    Rect partDoc,
  ) {
    final t = geo.transform;
    final raw = t.docRectToViewport(partDoc);
    final dest = _snapRect(raw);
    _paintDecoration(canvas, dest);
    final scale = t.scale;

    canvas.save();
    canvas.clipRect(dest);

    // Base underlay.
    final base = _pipeline.thumbnails.get(
      TileKey.base(
        docId: _pipeline.caches.docId,
        part: index,
        revision: part.revision,
      ),
    );
    if (base != null) {
      canvas.drawImageRect(
        base,
        Rect.fromLTWH(0, 0, base.width.toDouble(), base.height.toDouble()),
        dest,
        Paint()..filterQuality = FilterQuality.low,
      );
    }

    // Tiles of the current level.
    final level = _pipeline.levelFor(part.kind);
    final grid = TileGrid(part.size, level);
    final grids = <int, TileGrid>{level: grid};
    final visInPart = visibleDoc.intersect(partDoc).shift(-partDoc.topLeft);
    // [shift] moves a part-points region to where it is drawn (pinned bands).
    void paintRegion(Rect region, Offset shift, {required bool hasBase}) {
      double x(double pt) => _snap(raw.left + (pt + shift.dx) * scale);
      double y(double pt) => _snap(raw.top + (pt + shift.dy) * scale);
      Rect map(Rect r) =>
          Rect.fromLTRB(x(r.left), y(r.top), x(r.right), y(r.bottom));
      final r = grid.range(region);
      if (r == null) return;
      final tilePaint = Paint()..filterQuality = FilterQuality.medium;
      for (var row = r.$3; row <= r.$4; row++) {
        for (var col = r.$1; col <= r.$2; col++) {
          final tileRegion = grid.tileRect(col, row);
          if (tileRegion.isEmpty) continue;
          debugVisibleSlots++;
          final key = TileKey(
            docId: _pipeline.caches.docId,
            part: index,
            revision: part.revision,
            level: level,
            col: col,
            row: row,
          );
          final image = _pipeline.tiles.get(key);
          final target = map(tileRegion);
          if (image != null) {
            debugExactSlots++;
            canvas.drawImageRect(
              image,
              Rect.fromLTWH(
                0,
                0,
                image.width.toDouble(),
                image.height.toDouble(),
              ),
              target,
              tilePaint,
            );
            continue;
          }
          final covered = _paintFallback(
            canvas,
            part,
            index,
            level,
            tileRegion,
            grids,
            map,
            tilePaint,
          );
          if (!covered && !hasBase) debugUncoveredSlots++;
          if (_pipeline.hasFailed(key)) _paintHatch(canvas, target);
        }
      }
    }

    paintRegion(visInPart, Offset.zero, hasBase: base != null);

    // Pinned bands (frozen panes): drawn over the scrolled content at their
    // pinned place, from their own tiles.
    final shift = geo.stickyShift(index);
    if (shift != Offset.zero) {
      final ext = geo.stickyExtent(index);
      final sr = ext.rows, sc = ext.cols;
      void band(Rect region, Offset by) {
        if (region.width <= 0 || region.height <= 0) return;
        final target = _snapRect(
          t.docRectToViewport(region.shift(by).shift(partDoc.topLeft)),
        );
        canvas.save();
        canvas.clipRect(target.intersect(dest));
        canvas.drawRect(target, Paint()..color = _decoration.pageColor);
        paintRegion(region, by, hasBase: false);
        canvas.restore();
      }

      final visLeft = math.max(visInPart.left, sc);
      final visTop = math.max(visInPart.top, sr);
      if (shift.dy > 0 && sr > 0) {
        band(
          Rect.fromLTRB(visLeft, 0, visInPart.right, sr),
          Offset(0, shift.dy),
        );
      }
      if (shift.dx > 0 && sc > 0) {
        band(
          Rect.fromLTRB(0, visTop, sc, visInPart.bottom),
          Offset(shift.dx, 0),
        );
      }
      if (sr > 0 && sc > 0) {
        band(Rect.fromLTRB(0, 0, sc, sr), shift);
      }
      // A thin edge where content slides under a band.
      final edge = Paint()
        ..color = const Color(0x66000000)
        ..strokeWidth = 1;
      if (shift.dy > 0 && sr > 0) {
        final yy = _snap(raw.top + (sr + shift.dy) * scale) + 0.5;
        canvas.drawLine(Offset(dest.left, yy), Offset(dest.right, yy), edge);
      }
      if (shift.dx > 0 && sc > 0) {
        final xx = _snap(raw.left + (sc + shift.dx) * scale) + 0.5;
        canvas.drawLine(Offset(xx, dest.top), Offset(xx, dest.bottom), edge);
      }
    }
    canvas.restore();
    _paintBorder(canvas, dest);
  }

  /// Draws what is cached of [region] from other levels, coarser first.
  bool _paintFallback(
    Canvas canvas,
    PartInfo part,
    int index,
    int level,
    Rect region,
    Map<int, TileGrid> grids,
    Rect Function(Rect) map,
    Paint paint,
  ) {
    var any = false;
    for (final delta in const [-1, -2, -3, -4, 1, 2, 3]) {
      final l = level + delta;
      if (l < Lod.minLevel || l > level + 4) continue;
      final g = grids.putIfAbsent(l, () => TileGrid(part.size, l));
      final r = g.range(region);
      if (r == null) continue;
      var complete = true;
      for (var row = r.$3; row <= r.$4; row++) {
        for (var col = r.$1; col <= r.$2; col++) {
          final key = TileKey(
            docId: _pipeline.caches.docId,
            part: index,
            revision: part.revision,
            level: l,
            col: col,
            row: row,
          );
          final image = _pipeline.tiles.get(key);
          if (image == null) {
            complete = false;
            continue;
          }
          final tileRegion = g.tileRect(col, row);
          final sub = region.intersect(tileRegion);
          if (sub.width <= 0 || sub.height <= 0) continue;
          final sx = image.width / tileRegion.width;
          final sy = image.height / tileRegion.height;
          final src = Rect.fromLTRB(
            (sub.left - tileRegion.left) * sx,
            (sub.top - tileRegion.top) * sy,
            (sub.right - tileRegion.left) * sx,
            (sub.bottom - tileRegion.top) * sy,
          );
          canvas.drawImageRect(image, src, map(sub), paint);
          any = true;
        }
      }
      if (complete) return true;
    }
    return any;
  }

  void _paintHatch(Canvas canvas, Rect r) {
    canvas.save();
    canvas.clipRect(r);
    final p = Paint()
      ..color = const Color(0x22000000)
      ..strokeWidth = 1;
    const step = 10.0;
    for (var d = -r.height; d < r.width; d += step) {
      canvas.drawLine(
        Offset(r.left + d, r.bottom),
        Offset(r.left + d + r.height, r.top),
        p,
      );
    }
    canvas.restore();
  }
}
