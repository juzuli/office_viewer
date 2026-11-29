import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../api/parts.dart';
import '../../controller/document_controller.dart';
import '../../controller/view_state.dart';
import '../../controller/viewport_binding.dart';
import '../../controller/zoom.dart';
import '../part_decoration.dart';
import '../view_options.dart';
import 'document_layout.dart';
import 'snapping.dart';
import 'viewport_transform.dart';

/// What the viewport is doing, for the tile pipeline and scrollbars.
enum ViewportActivity {
  /// At rest.
  idle,

  /// A finger, trackpad or wheel is moving the view.
  interacting,

  /// A fling or snap simulation is running.
  flinging,

  /// A programmatic animation (navigation, zoom) is running.
  animating,
}

abstract class _Motion {
  /// What started the motion; each frame of it reports this source.
  OfficeViewChangeSource source = OfficeViewChangeSource.api;

  ViewportTransform valueAt(Duration elapsed);
  bool isDone(Duration elapsed);
  bool get isFling => false;
}

class _TweenMotion extends _Motion {
  _TweenMotion(this.from, this.to, this.duration, this.curve, this.snapping);
  final ViewportTransform from;
  final ViewportTransform to;
  final Duration duration;
  final Curve curve;

  /// A settle after a drag (reported as a fling for the tile pipeline).
  final bool snapping;

  @override
  ViewportTransform valueAt(Duration elapsed) {
    final t = duration.inMicroseconds == 0
        ? 1.0
        : (elapsed.inMicroseconds / duration.inMicroseconds).clamp(0.0, 1.0);
    return ViewportTransform.lerp(from, to, curve.transform(t));
  }

  @override
  bool isDone(Duration elapsed) => elapsed >= duration;

  @override
  bool get isFling => snapping;
}

/// The axis a drag is held to (see `OfficeViewOptions.directionalPanLock`).
enum _PanLock { undecided, vertical, horizontal, free }

class _FlingMotion extends _Motion {
  _FlingMotion({
    required ViewportTransform start,
    required Offset originVelocity, // doc points per second
    required this.minOrigin,
    required this.maxOrigin,
  }) : scale = start.scale {
    final px = start.origin * scale;
    final v = originVelocity * scale;
    _sx = _axis(px.dx, v.dx, minOrigin.dx * scale, maxOrigin.dx * scale);
    _sy = _axis(px.dy, v.dy, minOrigin.dy * scale, maxOrigin.dy * scale);
    _fixed = start.origin;
  }

  final double scale;
  final Offset minOrigin;
  final Offset maxOrigin;
  late final ClampingScrollSimulation? _sx;
  late final ClampingScrollSimulation? _sy;
  late final Offset _fixed;

  static ClampingScrollSimulation? _axis(
    double pos,
    double vel,
    double lo,
    double hi,
  ) {
    if (hi - lo < 0.5 || vel.abs() < 1) return null;
    return ClampingScrollSimulation(position: pos, velocity: vel);
  }

  @override
  ViewportTransform valueAt(Duration elapsed) {
    final s = elapsed.inMicroseconds / 1e6;
    final x = _sx == null
        ? _fixed.dx
        : _sx.x(s).clamp(minOrigin.dx * scale, maxOrigin.dx * scale) / scale;
    final y = _sy == null
        ? _fixed.dy
        : _sy.x(s).clamp(minOrigin.dy * scale, maxOrigin.dy * scale) / scale;
    return ViewportTransform(origin: Offset(x, y), scale: scale);
  }

  @override
  bool isDone(Duration elapsed) {
    final s = elapsed.inMicroseconds / 1e6;
    return (_sx?.isDone(s) ?? true) && (_sy?.isDone(s) ?? true);
  }

  @override
  bool get isFling => true;
}

/// The state of the document viewport: layout, transform, zoom, scrolling,
/// animation and the current part. It implements the controller's
/// [OfficeViewportBinding], so `goToPart`, `reveal`, `setZoom` and the zoom
/// ladder drive it, and it reports the current part and zoom back.
///
/// It is a [ChangeNotifier] that notifies on every change of the transform;
/// render objects and overlays listen to it so panning repaints without
/// rebuilding widgets.
class ViewportController extends ChangeNotifier
    implements OfficeViewportBinding {
  ViewportController({
    required this.owner,
    required TickerProvider vsync,
    this.snap = const PartSnapPolicy(),
  }) : _vsync = vsync; // ignore: prefer_initializing_formals

  final OfficeDocumentController owner;
  final PartSnapPolicy snap;
  final TickerProvider _vsync;

  /// Spacing of the parts; set by the view.
  OfficePartDecoration get decoration => _decoration;
  OfficePartDecoration _decoration = const OfficePartDecoration();

  /// With reduced motion every animation completes immediately.
  bool reduceMotion = false;

  Ticker? _ticker;
  _Motion? _motion;
  Timer? _settleTimer;
  bool _disposed = false;

  Size _size = Size.zero;
  List<PartInfo> _parts = const [];
  DocumentLayout? _layout;
  OfficeScrollMode _mode = OfficeScrollMode.continuousVertical;
  bool _initialized = false;
  ViewportTransform _t = ViewportTransform.identity;

  // Zoom intent.
  ZoomLevel _level = ZoomLevel.fitWidth;
  bool _isFit = true;
  bool _capFit = false;
  ZoomLevel? _zoomTarget;

  int _current = 0;
  int? _pinned;
  final Map<int, (ViewportTransform, ZoomLevel, bool, bool)> _saved = {};
  (int, Rect?)? _pendingReveal;
  OfficeZoom? _lastZoom;
  bool _reportQueued = false;

  // Gesture state.
  bool _gesturing = false;
  ViewportTransform _gStart = ViewportTransform.identity;
  Offset _gFocal0 = Offset.zero;
  Offset _gFocal = Offset.zero;
  bool _gPan = true;
  bool _gZoom = true;
  bool _gZoomed = false;

  // What moved the view last (reported with the view state), and how deep
  // inside [runAsUser] the current call is.
  OfficeViewChangeSource _source = OfficeViewChangeSource.layout;
  int _userDepth = 0;
  OfficeViewChangeSource? _queuedSource;
  OfficeViewState? _lastState;
  // Which axes the drag may move along, and the direction it is locked to.
  bool _gCanX = true;
  bool _gCanY = true;
  _PanLock _gLock = _PanLock.free;

  // ---------------------------------------------------------------------------
  // Read access
  // ---------------------------------------------------------------------------

  OfficeViewOptions get options => owner.viewOptions;

  /// Widget-level overrides of the pan/zoom locks (null: the options).
  ({bool? pan, bool? zoom})? optionOverrides;

  bool get panEnabled => optionOverrides?.pan ?? options.panEnabled;
  bool get zoomEnabled => optionOverrides?.zoom ?? options.zoomEnabled;
  double get _p2l => owner.pointsToLogicalPixels;

  Size get size => _size;
  bool get isInitialized => _initialized;
  ViewportTransform get transform => _t;
  DocumentLayout? get layout => _layout;
  OfficeScrollMode get scrollMode => _mode;
  List<PartInfo> get parts => _parts;
  int get currentPart => _current;
  bool get isPaged =>
      _mode == OfficeScrollMode.pagedVertical ||
      _mode == OfficeScrollMode.pagedHorizontal;

  DocumentGeometry? get geometry {
    final l = _layout;
    if (l == null) return null;
    return DocumentGeometry(
      layout: l,
      transform: _t,
      viewportSize: _size,
      parts: _parts,
    );
  }

  ViewportActivity get activity {
    if (_gesturing) return ViewportActivity.interacting;
    final m = _motion;
    if (m == null) return ViewportActivity.idle;
    return m.isFling ? ViewportActivity.flinging : ViewportActivity.animating;
  }

  /// True while a fling or snap is running.
  bool get isFlinging => activity == ViewportActivity.flinging;

  /// The zoom as reported to the controller.
  OfficeZoom get zoomState {
    final scale = _t.scale;
    final percent = scale / _p2l * 100;
    final level = _zoomTarget ?? (_isFit ? _level : ZoomLevel.percent(percent));
    final lo = _minScale;
    final hi = _maxScale;
    return OfficeZoom(
      level: level,
      scale: scale,
      percent: percent,
      canZoomIn: scale < hi - 1e-4,
      canZoomOut: scale > lo + 1e-4,
    );
  }

  @override
  Offset? get viewPosition {
    final l = _layout;
    if (!_initialized || l == null || _current >= l.partCount) return null;
    return _t.origin - l.partRect(_current).topLeft;
  }

  // ---------------------------------------------------------------------------
  // Scale limits and fits
  // ---------------------------------------------------------------------------

  double _fitWidthScale(int part) {
    final s = _layout!.sizeOf(part);
    return math.max(1e-4, _size.width / (s.width + 2 * _decoration.padding));
  }

  double _fitPageScale(int part) {
    final s = _layout!.sizeOf(part);
    final pad = 2 * _decoration.padding;
    return math.max(
      1e-4,
      math.min(_size.width / (s.width + pad), _size.height / (s.height + pad)),
    );
  }

  double _scaleFor(ZoomLevel level, int part, {bool cap = false}) =>
      switch (level) {
        ZoomFitWidth() =>
          cap
              ? math.min(_fitWidthScale(part), 1.5 * _p2l)
              : _fitWidthScale(part),
        ZoomFitPage() => _fitPageScale(part),
        ZoomPercent(:final percent) => percent / 100 * _p2l,
      };

  double get _minScale {
    final lo = _scaleFor(options.minZoom, _current);
    final hi = _scaleFor(options.maxZoom, _current);
    return math.min(lo, hi);
  }

  double get _maxScale {
    final lo = _scaleFor(options.minZoom, _current);
    final hi = _scaleFor(options.maxZoom, _current);
    return math.max(lo, hi);
  }

  double _clampScale(double s) => s.clamp(_minScale, _maxScale).toDouble();

  /// The fit-width scale of the current part (uncapped).
  double get fitWidthScale => _fitWidthScale(_current);

  /// The fit-page scale of the current part.
  double get fitPageScale => _fitPageScale(_current);

  // ---------------------------------------------------------------------------
  // Origin bounds
  // ---------------------------------------------------------------------------

  /// The range the origin may take at [scale]: content smaller than the
  /// viewport is pinned in the centre (min == max).
  (Offset, Offset) originBounds(double scale) {
    final layout = _layout!;
    final c = layout.contentSize;
    final w = _size.width / scale;
    final h = _size.height / scale;
    var minX = c.width <= w ? (c.width - w) / 2 : 0.0;
    var maxX = c.width <= w ? (c.width - w) / 2 : c.width - w;
    // Content shorter than the viewport starts at the top (a sheet or a
    // single page), except in a horizontal strip, which centres its parts
    // like a carousel. Narrower content is centred across.
    final topAlign = !(layout is StripLayout && !layout.isVertical);
    final shortY = topAlign ? 0.0 : (c.height - h) / 2;
    var minY = c.height <= h ? shortY : 0.0;
    var maxY = c.height <= h ? shortY : c.height - h;
    if (isPaged && layout is StripLayout && layout.partCount > 0) {
      // A pager must be able to show the first and the last part centred.
      final last = layout.partCount - 1;
      if (layout.isVertical) {
        minY = math.min(
          minY,
          snap.alignedMain(layout: layout, part: 0, visibleMain: h),
        );
        maxY = math.max(
          maxY,
          snap.alignedMain(layout: layout, part: last, visibleMain: h),
        );
      } else {
        minX = math.min(
          minX,
          snap.alignedMain(layout: layout, part: 0, visibleMain: w),
        );
        maxX = math.max(
          maxX,
          snap.alignedMain(layout: layout, part: last, visibleMain: w),
        );
      }
    }
    return (Offset(minX, minY), Offset(maxX, maxY));
  }

  Offset clampOrigin(Offset o, double scale) {
    final (lo, hi) = originBounds(scale);
    return Offset(o.dx.clamp(lo.dx, hi.dx), o.dy.clamp(lo.dy, hi.dy));
  }

  ViewportTransform _clamp(ViewportTransform t) =>
      t.withOrigin(clampOrigin(t.origin, t.scale));

  /// Maps an unconstrained origin to the one shown: inside the bounds it is
  /// unchanged, beyond them it gives way with growing resistance.
  Offset _rubberOrigin(Offset raw, double scale) {
    final (lo, hi) = originBounds(scale);
    final w = _size.width / scale;
    final h = _size.height / scale;
    double axis(double v, double min, double max, double extent) {
      if (v < min) return min - _damp(min - v, extent * 0.3);
      if (v > max) return max + _damp(v - max, extent * 0.3);
      return v;
    }

    return Offset(axis(raw.dx, lo.dx, hi.dx, w), axis(raw.dy, lo.dy, hi.dy, h));
  }

  static double _damp(double x, double limit) {
    const c = 0.55;
    return x * limit * c / (limit + x * c);
  }

  double _rubberScale(double raw) {
    final lo = _minScale;
    final hi = _maxScale;
    if (raw > hi) return math.min(hi * 1.25, hi * math.pow(raw / hi, 0.3));
    if (raw < lo) return math.max(lo * 0.8, lo * math.pow(raw / lo, 0.3));
    return raw;
  }

  // ---------------------------------------------------------------------------
  // Configuration from the view
  // ---------------------------------------------------------------------------

  /// Sets the part decoration (spacing); relayouts when it changed.
  void setDecoration(OfficePartDecoration d) {
    if (d.gap == _decoration.gap && d.padding == _decoration.padding) {
      _decoration = d;
      return;
    }
    _mark(OfficeViewChangeSource.layout);
    _decoration = d;
    if (_initialized) _relayout();
  }

  /// Reports the viewport size (from layout). Safe to call during build: it
  /// changes state without notifying; the controller hears of it after the
  /// frame.
  void setViewSize(Size size) {
    if (size == _size) return;
    _mark(OfficeViewChangeSource.layout);
    final old = _size;
    _size = size;
    if (!_initialized) {
      _tryInitialize();
      return;
    }
    if (size.isEmpty) return;
    _refitOrAnchor(old);
    _afterChange(deferReport: true, notify: false);
  }

  /// Forgets the document (the handle changed).
  void reset() {
    _stopMotion();
    _mark(OfficeViewChangeSource.layout);
    _lastState = null;
    _initialized = false;
    _layout = null;
    _parts = const [];
    _saved.clear();
    _lastZoom = null;
    _pinned = null;
    _current = 0;
    _t = ViewportTransform.identity;
    notifyListeners();
  }

  /// Re-reads the parts from the controller: initialises on the first parts,
  /// appends new ones without moving anything, rebuilds when sizes changed.
  void syncParts() {
    _mark(OfficeViewChangeSource.layout);
    final parts = owner.parts;
    if (parts.isEmpty) {
      if (_initialized) reset();
      return;
    }
    if (!_initialized) {
      _parts = parts;
      _tryInitialize();
      return;
    }
    final layout = _layout!;
    final old = _parts;
    var sameSizes = parts.length >= old.length;
    for (var i = 0; sameSizes && i < old.length; i++) {
      if (parts[i].size != old[i].size) sameSizes = false;
    }
    _parts = parts;
    if (!sameSizes) {
      _relayout();
      return;
    }
    var shift = Offset.zero;
    for (var i = old.length; i < parts.length; i++) {
      shift += layout.append(parts[i].size).originShift;
    }
    if (layout is StripLayout) layout.pending = !owner.partsFinal;
    if (!_gesturing && _motion == null) _t = _clamp(_t);
    if (shift != Offset.zero) {
      _t = _t.withOrigin(_t.origin + shift);
      for (final k in _saved.keys.toList()) {
        final v = _saved[k]!;
        _saved[k] = (v.$1.withOrigin(v.$1.origin + shift), v.$2, v.$3, v.$4);
      }
    }
    _afterChange(deferReport: true);
  }

  /// The options changed (scroll mode, zoom range, ...).
  void optionsChanged() {
    if (!_initialized) return;
    _mark(OfficeViewChangeSource.layout);
    final mode = _modeFor(_parts);
    if (mode != _mode) {
      _relayout();
      return;
    }
    final clamped = _clampScale(_t.scale);
    if ((clamped - _t.scale).abs() > 1e-6) {
      final t = _clamp(_t.zoomedAround(_size.center(Offset.zero), clamped));
      _t = _settle(t);
    }
    _afterChange(deferReport: false);
  }

  // ---------------------------------------------------------------------------
  // Initialisation and re-layout
  // ---------------------------------------------------------------------------

  OfficeScrollMode _modeFor(List<PartInfo> parts) {
    if (parts.isEmpty) return OfficeScrollMode.continuousVertical;
    return switch (parts.first.kind) {
      PartKind.page => options.pagesScrollMode,
      PartKind.slide => options.slidesScrollMode,
      PartKind.sheet => options.sheetsScrollMode,
    };
  }

  DocumentLayout _buildLayout(List<PartInfo> parts, OfficeScrollMode mode) {
    final sizes = [for (final p in parts) p.size];
    if (mode == OfficeScrollMode.singlePart) {
      return SinglePartLayout(
        padding: _decoration.padding,
        sizes: sizes,
        current: _current.clamp(0, parts.length - 1),
      );
    }
    return StripLayout(
      axis: mode == OfficeScrollMode.pagedHorizontal
          ? Axis.horizontal
          : Axis.vertical,
      gap: _decoration.gap,
      padding: _decoration.padding,
      sizes: sizes,
    )..pending = !owner.partsFinal;
  }

  void _tryInitialize() {
    if (_initialized || _size.isEmpty) return;
    final parts = _parts.isNotEmpty ? _parts : owner.parts;
    if (parts.isEmpty) return;
    _parts = parts;
    _mode = _modeFor(parts);
    _current = owner.currentPart.clamp(0, parts.length - 1);
    _layout = _buildLayout(parts, _mode);
    final kind = parts[_current].kind;

    final requested = owner.requestedZoom;
    final explicit = requested ?? options.initialZoom;
    final level =
        explicit ??
        (kind == PartKind.sheet
            ? const ZoomLevel.percent(100)
            : ZoomLevel.fitWidth);
    _level = level;
    _isFit = level is! ZoomPercent;
    _capFit = explicit == null && level is ZoomFitWidth;
    _zoomTarget = null;

    final scale = _clampScale(_scaleFor(level, _current, cap: _capFit));
    final pos = owner.takePendingPosition();
    var origin = Offset(
      0,
      _layout!.partRect(_current).top - _decoration.padding,
    );
    if (pos != null) origin = _layout!.partRect(_current).topLeft + pos;
    var t = _clamp(ViewportTransform(origin: origin, scale: scale));
    if (pos == null && isPaged) t = _targetForPart(_current, t);
    _t = t;
    _initialized = true;
    final reveal = _pendingReveal;
    _pendingReveal = null;
    _afterChange(deferReport: true, notify: false);
    if (reveal != null) revealRect(reveal.$1, reveal.$2);
  }

  /// Rebuilds the layout (sizes, decoration or mode changed), keeping the
  /// reader's place.
  void _relayout() {
    final old = _layout;
    if (old == null || _size.isEmpty) return;
    final cur = _current.clamp(0, math.max(0, _parts.length - 1)).toInt();
    final rel = _t.origin - old.partRect(cur).topLeft;
    _mode = _modeFor(_parts);
    _saved.clear();
    _layout = _buildLayout(_parts, _mode);
    var t = _t.withOrigin(_layout!.partRect(cur).topLeft + rel);
    if (_isFit) {
      t = t.zoomedAround(
        _size.center(Offset.zero),
        _clampScale(_scaleFor(_level, cur, cap: _capFit)),
      );
    }
    _t = _settle(_clamp(t));
    _afterChange(deferReport: true, notify: false);
  }

  void _refitOrAnchor(Size oldSize) {
    final l = _layout;
    if (l == null) return;
    final cur = _current.clamp(0, l.partCount - 1).toInt();
    final partTopLeft = l.partRect(cur).topLeft;
    final rel = _t.origin - partTopLeft;
    ViewportTransform t;
    if (_isFit) {
      final s = _clampScale(_scaleFor(_level, cur, cap: _capFit));
      t = ViewportTransform(origin: partTopLeft + rel, scale: s);
    } else if (oldSize.isEmpty) {
      t = _t;
    } else {
      // Keep the document point that was at the centre at the centre.
      final centreDoc =
          _t.origin + Offset(oldSize.width, oldSize.height) / (2 * _t.scale);
      final s = _clampScale(_t.scale);
      t = ViewportTransform(
        origin: centreDoc - Offset(_size.width, _size.height) / (2 * s),
        scale: s,
      );
    }
    _t = _settle(_clamp(t));
  }

  // ---------------------------------------------------------------------------
  // Transform updates
  // ---------------------------------------------------------------------------

  /// Clamps [t] and, in paged modes, settles it on the part it shows.
  ViewportTransform _settle(ViewportTransform t) {
    t = _clamp(t);
    final l = _layout;
    if (l is! StripLayout || !isPaged || l.partCount == 0) return t;
    final d = snap.decide(layout: l, t: t, viewport: _size, mainVelocity: 0);
    switch (d) {
      case SnapToPart(:final origin):
        return _clamp(t.withOrigin(origin));
      case FreeScroll(:final minMain, :final maxMain):
        final o = t.origin;
        return l.isVertical
            ? t.withOrigin(Offset(o.dx, o.dy.clamp(minMain, maxMain)))
            : t.withOrigin(Offset(o.dx.clamp(minMain, maxMain), o.dy));
    }
  }

  void _setTransform(ViewportTransform t) {
    _t = t;
    _afterChange(deferReport: false);
  }

  int _detectPart() {
    final l = _layout;
    if (l == null || l.partCount == 0) return _current;
    if (_pinned != null) return _pinned!.clamp(0, l.partCount - 1);
    if (l is! StripLayout) return _current;
    final line = l.isVertical
        ? _t.origin.dy + 0.35 * _size.height / _t.scale
        : _t.origin.dx + 0.35 * _size.width / _t.scale;
    return l.partAtMain(line) ?? _current;
  }

  void _afterChange({required bool deferReport, bool notify = true}) {
    if (_disposed) return;
    final p = _detectPart();
    final partChanged = p != _current;
    if (partChanged) _current = p;
    if (deferReport) {
      _queueReport(partChanged);
    } else {
      _report(partChanged);
    }
    if (notify) {
      notifyListeners();
    } else {
      _queueNotify();
    }
  }

  bool _notifyQueued = false;

  // State changed while the widget tree was being built: listeners are told
  // after the frame, the build itself already read the new state.
  void _queueNotify() {
    if (_notifyQueued) return;
    _notifyQueued = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _notifyQueued = false;
      if (!_disposed) notifyListeners();
    });
  }

  void _queueReport(bool partChanged) {
    _queuedSource = _source;
    if (_reportQueued) return;
    _reportQueued = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _reportQueued = false;
      final source = _queuedSource;
      _queuedSource = null;
      if (_disposed) return;
      _report(true, source);
    });
  }

  void _report(bool partChanged, [OfficeViewChangeSource? source]) {
    if (!_initialized) return;
    if (partChanged) owner.viewportPartChanged(_current);
    final z = zoomState;
    if (z != _lastZoom) {
      _lastZoom = z;
      owner.viewportZoomChanged(z);
    }
    final state = OfficeViewState(
      part: _current,
      zoom: z.level,
      position: viewPosition,
    );
    if (state != _lastState) {
      _lastState = state;
      owner.viewportViewStateChanged(state, source ?? _source);
    }
  }

  // ---------------------------------------------------------------------------
  // Motion
  // ---------------------------------------------------------------------------

  void _stopMotion() {
    _settleTimer?.cancel();
    _settleTimer = null;
    if (_motion != null) {
      _motion = null;
      _ticker?.stop();
    }
    _zoomTarget = null;
  }

  void _run(_Motion m) {
    m.source = _source;
    _motion = m;
    _ticker ??= _vsync.createTicker(_onTick);
    if (_ticker!.isActive) _ticker!.stop();
    _ticker!.start();
    notifyListeners();
  }

  void _onTick(Duration elapsed) {
    final m = _motion;
    if (m == null || _disposed) return;
    _source = m.source;
    final done = m.isDone(elapsed);
    _t = done && m is _TweenMotion ? m.to : m.valueAt(elapsed);
    if (done) {
      _motion = null;
      _ticker?.stop();
      _zoomTarget = null;
    }
    _afterChange(deferReport: false);
  }

  void _animateTo(
    ViewportTransform target, {
    Duration duration = const Duration(milliseconds: 260),
    Curve curve = Curves.easeOutCubic,
    bool snapping = false,
  }) {
    if (reduceMotion || duration == Duration.zero || _t == target) {
      _stopMotion();
      _t = target;
      _zoomTarget = null;
      _afterChange(deferReport: false);
      return;
    }
    _run(_TweenMotion(_t, target, duration, curve, snapping));
  }

  // ---------------------------------------------------------------------------
  // Gestures
  // ---------------------------------------------------------------------------

  /// Runs [action] as the user's: view changes it causes, also through
  /// controller calls (the keyboard zooms and turns pages that way), report
  /// [OfficeViewChangeSource.user].
  void runAsUser(void Function() action) {
    _userDepth++;
    try {
      _source = OfficeViewChangeSource.user;
      action();
    } finally {
      _userDepth--;
    }
  }

  void _mark(OfficeViewChangeSource source) =>
      _source = _userDepth > 0 ? OfficeViewChangeSource.user : source;

  /// A pan/pinch gesture starts at [focal] (viewport coordinates).
  void interactionStart(Offset focal) {
    if (!_initialized) return;
    _mark(OfficeViewChangeSource.user);
    _stopMotion();
    _pinned = null;
    _gesturing = true;
    _gStart = _t;
    _gFocal0 = focal;
    _gFocal = focal;
    _gPan = panEnabled;
    _gZoom = zoomEnabled;
    _gZoomed = false;
    _resetPanAxes();
    notifyListeners();
  }

  /// The number of pointers changed: the recogniser restarts its scale at 1,
  /// so continue from the current transform and [focal].
  void interactionRebase(Offset focal) {
    if (!_gesturing) return;
    _gStart = _t;
    _gFocal0 = focal;
    _gFocal = focal;
    _resetPanAxes();
  }

  /// Decides afresh, at the current scale, which axes a drag may move along.
  /// An axis the content does not overflow stays put (no sideways stretch at
  /// fit width), except the strip's scrolling axis, which keeps its bounce.
  void _resetPanAxes() {
    final (lo, hi) = originBounds(_gStart.scale);
    final l = _layout;
    final main = l is StripLayout ? l.axis : null;
    _gCanX = hi.dx - lo.dx > 0.5 || main == Axis.horizontal;
    _gCanY = hi.dy - lo.dy > 0.5 || main == Axis.vertical;
    _gLock = options.directionalPanLock ? _PanLock.undecided : _PanLock.free;
  }

  /// The part of a drag (or fling) [d] the view follows: blocked axes drop
  /// out and, with [OfficeViewOptions.directionalPanLock], a drag that
  /// starts along an axis stays on it until the finger lifts.
  Offset _lockPan(Offset d, {bool decide = true}) {
    final dx = _gCanX ? d.dx : 0.0;
    final dy = _gCanY ? d.dy : 0.0;
    if (!_gCanX || !_gCanY) return Offset(dx, dy);
    if (decide &&
        _gLock == _PanLock.undecided &&
        d.distance >= _lockDecisionDistance) {
      _gLock = _decideLock(d);
    }
    return switch (_gLock) {
      _PanLock.vertical => Offset(0, dy),
      _PanLock.horizontal => Offset(dx, 0),
      _PanLock.free => Offset(dx, dy),
      // Too short to tell yet: follow the larger component only.
      _PanLock.undecided =>
        dx.abs() >= dy.abs() ? Offset(dx, 0) : Offset(0, dy),
    };
  }

  _PanLock _decideLock(Offset d) {
    final l = _layout;
    final main = l is StripLayout ? l.axis : null;
    // The strip's own scrolling axis gets the wider cone.
    final vTan = main == Axis.vertical ? _mainLockTan : _crossLockTan;
    final hTan = main == Axis.horizontal ? _mainLockTan : _crossLockTan;
    final ax = d.dx.abs();
    final ay = d.dy.abs();
    if (ax <= ay * vTan) return _PanLock.vertical;
    if (ay <= ax * hTan) return _PanLock.horizontal;
    return _PanLock.free;
  }

  /// tan(35°): a drag within 35 degrees of the scrolling axis locks to it.
  static const double _mainLockTan = 0.7;

  /// tan(30°): the cone around the other axis.
  static const double _crossLockTan = 0.577;

  /// How far (logical px) a drag travels before its direction is decided.
  static const double _lockDecisionDistance = 10;

  /// Whether part [part] fits the viewport along the main axis (so a paged
  /// view treats it like a page of a pager).
  bool partFits(int part) {
    final l = _layout;
    if (l is! StripLayout || part < 0 || part >= l.partCount) return true;
    final view = l.isVertical ? _size.height : _size.width;
    return l.mainLength(part) * _t.scale <= view + 0.5;
  }

  /// The gesture moved: [scale] is relative to the start and [focal] the
  /// current focal point. The result is
  /// `start.zoomedAround(focal0, s0 * scale).panned(focal - focal0)` with
  /// rubber-banding at the edges.
  void interactionUpdate({required Offset focal, required double scale}) {
    if (!_gesturing) return;
    _mark(OfficeViewChangeSource.user);
    _gFocal = focal;
    var t = _gStart;
    if (_gZoom && (scale - 1).abs() > 1e-4) {
      final s = _rubberScale(_gStart.scale * scale);
      t = _gStart.zoomedAround(_gFocal0, s);
      if (!_gZoomed && (scale - 1).abs() > 0.005) {
        _gZoomed = true;
        _isFit = false;
        _capFit = false;
        _zoomTarget = null;
      }
    }
    if (_gPan) {
      // A pinch follows the fingers exactly; a plain drag keeps its axis.
      final d = focal - _gFocal0;
      t = t.panned(_gZoomed ? d : _lockPan(d));
    }
    if (!_gZoomed && !_gPan) return;
    t = t.withOrigin(_rubberOrigin(t.origin, t.scale));
    _t = t;
    _afterChange(deferReport: false);
  }

  /// The gesture ended with [velocity] (logical px/s of the content).
  void interactionEnd(Offset velocity) {
    if (!_gesturing) return;
    _mark(OfficeViewChangeSource.user);
    _gesturing = false;
    // The fling keeps the drag's axis.
    if (!_gZoomed) velocity = _lockPan(velocity, decide: false);
    final l = _layout!;
    var t = _t;
    final s = _clampScale(t.scale);
    final zoomFix = (s - t.scale).abs() > 1e-6;
    if (zoomFix) t = t.zoomedAround(_gFocal, s);
    final clamped = _clamp(t);
    final out = clamped.origin != t.origin;

    if (isPaged && l is StripLayout && l.partCount > 0) {
      final mainV = l.isVertical ? -velocity.dy : -velocity.dx;
      final decision = snap.decide(
        layout: l,
        t: clamped,
        viewport: _size,
        mainVelocity: mainV / clamped.scale,
      );
      switch (decision) {
        case SnapToPart(:final origin):
          // The cross axis keeps its (clamped) position.
          final target = _clamp(
            clamped.withOrigin(
              l.isVertical
                  ? Offset(clamped.origin.dx, origin.dy)
                  : Offset(origin.dx, clamped.origin.dy),
            ),
          );
          _animateTo(
            target,
            duration: const Duration(milliseconds: 280),
            snapping: true,
          );
          return;
        case FreeScroll(:final minMain, :final maxMain):
          if (zoomFix || out) {
            _animateTo(clamped, duration: const Duration(milliseconds: 220));
            return;
          }
          final (lo, hi) = originBounds(t.scale);
          _fling(
            t,
            velocity,
            l.isVertical ? Offset(lo.dx, minMain) : Offset(minMain, lo.dy),
            l.isVertical ? Offset(hi.dx, maxMain) : Offset(maxMain, hi.dy),
          );
          return;
      }
    }

    if (zoomFix || out) {
      _animateTo(clamped, duration: const Duration(milliseconds: 220));
      return;
    }
    if (_gPan && !_gZoomed && velocity.distance >= 50) {
      final (lo, hi) = originBounds(t.scale);
      _fling(t, velocity, lo, hi);
    } else {
      notifyListeners();
    }
  }

  void _fling(ViewportTransform t, Offset velocity, Offset lo, Offset hi) {
    if (reduceMotion) {
      _t = _clamp(t);
      _afterChange(deferReport: false);
      return;
    }
    // Content moves with the finger, so the origin moves against it.
    final originV = -velocity / t.scale;
    _run(
      _FlingMotion(
        start: t,
        originVelocity: originV,
        minOrigin: lo,
        maxOrigin: hi,
      ),
    );
  }

  /// Zooms by [factor] around [focal] at once (wheel and keyboard).
  void zoomByFactor(double factor, Offset focal) {
    if (!_initialized || !zoomEnabled) return;
    _mark(OfficeViewChangeSource.user);
    _stopMotion();
    _pinned = null;
    final s = _clampScale(_t.scale * factor);
    _isFit = false;
    _capFit = false;
    _setTransform(_settleWithoutSnap(_t.zoomedAround(focal, s)));
    _scheduleSettle();
  }

  ViewportTransform _settleWithoutSnap(ViewportTransform t) => _clamp(t);

  /// Moves the view by [deltaPx] logical pixels (wheel, keys, scrollbar).
  void scrollBy(Offset deltaPx, {bool animate = false}) {
    if (!_initialized) return;
    _mark(OfficeViewChangeSource.user);
    if (animate && !reduceMotion) {
      final base = _motion is _TweenMotion ? (_motion as _TweenMotion).to : _t;
      _pinned = null;
      _animateTo(
        _clamp(base.panned(-deltaPx)),
        duration: const Duration(milliseconds: 140),
      );
      return;
    }
    _stopMotion();
    _pinned = null;
    _setTransform(_clamp(_t.panned(-deltaPx)));
    _scheduleSettle();
  }

  /// Puts the origin at [origin] (clamped); used by scrollbar thumbs.
  void jumpOriginTo(Offset origin) {
    if (!_initialized) return;
    _mark(OfficeViewChangeSource.user);
    _stopMotion();
    _pinned = null;
    _setTransform(_clamp(_t.withOrigin(origin)));
    _scheduleSettle();
  }

  /// Replaces the transform (clamped); for tests and restore logic.
  void jumpTo(ViewportTransform t) {
    if (!_initialized) return;
    _mark(OfficeViewChangeSource.api);
    _stopMotion();
    _setTransform(_clamp(t));
  }

  // In paged modes a wheel or key scroll settles on a part once it pauses.
  void _scheduleSettle() {
    if (!isPaged) return;
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(milliseconds: 160), () {
      _settleTimer = null;
      if (_disposed || !_initialized) return;
      // Only wheel, key and scrollbar scrolling schedule a settle.
      _source = OfficeViewChangeSource.user;
      final target = _settle(_t);
      if (target != _t) {
        _animateTo(
          target,
          duration: const Duration(milliseconds: 240),
          snapping: true,
        );
      }
    });
  }

  /// Scrolls to the top (or [end]: bottom) of the whole document.
  void scrollToExtreme({required bool end}) {
    if (!_initialized) return;
    _mark(OfficeViewChangeSource.user);
    final (lo, hi) = originBounds(_t.scale);
    _pinned = null;
    final o = end ? hi : lo;
    _animateTo(
      _clamp(_t.withOrigin(Offset(_t.origin.dx.clamp(lo.dx, hi.dx), o.dy))),
      duration: const Duration(milliseconds: 240),
    );
  }

  /// Double-tap: zoom in around [focal], or back out when already zoomed.
  void toggleZoomAt(Offset focal) {
    if (!_initialized || !zoomEnabled || !options.doubleTapZoomEnabled) {
      return;
    }
    _mark(OfficeViewChangeSource.user);
    final rest = _clampScale(
      _scaleFor(
        _capFit || _level is! ZoomFitWidth ? ZoomLevel.fitWidth : _level,
        _current,
        cap: _capFit,
      ),
    );
    final zoomedIn = _t.scale > rest * 1.25;
    if (zoomedIn) {
      _zoomTo(rest, focal, level: ZoomLevel.fitWidth, fit: true, cap: _capFit);
    } else {
      _zoomTo(_clampScale(rest * 2), focal);
    }
  }

  // ---------------------------------------------------------------------------
  // Binding (controller -> viewport)
  // ---------------------------------------------------------------------------

  @override
  void setZoom(ZoomLevel level, {Offset? focalPoint}) {
    if (!_initialized) return;
    _mark(OfficeViewChangeSource.api);
    final scale = _clampScale(_scaleFor(level, _current));
    final isFit = level is! ZoomPercent;
    _zoomTo(scale, focalPoint, level: isFit ? level : null, fit: isFit);
  }

  void _zoomTo(
    double scale,
    Offset? focal, {
    ZoomLevel? level,
    bool fit = false,
    bool cap = false,
  }) {
    _stopMotion();
    final f = focal ?? _size.center(Offset.zero);
    var t = _t.zoomedAround(f, scale);
    t = _settle(t);
    _isFit = fit;
    _capFit = cap && fit;
    if (level != null) _level = level;
    _zoomTarget = fit ? level : ZoomLevel.percent(scale / _p2l * 100);
    _animateTo(
      t,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeInOutCubic,
    );
  }

  ViewportTransform _targetForPart(int part, ViewportTransform base) {
    final l = _layout!;
    var origin = base.origin;
    if (l is StripLayout && isPaged) {
      final visible = (l.isVertical ? _size.height : _size.width) / base.scale;
      final main = snap.alignedMain(
        layout: l,
        part: part,
        visibleMain: visible,
      );
      origin = l.isVertical ? Offset(origin.dx, main) : Offset(main, origin.dy);
    } else {
      final top = l.partRect(part).topLeft;
      final pad = _decoration.padding;
      origin = l is StripLayout && !l.isVertical
          ? Offset(top.dx - pad, origin.dy)
          : Offset(origin.dx, top.dy - pad);
    }
    return _clamp(base.withOrigin(origin));
  }

  @override
  void applyViewState(OfficeViewState state, Duration duration) {
    final l = _layout;
    if (!_initialized || l == null || l.partCount == 0) return;
    _mark(OfficeViewChangeSource.applied);
    _stopMotion();
    final part = state.part.clamp(0, l.partCount - 1).toInt();
    if (l is SinglePartLayout && part != l.current) {
      _saved[l.current] = (_t, _level, _isFit, _capFit);
      l.current = part;
    }
    // Report this part (not the one under the reading line, which depends
    // on the viewport's height) until the reader moves. Leaving `_current`
    // to the detection makes the report tell the controller.
    _pinned = part;
    final level = state.zoom;
    _isFit = level is! ZoomPercent;
    _capFit = false;
    if (_isFit) _level = level;
    _zoomTarget = null;
    final base = ViewportTransform(
      origin: _t.origin,
      scale: _clampScale(_scaleFor(level, part)),
    );
    final position = state.position;
    final target = position == null
        ? _targetForPart(part, base)
        : _clamp(base.withOrigin(l.partRect(part).topLeft + position));
    if (duration == Duration.zero) {
      _t = target;
      _afterChange(deferReport: false);
    } else {
      _animateTo(target, duration: duration, curve: Curves.easeOut);
    }
  }

  @override
  void goToPart(int part) {
    final l = _layout;
    if (!_initialized || l == null || part < 0 || part >= l.partCount) return;
    _mark(OfficeViewChangeSource.api);
    _stopMotion();
    _pinned = part;
    if (l is SinglePartLayout) {
      _switchSinglePart(l, part);
      return;
    }
    _current = part;
    final base = _t;
    _animateTo(
      _targetForPart(part, base),
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeInOutCubic,
    );
    // The part is known up front: tell the controller even if a clamped end
    // of the document keeps it from being aligned.
  }

  void _switchSinglePart(SinglePartLayout l, int part) {
    if (part == l.current) {
      _afterChange(deferReport: false);
      return;
    }
    _saved[l.current] = (_t, _level, _isFit, _capFit);
    l.current = part;
    _current = part;
    final saved = _saved[part];
    if (saved != null) {
      _t = saved.$1;
      _level = saved.$2;
      _isFit = saved.$3;
      _capFit = saved.$4;
    } else {
      final kind = _parts[part].kind;
      final level =
          options.initialZoom ??
          (kind == PartKind.sheet
              ? const ZoomLevel.percent(100)
              : ZoomLevel.fitWidth);
      _level = level;
      _isFit = level is! ZoomPercent;
      _capFit = options.initialZoom == null && level is ZoomFitWidth;
      final scale = _clampScale(_scaleFor(level, part, cap: _capFit));
      _t = _clamp(
        ViewportTransform(
          origin: Offset(0, -_decoration.padding + l.partRect(part).top),
          scale: scale,
        ),
      );
    }
    _zoomTarget = null;
    _afterChange(deferReport: false);
  }

  @override
  void revealRect(int part, Rect? rect) {
    final l = _layout;
    if (!_initialized || l == null) {
      _pendingReveal = (part, rect);
      return;
    }
    if (part < 0 || part >= l.partCount) return;
    _mark(OfficeViewChangeSource.api);
    if (rect == null) {
      goToPart(part);
      return;
    }
    final base = _motion is _TweenMotion ? (_motion as _TweenMotion).to : _t;
    _stopMotion();
    _pinned = part;
    if (l is SinglePartLayout) _switchSinglePart(l, part);
    _current = part;
    final doc = rect.shift(l.partRect(part).topLeft);
    final b = l is SinglePartLayout ? _t : base;
    final w = _size.width / b.scale;
    final h = _size.height / b.scale;
    final view = Rect.fromLTWH(b.origin.dx, b.origin.dy, w, h);
    final margin = 12 / b.scale;
    double axis(
      double lo,
      double hi,
      double viewLo,
      double viewSize,
      double anchor,
    ) {
      final size = hi - lo;
      if (size + 2 * margin > viewSize) return lo - margin;
      if (lo - margin >= viewLo && hi + margin <= viewLo + viewSize) {
        return viewLo; // already visible
      }
      return ((lo + hi) / 2 - viewSize * anchor).toDouble();
    }

    final origin = Offset(
      axis(doc.left, doc.right, view.left, w, 0.5),
      axis(doc.top, doc.bottom, view.top, h, 0.4),
    );
    var target = b.withOrigin(origin);
    // Parts that fit the viewport in a pager settle centred.
    target = _settle(target);
    _animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOutCubic,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _settleTimer?.cancel();
    _ticker?.dispose();
    _ticker = null;
    super.dispose();
  }
}
