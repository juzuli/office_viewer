import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'api/cancellation.dart';
import 'api/handle.dart';
import 'api/parts.dart';
import 'api/tiles.dart';
import 'controller/document_controller.dart';
import 'controller/load_status.dart';
import 'controller/viewport_binding.dart';
import 'errors.dart';
import 'view/widgets/default_states.dart';
import 'view/widgets/password_prompt.dart';
import 'viewer_limits.dart';

/// Tile document viewer — production-style pan/zoom:
///
/// * **Min zoom = fit width** (one canvas width + padding); no pinch-out into
///   empty space (see [OfficeViewOptions.minZoom]).
/// * **Multi-page docs** use a vertical [PageView] with a hard snap per page
///   (Instagram Reels–style); chrome `goToPart` animates the same snap.
/// * **Horizontal scroll only when content is wider than the viewport**.
/// * Pan / zoom **gesture locks** come from
///   [OfficeDocumentController.viewOptions] (or optional widget overrides).
///
/// Loading, error and password states have defaults (a progress indicator, a
/// message with a retry button, an inline password prompt); override them with
/// the builders.
///
/// ```dart
/// final controller = OfficeDocumentController();
/// OfficeDocumentView(controller: controller);
/// // host chrome:
/// controller.zoomIn();
/// controller.setZoom(ZoomLevel.fitWidth);
/// ```
///
/// This is the P2a view. It is replaced by a single custom viewport in P2b;
/// the widget's constructor is stable.
class OfficeDocumentView extends StatefulWidget {
  const OfficeDocumentView({
    super.key,
    required this.controller,
    this.panEnabled,
    this.zoomEnabled,
    this.idleBuilder,
    this.loadingBuilder,
    this.errorBuilder,
    this.passwordBuilder,
  });

  final OfficeDocumentController controller;

  /// Optional override for [OfficeViewOptions.panEnabled]. `null` → controller.
  final bool? panEnabled;

  /// Optional override for [OfficeViewOptions.zoomEnabled]. `null` → controller.
  final bool? zoomEnabled;

  /// Shown while nothing is loaded. Default: nothing.
  final WidgetBuilder? idleBuilder;

  /// Shown while a document opens. Default: a centred progress indicator.
  final WidgetBuilder? loadingBuilder;

  /// Shown when loading failed. [retry] opens the document again. Default:
  /// the error message with a "Try again" button.
  final Widget Function(
    BuildContext context,
    OfficeError error,
    VoidCallback retry,
  )?
  errorBuilder;

  /// Shown when the document needs a password; call [unlock] with it. Default:
  /// an inline password prompt that also handles wrong passwords.
  final Widget Function(
    BuildContext context,
    LoadPasswordNeeded needed,
    Future<void> Function(String password) unlock,
  )?
  passwordBuilder;

  static const double tilePoints = 256;
  static const double partGap = 12;

  @override
  State<OfficeDocumentView> createState() => _OfficeDocumentViewState();
}

class _OfficeDocumentViewState extends State<OfficeDocumentView>
    implements OfficeViewportBinding {
  Size _viewport = Size.zero;
  Size _reported = Size.zero;

  bool _panEnabled() =>
      widget.panEnabled ?? widget.controller.viewOptions.panEnabled;
  bool _zoomEnabled() =>
      widget.zoomEnabled ?? widget.controller.viewOptions.zoomEnabled;

  @override
  void initState() {
    super.initState();
    widget.controller.attachViewport(this);
  }

  @override
  void didUpdateWidget(covariant OfficeDocumentView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.detachViewport(this);
      widget.controller.attachViewport(this);
    }
  }

  @override
  void dispose() {
    widget.controller.detachViewport(this);
    super.dispose();
  }

  // --- OfficeViewportBinding ------------------------------------------------
  @override
  double? fitWidthScale(int part) {
    final parts = widget.controller.parts;
    if (_viewport.isEmpty || part < 0 || part >= parts.length) return null;
    final pad = widget.controller.viewOptions.pagePadding;
    final canvasW = math.max(1.0, _viewport.width - 2 * pad);
    return canvasW / parts[part].size.width;
  }

  @override
  double? fitPageScale(int part) {
    final fitW = fitWidthScale(part);
    if (fitW == null) return null;
    final size = widget.controller.parts[part].size;
    final pad = widget.controller.viewOptions.pagePadding;
    final canvasH = math.max(1.0, _viewport.height - 2 * pad);
    return math.min(fitW, canvasH / size.height);
  }

  @override
  void revealRect(int part, ui.Rect? rect) {
    // The part switch already happened in the controller; scrolling to a rect
    // inside a part arrives with the P2b viewport.
  }

  void _reportViewport(Size size) {
    _viewport = size;
    if (size == _reported) return;
    _reported = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.controller.invalidateZoomMetrics();
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        switch (controller.status) {
          case LoadIdle():
            return widget.idleBuilder?.call(context) ?? const SizedBox.shrink();
          case LoadLoading():
            return widget.loadingBuilder?.call(context) ??
                const OfficeLoadingView();
          case LoadFailed(:final error):
            final retry = controller.reload;
            return widget.errorBuilder?.call(context, error, retry) ??
                OfficeErrorView(error: error, onRetry: retry);
          case LoadPasswordNeeded needed:
            return widget.passwordBuilder?.call(
                  context,
                  needed,
                  controller.unlock,
                ) ??
                OfficePasswordPrompt(
                  needed: needed,
                  onUnlock: controller.unlock,
                  onCancel: controller.cancelUnlock,
                );
          case LoadReady(:final handle):
            return LayoutBuilder(
              builder: (context, constraints) {
                _reportViewport(constraints.biggest);
                return _buildDocument(controller, handle);
              },
            );
        }
      },
    );
  }

  Widget _buildDocument(
    OfficeDocumentController controller,
    OfficeDocumentHandle handle,
  ) {
    // PDF pages, Writer page-rects, slides, and Excel sheets all use
    // vertical snap paging when there is more than one part.
    if (controller.parts.length > 1) {
      return _ScrollablePartsDocument(
        key: ValueKey('stack-${identityHashCode(handle)}'),
        controller: controller,
        handle: handle,
        panEnabled: _panEnabled(),
        zoomEnabled: _zoomEnabled(),
      );
    }
    if (controller.parts.isEmpty) return const SizedBox.shrink();
    final idx = controller.currentPart.clamp(0, controller.parts.length - 1);
    return _SinglePartDocument(
      key: ValueKey('doc-${identityHashCode(handle)}-part-$idx'),
      controller: controller,
      handle: handle,
      part: controller.parts[idx],
      panEnabled: _panEnabled(),
      zoomEnabled: _zoomEnabled(),
    );
  }
}

/// Pinch → preview zoom; on release commit. Scroll views own pan.
mixin _PinchToZoomMixin<T extends StatefulWidget> on State<T> {
  bool gesturing = false;
  double gestureScale = 1.0;
  int tileZoomEpoch = 0;
  Offset? _focalLocal;

  OfficeDocumentController get zoomController;
  bool get zoomGesturesEnabled;
  bool get doubleTapZoomEnabled;

  void onScaleStart(ScaleStartDetails d) {
    if (!zoomGesturesEnabled) return;
    gesturing = true;
    gestureScale = 1.0;
    _focalLocal = d.localFocalPoint;
  }

  void onScaleUpdate(ScaleUpdateDetails d) {
    if (!gesturing || !zoomGesturesEnabled) return;
    // Ignore pure pan (1 pointer); only pinch changes zoom.
    if (d.pointerCount < 2 && (d.scale - 1.0).abs() < 0.001) return;
    gestureScale = d.scale;
    _focalLocal = d.localFocalPoint;
    zoomController.previewTileZoom(zoomController.tileZoom * gestureScale);
    setState(() {});
  }

  void onScaleEnd(ScaleEndDetails _) {
    if (!gesturing) return;
    final scale = gestureScale;
    gesturing = false;
    gestureScale = 1.0;
    _focalLocal = null;
    if (!zoomGesturesEnabled || (scale - 1.0).abs() < 0.02) {
      zoomController.cancelZoomPreview();
      setState(() {});
      return;
    }
    final next = (zoomController.tileZoom * scale).clamp(
      zoomController.minZoom,
      zoomController.maxZoom,
    );
    if ((next - zoomController.tileZoom).abs() < 0.0001) {
      // Pinch ended clamped at the committed zoom: nothing to re-render, so
      // keep the mounted tiles (bumping the epoch would remount and flash).
      zoomController.cancelZoomPreview();
      setState(() {});
      return;
    }
    tileZoomEpoch++;
    zoomController.setTileZoom(next);
    setState(() {});
  }

  void onDoubleTapZoom() {
    if (!zoomGesturesEnabled || !doubleTapZoomEnabled) return;
    gesturing = false;
    gestureScale = 1.0;
    final target = zoomController.tileZoom < 1.75
        ? math.min(2.0, zoomController.maxZoom)
        : zoomController.minZoom;
    if ((target - zoomController.tileZoom).abs() < 0.0001) {
      setState(() {});
      return;
    }
    tileZoomEpoch++;
    zoomController.setTileZoom(target);
    setState(() {});
  }

  /// Live pinch: scale around the focal point.
  Widget pinchLayer({required Widget child}) {
    // Always wrap in a Transform (identity when idle): swapping the widget
    // type at the start/end of a pinch would remount every tile and flash.
    final matrix = Matrix4.identity();
    if (gesturing && (gestureScale - 1.0).abs() >= 0.001) {
      final focal = _focalLocal ?? Offset.zero;
      matrix
        ..translateByDouble(focal.dx, focal.dy, 0, 1)
        ..scaleByDouble(gestureScale, gestureScale, 1, 1)
        ..translateByDouble(-focal.dx, -focal.dy, 0, 1);
    }
    return Transform(transform: matrix, child: child);
  }
}

/// Visible window of a part in part-points, inflated by one tile so tiles
/// just outside the viewport are ready before they scroll in.
Rect _visibleRegionPoints({
  required double scrollX,
  required double scrollY,
  required double viewW,
  required double viewH,
  required double pxPerPoint,
}) {
  return Rect.fromLTWH(
    scrollX / pxPerPoint,
    scrollY / pxPerPoint,
    viewW / pxPerPoint,
    viewH / pxPerPoint,
  ).inflate(OfficeDocumentView.tilePoints);
}

ScrollPhysics _axisPhysics({required bool overflow}) => overflow
    ? const ClampingScrollPhysics()
    : const NeverScrollableScrollPhysics();

/// Multi page/slide: Instagram Reels–style vertical [PageView] with a hard
/// snap stopper per page. Horizontal pan only when a page is wider than the
/// viewport (zoomed in). When zoom makes a page taller than the viewport,
/// that page can scroll vertically *within* its snap slot.
class _ScrollablePartsDocument extends StatefulWidget {
  const _ScrollablePartsDocument({
    super.key,
    required this.controller,
    required this.handle,
    required this.panEnabled,
    required this.zoomEnabled,
  });

  final OfficeDocumentController controller;
  final OfficeDocumentHandle handle;
  final bool panEnabled;
  final bool zoomEnabled;

  @override
  State<_ScrollablePartsDocument> createState() =>
      _ScrollablePartsDocumentState();
}

class _ScrollablePartsDocumentState extends State<_ScrollablePartsDocument>
    with _PinchToZoomMixin<_ScrollablePartsDocument> {
  late final PageController _pageController;
  bool _programmaticScroll = false;
  int _lastSyncedPart = 0;

  @override
  OfficeDocumentController get zoomController => widget.controller;

  @override
  bool get zoomGesturesEnabled => widget.zoomEnabled;

  @override
  bool get doubleTapZoomEnabled =>
      widget.controller.viewOptions.doubleTapZoomEnabled;

  @override
  void initState() {
    super.initState();
    final initial = widget.controller.currentPart
        .clamp(0, math.max(0, widget.controller.parts.length - 1))
        .toInt();
    _lastSyncedPart = initial;
    _pageController = PageController(initialPage: initial);
    widget.controller.addListener(_onController);
  }

  @override
  void didUpdateWidget(covariant _ScrollablePartsDocument old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
    if (old.handle != widget.handle) {
      _lastSyncedPart = 0;
      if (_pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    _pageController.dispose();
    super.dispose();
  }

  void _onController() {
    if (gesturing) return;
    if (widget.controller.takePartSyncFromScroll()) {
      _lastSyncedPart = widget.controller.currentPart;
      return;
    }
    final target = widget.controller.currentPart;
    if (target != _lastSyncedPart) {
      _lastSyncedPart = target;
      _scrollToPart(target, animate: true);
    }
    setState(() {});
  }

  Future<void> _scrollToPart(int index, {required bool animate}) async {
    final max = widget.controller.parts.length - 1;
    if (index < 0 || index > max) return;
    if (!_pageController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToPart(index, animate: animate);
      });
      return;
    }
    final currentPage =
        _pageController.page?.round() ?? _pageController.initialPage;
    if (currentPage == index) return;
    _programmaticScroll = true;
    try {
      if (animate) {
        await _pageController.animateToPage(
          index,
          // Slightly longer easeInOut reads less abrupt than easeOut on
          // chrome next/prev and matches Reels-style page settles.
          duration: const Duration(milliseconds: 360),
          curve: Curves.easeInOutCubic,
        );
      } else {
        _pageController.jumpToPage(index);
      }
    } finally {
      _programmaticScroll = false;
    }
  }

  void _onPageChanged(int index) {
    if (_programmaticScroll) {
      _lastSyncedPart = index;
      return;
    }
    if (index != widget.controller.currentPart) {
      _lastSyncedPart = index;
      widget.controller.syncPartFromScroll(index);
    } else {
      _lastSyncedPart = index;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tileZoom = widget.controller.tileZoom;
    final parts = widget.controller.parts;
    final pad = widget.controller.viewOptions.pagePadding;
    final pan = widget.panEnabled;

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 400.0;
        final viewportH = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 600.0;
        final pageSlotH = math.max(1.0, viewportH);

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: widget.zoomEnabled ? onScaleStart : null,
          onScaleUpdate: widget.zoomEnabled ? onScaleUpdate : null,
          onScaleEnd: widget.zoomEnabled ? onScaleEnd : null,
          onDoubleTap: widget.zoomEnabled ? onDoubleTapZoom : null,
          child: pinchLayer(
            child: PageView.builder(
              controller: _pageController,
              scrollDirection: Axis.vertical,
              allowImplicitScrolling: true,
              physics: pan
                  ? const PageScrollPhysics(parent: ClampingScrollPhysics())
                  : const NeverScrollableScrollPhysics(),
              itemCount: parts.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, i) {
                final part = parts[i];
                if (part.kind == PartKind.sheet) {
                  // Sheets need 2D pan + viewport tile culling inside each
                  // snap slot; page/slide slots use the simpler centered layout.
                  return _SheetSnapPage(
                    key: ValueKey('sheet-slot-${part.index}'),
                    handle: widget.handle,
                    part: part,
                    panEnabled: pan,
                    tileZoom: tileZoom,
                    tileZoomEpoch: tileZoomEpoch,
                    viewportW: viewportW,
                    viewportH: pageSlotH,
                    pagePadding: pad,
                    showPartLabels:
                        widget.controller.viewOptions.showPartLabels,
                    onEdgeSwipe: (delta) {
                      final target = (i + delta)
                          .clamp(0, parts.length - 1)
                          .toInt();
                      if (target == i) return;
                      // Let controller listener drive animateToPage.
                      widget.controller.goToPart(target);
                    },
                  );
                }

                return _PageSnapSlot(
                  key: ValueKey('page-slot-${part.index}'),
                  handle: widget.handle,
                  part: part,
                  panEnabled: pan,
                  tileZoom: tileZoom,
                  tileZoomEpoch: tileZoomEpoch,
                  viewportW: viewportW,
                  viewportH: pageSlotH,
                  pagePadding: pad,
                  showPartLabels: widget.controller.viewOptions.showPartLabels,
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// One page/slide inside a vertical snap [PageView] slot.
///
/// Centred when smaller than the slot; scrolls inside the slot when zoomed in.
/// Pages with more tiles than [OfficeViewerLimits.maxMountedTiles] (huge pages
/// at high zoom) mount only the tiles near the visible window, tracked from
/// the inner scroll controllers like the sheet path does.
class _PageSnapSlot extends StatefulWidget {
  const _PageSnapSlot({
    super.key,
    required this.handle,
    required this.part,
    required this.panEnabled,
    required this.tileZoom,
    required this.tileZoomEpoch,
    required this.viewportW,
    required this.viewportH,
    required this.pagePadding,
    required this.showPartLabels,
  });

  final OfficeDocumentHandle handle;
  final PartInfo part;
  final bool panEnabled;
  final double tileZoom;
  final int tileZoomEpoch;
  final double viewportW;
  final double viewportH;
  final double pagePadding;
  final bool showPartLabels;

  @override
  State<_PageSnapSlot> createState() => _PageSnapSlotState();
}

class _PageSnapSlotState extends State<_PageSnapSlot> {
  final ScrollController _hScroll = ScrollController();
  final ScrollController _vScroll = ScrollController();
  Rect? _visiblePartRect;

  bool get _needsCull =>
      tileGridCount(widget.part.size, OfficeDocumentView.tilePoints) >
      OfficeViewerLimits.maxMountedTiles;

  @override
  void initState() {
    super.initState();
    _hScroll.addListener(_onScroll);
    _vScroll.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant _PageSnapSlot old) {
    super.didUpdateWidget(old);
    if (old.part.index != widget.part.index || old.handle != widget.handle) {
      _visiblePartRect = null;
      if (_hScroll.hasClients) _hScroll.jumpTo(0);
      if (_vScroll.hasClients) _vScroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _hScroll.removeListener(_onScroll);
    _vScroll.removeListener(_onScroll);
    _hScroll.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  Rect _currentRegion() {
    final canvasW = math.max(1.0, widget.viewportW - 2 * widget.pagePadding);
    final fit = canvasW / widget.part.size.width;
    final pxPerPoint = math.max(1e-6, fit * widget.tileZoom);
    return _visibleRegionPoints(
      scrollX: _hScroll.hasClients ? _hScroll.offset : 0.0,
      scrollY: _vScroll.hasClients ? _vScroll.offset : 0.0,
      viewW: widget.viewportW,
      viewH: widget.viewportH,
      pxPerPoint: pxPerPoint,
    );
  }

  void _onScroll() {
    if (!_needsCull) return;
    final region = _currentRegion();
    if (region == _visiblePartRect) return;
    setState(() => _visiblePartRect = region);
  }

  @override
  Widget build(BuildContext context) {
    final part = widget.part;
    final pad = widget.pagePadding;
    final tileZoom = widget.tileZoom;
    final pan = widget.panEnabled;
    final canvasW = math.max(1.0, widget.viewportW - 2 * pad);
    final fit = canvasW / part.size.width;
    final contentW = part.size.width * fit * tileZoom;
    final pageH = part.size.height * fit * tileZoom;
    final needsH = pan && contentW > canvasW + 0.5;
    final needsV = pan && pageH > (widget.viewportH - 2 * pad) + 0.5;

    final needsCull = _needsCull;
    if (needsCull) {
      _visiblePartRect ??= _currentRegion();
      // Offsets can be corrected by layout without a notification (zoom
      // change, new extents); re-read them once the frame has laid out.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onScroll();
      });
    }

    return SizedBox(
      width: widget.viewportW,
      height: widget.viewportH,
      child: Padding(
        padding: EdgeInsets.all(pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.showPartLabels) ...[
              Text(
                part.name ?? 'Part ${part.index + 1}',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              SizedBox(height: pad > 0 ? 6 : 0),
            ],
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  controller: _vScroll,
                  scrollDirection: Axis.vertical,
                  physics: _axisPhysics(overflow: needsV),
                  child: SingleChildScrollView(
                    controller: _hScroll,
                    scrollDirection: Axis.horizontal,
                    physics: _axisPhysics(overflow: needsH),
                    child: SizedBox(
                      width: contentW,
                      height: pageH,
                      child: _PartView(
                        key: ValueKey(
                          'tiles-${part.index}-$tileZoom-${widget.tileZoomEpoch}',
                        ),
                        handle: widget.handle,
                        part: part,
                        zoom: tileZoom,
                        viewportWidth: canvasW,
                        cullToViewport: false,
                        visiblePartRegion: needsCull ? _visiblePartRect : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One Excel/Calc sheet inside a vertical snap [PageView] slot.
///
/// Free 2D pan with viewport-culled tiles. Sheet-to-sheet moves use the outer
/// [PageView] (swipe or chrome next/prev).
class _SheetSnapPage extends StatefulWidget {
  const _SheetSnapPage({
    super.key,
    required this.handle,
    required this.part,
    required this.panEnabled,
    required this.tileZoom,
    required this.tileZoomEpoch,
    required this.viewportW,
    required this.viewportH,
    required this.pagePadding,
    this.showPartLabels = false,
    this.onEdgeSwipe,
  });

  final OfficeDocumentHandle handle;
  final PartInfo part;
  final bool panEnabled;
  final double tileZoom;
  final int tileZoomEpoch;
  final double viewportW;
  final double viewportH;
  final double pagePadding;
  final bool showPartLabels;

  /// Called with `-1` / `+1` when the user flings past the top/bottom edge.
  final ValueChanged<int>? onEdgeSwipe;

  @override
  State<_SheetSnapPage> createState() => _SheetSnapPageState();
}

class _SheetSnapPageState extends State<_SheetSnapPage> {
  static const double _kEdgeFlingVelocity = 700;

  final ScrollController _hScroll = ScrollController();
  final ScrollController _vScroll = ScrollController();
  Rect _visiblePartRect = const Rect.fromLTWH(0, 0, 1024, 1024);

  @override
  void initState() {
    super.initState();
    _hScroll.addListener(_updateVisibleFromScroll);
    _vScroll.addListener(_updateVisibleFromScroll);
  }

  @override
  void didUpdateWidget(covariant _SheetSnapPage old) {
    super.didUpdateWidget(old);
    if (old.part.index != widget.part.index || old.handle != widget.handle) {
      _visiblePartRect = const Rect.fromLTWH(0, 0, 1024, 1024);
      if (_hScroll.hasClients) _hScroll.jumpTo(0);
      if (_vScroll.hasClients) _vScroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _hScroll.removeListener(_updateVisibleFromScroll);
    _vScroll.removeListener(_updateVisibleFromScroll);
    _hScroll.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  void _updateVisibleFromScroll() {
    final pad = widget.pagePadding;
    final canvasW = widget.viewportW - 2 * pad;
    final fit = canvasW / widget.part.size.width;
    final pxPerPoint = fit * widget.tileZoom;
    if (pxPerPoint <= 0) return;
    final hx = _hScroll.hasClients ? _hScroll.offset : 0.0;
    final vy = _vScroll.hasClients ? _vScroll.offset : 0.0;
    final region = Rect.fromLTWH(
      hx / pxPerPoint,
      vy / pxPerPoint,
      widget.viewportW / pxPerPoint,
      widget.viewportH / pxPerPoint,
    ).inflate(OfficeDocumentView.tilePoints);
    if (region == _visiblePartRect) return;
    setState(() => _visiblePartRect = region);
  }

  bool _onSheetScrollNotification(ScrollNotification notification) {
    if (widget.onEdgeSwipe == null) return false;
    if (notification is! ScrollEndNotification) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    if (!_vScroll.hasClients) return false;

    final velocity = notification.dragDetails?.primaryVelocity;
    if (velocity == null) return false;

    final atTop = _vScroll.offset <= 0.5;
    final atBottom = _vScroll.offset >= _vScroll.position.maxScrollExtent - 0.5;

    // Drag down (positive velocity) at top → previous sheet.
    if (atTop && velocity > _kEdgeFlingVelocity) {
      widget.onEdgeSwipe!(-1);
      return true;
    }
    // Drag up (negative velocity) at bottom → next sheet.
    if (atBottom && velocity < -_kEdgeFlingVelocity) {
      widget.onEdgeSwipe!(1);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final pad = widget.pagePadding;
    final canvasW = math.max(1.0, widget.viewportW - 2 * pad);
    final fit = canvasW / widget.part.size.width;
    final contentW = widget.part.size.width * fit * widget.tileZoom;
    final contentH = widget.part.size.height * fit * widget.tileZoom;
    final pan = widget.panEnabled;
    final viewW = math.max(0.0, widget.viewportW - 2 * pad);
    final viewH = math.max(0.0, widget.viewportH - 2 * pad);
    final needsH = pan && contentW > viewW + 0.5;
    final needsV = pan && contentH > viewH + 0.5;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateVisibleFromScroll();
    });

    return SizedBox(
      width: widget.viewportW,
      height: widget.viewportH,
      child: Padding(
        padding: EdgeInsets.all(pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.showPartLabels) ...[
              Text(
                widget.part.name ?? 'Sheet ${widget.part.index + 1}',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              SizedBox(height: pad > 0 ? 6 : 0),
            ],
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final slotW = constraints.maxWidth;
                  final slotH = constraints.maxHeight;

                  return NotificationListener<ScrollNotification>(
                    onNotification: _onSheetScrollNotification,
                    child: SingleChildScrollView(
                      controller: _vScroll,
                      physics: _axisPhysics(overflow: needsV),
                      child: SizedBox(
                        // Fill the slot when the sheet is shorter/narrower so
                        // Align can center it (same as PDF/slide pages).
                        height: needsV ? contentH : slotH,
                        child: Align(
                          alignment: Alignment.center,
                          child: SingleChildScrollView(
                            controller: _hScroll,
                            scrollDirection: Axis.horizontal,
                            physics: _axisPhysics(overflow: needsH),
                            child: SizedBox(
                              width: needsH ? contentW : slotW,
                              child: Align(
                                alignment: Alignment.center,
                                child: _PartView(
                                  key: ValueKey(
                                    'sheet-tiles-${widget.part.index}-${widget.tileZoom}-${widget.tileZoomEpoch}',
                                  ),
                                  handle: widget.handle,
                                  part: widget.part,
                                  zoom: widget.tileZoom,
                                  viewportWidth: canvasW,
                                  cullToViewport: true,
                                  visiblePartRegion: _visiblePartRect,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One part (single page / sheet) with clamped H/V scroll.
class _SinglePartDocument extends StatefulWidget {
  const _SinglePartDocument({
    super.key,
    required this.controller,
    required this.handle,
    required this.part,
    required this.panEnabled,
    required this.zoomEnabled,
  });

  final OfficeDocumentController controller;
  final OfficeDocumentHandle handle;
  final PartInfo part;
  final bool panEnabled;
  final bool zoomEnabled;

  @override
  State<_SinglePartDocument> createState() => _SinglePartDocumentState();
}

class _SinglePartDocumentState extends State<_SinglePartDocument>
    with _PinchToZoomMixin<_SinglePartDocument> {
  final ScrollController _hScroll = ScrollController();
  final ScrollController _vScroll = ScrollController();

  /// Visible region in part-points (sheets only).
  Rect _visiblePartRect = const Rect.fromLTWH(0, 0, 1024, 1024);

  @override
  OfficeDocumentController get zoomController => widget.controller;

  @override
  bool get zoomGesturesEnabled => widget.zoomEnabled;

  @override
  bool get doubleTapZoomEnabled =>
      widget.controller.viewOptions.doubleTapZoomEnabled;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
    _hScroll.addListener(_updateVisibleFromScroll);
    _vScroll.addListener(_updateVisibleFromScroll);
  }

  @override
  void didUpdateWidget(covariant _SinglePartDocument old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
    if (old.part.index != widget.part.index || old.handle != widget.handle) {
      _visiblePartRect = const Rect.fromLTWH(0, 0, 1024, 1024);
      if (_hScroll.hasClients) _hScroll.jumpTo(0);
      if (_vScroll.hasClients) _vScroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    _hScroll.removeListener(_updateVisibleFromScroll);
    _vScroll.removeListener(_updateVisibleFromScroll);
    _hScroll.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  void _onController() {
    if (gesturing) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateVisibleFromScroll();
    });
  }

  /// Sheets are always viewport-culled; pages only when their tile grid is
  /// over the mounted-tile cap.
  bool get _tracksVisible =>
      widget.part.kind == PartKind.sheet ||
      tileGridCount(widget.part.size, OfficeDocumentView.tilePoints) >
          OfficeViewerLimits.maxMountedTiles;

  void _updateVisibleFromScroll() {
    if (!_tracksVisible) return;
    // Approximate visible window from scroll offsets + viewport.
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final tileZoom = widget.controller.tileZoom;
    final pad = widget.controller.viewOptions.pagePadding;
    final canvasW = box.size.width - 2 * pad;
    final fit = canvasW / widget.part.size.width;
    final pxPerPoint = fit * tileZoom;
    if (pxPerPoint <= 0) return;
    final hx = _hScroll.hasClients ? _hScroll.offset : 0.0;
    final vy = _vScroll.hasClients ? _vScroll.offset : 0.0;
    final region = Rect.fromLTWH(
      hx / pxPerPoint,
      vy / pxPerPoint,
      box.size.width / pxPerPoint,
      box.size.height / pxPerPoint,
    ).inflate(OfficeDocumentView.tilePoints);
    if (region == _visiblePartRect) return;
    setState(() => _visiblePartRect = region);
  }

  @override
  Widget build(BuildContext context) {
    final tileZoom = widget.controller.tileZoom;
    final pad = widget.controller.viewOptions.pagePadding;
    final cull = widget.part.kind == PartKind.sheet;
    final pan = widget.panEnabled;

    return LayoutBuilder(
      builder: (context, constraints) {
        final vw = constraints.maxWidth.isFinite ? constraints.maxWidth : 400.0;
        final vh = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 600.0;
        final canvasW = vw - 2 * pad;
        final fit = canvasW / widget.part.size.width;
        final contentW = widget.part.size.width * fit * tileZoom;
        final contentH = widget.part.size.height * fit * tileZoom;
        final needsH = pan && contentW > canvasW + 0.5;
        final needsV = pan && contentH > (vh - 2 * pad) + 0.5;

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _updateVisibleFromScroll();
        });

        // When the page is smaller than the viewport (common at fit-width on
        // tall phones), center it — don't pin to the top-left.
        final viewW = math.max(0.0, vw - 2 * pad);
        final viewH = math.max(0.0, vh - 2 * pad);

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onScaleStart: widget.zoomEnabled ? onScaleStart : null,
          onScaleUpdate: widget.zoomEnabled ? onScaleUpdate : null,
          onScaleEnd: widget.zoomEnabled ? onScaleEnd : null,
          onDoubleTap: widget.zoomEnabled ? onDoubleTapZoom : null,
          child: pinchLayer(
            child: Padding(
              padding: EdgeInsets.all(pad),
              child: SingleChildScrollView(
                controller: _vScroll,
                physics: _axisPhysics(overflow: needsV),
                child: SizedBox(
                  height: needsV ? contentH : viewH,
                  child: Align(
                    alignment: Alignment.center,
                    child: SingleChildScrollView(
                      controller: _hScroll,
                      scrollDirection: Axis.horizontal,
                      physics: _axisPhysics(overflow: needsH),
                      child: SizedBox(
                        width: needsH ? contentW : viewW,
                        child: Align(
                          alignment: Alignment.center,
                          child: _PartView(
                            key: ValueKey('tiles-$tileZoom-$tileZoomEpoch'),
                            handle: widget.handle,
                            part: widget.part,
                            zoom: tileZoom,
                            viewportWidth: canvasW,
                            cullToViewport: cull,
                            visiblePartRegion: _tracksVisible
                                ? _visiblePartRect
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PartView extends StatelessWidget {
  const _PartView({
    super.key,
    required this.handle,
    required this.part,
    required this.zoom,
    required this.viewportWidth,
    this.cullToViewport = false,
    this.visiblePartRegion,
  });

  final OfficeDocumentHandle handle;
  final PartInfo part;
  final double zoom;
  final double viewportWidth;
  final bool cullToViewport;
  final Rect? visiblePartRegion;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final fit = viewportWidth / part.size.width;
    final scale = fit * zoom;
    final width = part.size.width * scale;
    final height = part.size.height * scale;
    const tp = OfficeDocumentView.tilePoints;

    // Cap DPR×zoom so a single tile paint stays under phone memory budgets.
    // Layout still uses [scale]; aspect-matched tile boxes keep BoxFit.fill
    // from distorting partial edge tiles when paintScale < scale*dpr.
    final paintScale = math.min(
      scale * dpr,
      part.kind == PartKind.sheet ? 2.0 : 3.0,
    );

    final regions = computeMountedTileRegions(
      partSize: part.size,
      tilePoints: tp,
      cullToViewport: cullToViewport,
      visible: visiblePartRegion,
    );

    final tiles = <Widget>[];
    for (final region in regions) {
      final clipped = clipTileRegionToPart(region, part.size);
      if (clipped.width <= 0 || clipped.height <= 0) continue;
      tiles.add(
        Positioned(
          left: clipped.left * scale,
          top: clipped.top * scale,
          width: clipped.width * scale,
          height: clipped.height * scale,
          child: _TileView(
            handle: handle,
            request: TileRequest(
              partIndex: part.index,
              region: clipped,
              scale: paintScale,
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: width,
      height: height,
      child: ColoredBox(
        color: Colors.white,
        child: Stack(children: tiles),
      ),
    );
  }
}

class _TileView extends StatefulWidget {
  const _TileView({required this.handle, required this.request});
  final OfficeDocumentHandle handle;
  final TileRequest request;

  @override
  State<_TileView> createState() => _TileViewState();
}

class _TileViewState extends State<_TileView> {
  /// One retry after a failed render, then the tile stays blank.
  static const Duration _retryBackoff = Duration(milliseconds: 300);

  ui.Image? _image;
  int _loadGen = 0;
  Timer? _retryTimer;
  CancellationSource? _cancel;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_TileView old) {
    super.didUpdateWidget(old);
    if (old.request != widget.request) _load();
  }

  Future<void> _load({bool isRetry = false}) async {
    _retryTimer?.cancel();
    _cancel?.cancel();
    final cancel = CancellationSource();
    _cancel = cancel;
    final gen = ++_loadGen;
    RenderedTile? tile;
    try {
      tile = await widget.handle.renderTile(
        widget.request,
        cancel: cancel.token,
      );
      if (!mounted || gen != _loadGen) {
        tile.dispose();
        return;
      }
      // Ownership of the tile is ours: PixelTiles upload through
      // ImageDescriptor.raw (no per-pixel work), ImageTiles are used as is.
      final ui.Image image;
      switch (tile) {
        case ImageTile(:final image):
          // The tile's image becomes ours; do not dispose the tile.
          return _show(image, gen);
        case PixelTile pixels:
          image = await pixels.toImage();
          pixels.dispose();
      }
      _show(image, gen);
    } on OperationCancelledException {
      // Superseded by a newer request or the tile left the screen.
    } catch (e) {
      tile?.dispose();
      if (!mounted || gen != _loadGen) return;
      if (isRetry) {
        debugPrint(
          'OfficeDocumentView: tile render failed again, giving up: $e',
        );
        return;
      }
      _retryTimer = Timer(_retryBackoff, () {
        if (mounted && gen == _loadGen) _load(isRetry: true);
      });
    }
  }

  void _show(ui.Image image, int gen) {
    if (!mounted || gen != _loadGen) {
      image.dispose();
      return;
    }
    setState(() {
      _image?.dispose();
      _image = image;
    });
  }

  @override
  void dispose() {
    _loadGen++;
    _retryTimer?.cancel();
    _cancel?.cancel();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // fill is safe when the Positioned box matches content aspect (see
    // clampedTileLayoutSize). none+topLeft would leave letterboxing if the
    // engine returned a slightly different pixel size.
    return RawImage(
      image: _image,
      fit: BoxFit.fill,
      alignment: Alignment.topLeft,
    );
  }
}
