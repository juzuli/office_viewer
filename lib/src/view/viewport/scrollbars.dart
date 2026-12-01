import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';

import 'viewport_controller.dart';

/// Where a scrollbar thumb sits along its track (pure maths).
final class ScrollbarGeometry {
  const ScrollbarGeometry({
    required this.thumbStart,
    required this.thumbLength,
    required this.maxScroll,
    required this.track,
    required this.scrolled,
  });

  /// Offset of the thumb from the track start, in logical pixels.
  final double thumbStart;
  final double thumbLength;

  /// The scrollable extent in pixels (content minus viewport).
  final double maxScroll;

  /// The track length.
  final double track;

  /// How far the content is scrolled, in pixels.
  final double scrolled;

  /// The geometry for a viewport of [viewExtent] px over [contentExtent] px
  /// scrolled by [scrolled] px; null when everything fits.
  static ScrollbarGeometry? of({
    required double viewExtent,
    required double contentExtent,
    required double scrolled,
    double minLength = 36,
  }) {
    final maxScroll = contentExtent - viewExtent;
    if (maxScroll <= 0.5 || viewExtent <= 0) return null;
    final length = math
        .max(minLength, viewExtent * viewExtent / contentExtent)
        .clamp(0.0, viewExtent)
        .toDouble();
    final fraction = (scrolled / maxScroll).clamp(0.0, 1.0);
    return ScrollbarGeometry(
      thumbStart: fraction * (viewExtent - length),
      thumbLength: length,
      maxScroll: maxScroll,
      track: viewExtent,
      scrolled: scrolled.clamp(0.0, maxScroll).toDouble(),
    );
  }

  /// How many scrolled pixels one pixel of thumb movement is worth.
  double get scrollPerThumbPixel =>
      track - thumbLength <= 0 ? 0 : maxScroll / (track - thumbLength);
}

/// Vertical and horizontal scrollbars for the viewport, painted with
/// [ScrollbarPainter] from synthesised scroll metrics. They fade in while the
/// view moves and the thumbs can be dragged.
class DocumentScrollbars extends StatefulWidget {
  const DocumentScrollbars({
    super.key,
    required this.viewport,
    this.color = const Color(0x80808080),
    this.thickness = 6,
    this.hitThickness = 20,
  });

  final ViewportController viewport;
  final Color color;
  final double thickness;

  /// Width of the touch target of a thumb.
  final double hitThickness;

  @override
  State<DocumentScrollbars> createState() => _DocumentScrollbarsState();
}

class _DocumentScrollbarsState extends State<DocumentScrollbars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
    reverseDuration: const Duration(milliseconds: 300),
  );
  late final CurvedAnimation _opacity = CurvedAnimation(
    parent: _fade,
    curve: Curves.fastOutSlowIn,
  );
  ScrollbarPainter? _vPainter;
  ScrollbarPainter? _hPainter;
  Timer? _hideTimer;
  bool _dragging = false;
  Offset _lastOrigin = Offset.zero;

  ViewportController get _vp => widget.viewport;

  ScrollbarPainter _painter(AxisDirection direction) => ScrollbarPainter(
    color: widget.color,
    fadeoutOpacityAnimation: _opacity,
    thickness: widget.thickness,
    radius: Radius.circular(widget.thickness),
    minLength: 36,
    crossAxisMargin: 2,
    mainAxisMargin: 2,
    textDirection: TextDirection.ltr,
    scrollbarOrientation: direction == AxisDirection.down
        ? ScrollbarOrientation.right
        : ScrollbarOrientation.bottom,
  );

  @override
  void initState() {
    super.initState();
    _vPainter = _painter(AxisDirection.down);
    _hPainter = _painter(AxisDirection.right);
    _lastOrigin = _vp.transform.origin;
    _vp.addListener(_onViewport);
    _syncMetrics();
  }

  @override
  void didUpdateWidget(covariant DocumentScrollbars old) {
    super.didUpdateWidget(old);
    if (old.viewport != widget.viewport) {
      old.viewport.removeListener(_onViewport);
      widget.viewport.addListener(_onViewport);
    }
  }

  @override
  void dispose() {
    _vp.removeListener(_onViewport);
    _hideTimer?.cancel();
    _vPainter?.dispose();
    _hPainter?.dispose();
    _opacity.dispose();
    _fade.dispose();
    super.dispose();
  }

  (ScrollbarGeometry?, ScrollbarGeometry?) _geometry() {
    final layout = _vp.layout;
    if (layout == null || !_vp.isInitialized) return (null, null);
    final t = _vp.transform;
    final size = _vp.size;
    final content = layout.contentSize * t.scale;
    final (lo, _) = _vp.originBounds(t.scale);
    return (
      ScrollbarGeometry.of(
        viewExtent: size.height,
        contentExtent: content.height,
        scrolled: (t.origin.dy - lo.dy) * t.scale,
      ),
      ScrollbarGeometry.of(
        viewExtent: size.width,
        contentExtent: content.width,
        scrolled: (t.origin.dx - lo.dx) * t.scale,
      ),
    );
  }

  void _syncMetrics() {
    final (v, h) = _geometry();
    final dpr =
        PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0;
    final size = _vp.size;
    FixedScrollMetrics metrics(
      ScrollbarGeometry g,
      double view,
      AxisDirection dir,
    ) {
      return FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: g.maxScroll,
        pixels: g.scrolled,
        viewportDimension: view,
        axisDirection: dir,
        devicePixelRatio: dpr,
      );
    }

    if (v != null) {
      _vPainter!.update(
        metrics(v, size.height, AxisDirection.down),
        AxisDirection.down,
      );
    }
    if (h != null) {
      _hPainter!.update(
        metrics(h, size.width, AxisDirection.right),
        AxisDirection.right,
      );
    }
  }

  void _onViewport() {
    if (!mounted) return;
    if (!_vp.options.scrollbarsEnabled) return;
    final origin = _vp.transform.origin;
    final moved = origin != _lastOrigin;
    _lastOrigin = origin;
    _syncMetrics();
    if (moved) _show();
    setState(() {});
  }

  void _show() {
    final (v, h) = _geometry();
    if (v == null && h == null) return;
    _fade.forward();
    _hideTimer?.cancel();
    if (!_dragging) {
      _hideTimer = Timer(const Duration(milliseconds: 1200), () {
        if (mounted && !_dragging) _fade.reverse();
      });
    }
  }

  void _drag(Axis axis, double delta) {
    final (v, h) = _geometry();
    final g = axis == Axis.vertical ? v : h;
    if (g == null) return;
    final scrollDelta = delta * g.scrollPerThumbPixel / _vp.transform.scale;
    final o = _vp.transform.origin;
    _vp.jumpOriginTo(
      axis == Axis.vertical
          ? Offset(o.dx, o.dy + scrollDelta)
          : Offset(o.dx + scrollDelta, o.dy),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_vp.options.scrollbarsEnabled) return const SizedBox.shrink();
    final (v, h) = _geometry();
    final hit = widget.hitThickness;
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: CustomPaint(
            painter: v == null ? null : _vPainter,
            foregroundPainter: h == null ? null : _hPainter,
          ),
        ),
        if (v != null)
          Positioned(
            key: const ValueKey('office-scrollbar-v'),
            right: 0,
            top: v.thumbStart,
            width: hit,
            height: v.thumbLength,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (_) {
                _dragging = true;
                _show();
              },
              onVerticalDragUpdate: (d) => _drag(Axis.vertical, d.delta.dy),
              onVerticalDragEnd: (_) {
                _dragging = false;
                _show();
              },
              onVerticalDragCancel: () => _dragging = false,
            ),
          ),
        if (h != null)
          Positioned(
            key: const ValueKey('office-scrollbar-h'),
            bottom: 0,
            left: h.thumbStart,
            width: h.thumbLength,
            height: hit,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (_) {
                _dragging = true;
                _show();
              },
              onHorizontalDragUpdate: (d) => _drag(Axis.horizontal, d.delta.dx),
              onHorizontalDragEnd: (_) {
                _dragging = false;
                _show();
              },
              onHorizontalDragCancel: () => _dragging = false,
            ),
          ),
      ],
    );
  }
}
