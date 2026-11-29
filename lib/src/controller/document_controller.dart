import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../api/cancellation.dart';
import '../api/handle.dart';
import '../api/links.dart';
import '../api/open_options.dart';
import '../api/outline.dart';
import '../api/parts.dart';
import '../api/text.dart';
import '../errors.dart';
import '../registry.dart';
import '../source.dart';
import '../support/lru.dart';
import '../view/view_options.dart';
import 'load_status.dart';
import 'render_caches.dart';
import 'search_controller.dart';
import 'selection.dart';
import 'view_state.dart';
import 'viewport_binding.dart';
import 'zoom.dart';

/// Drives an `OfficeDocumentView`: loads documents, and owns the part, zoom,
/// search and selection state. Create one in your State (or a host
/// controller), pass it to the view and call [dispose] when done.
///
/// ```dart
/// final controller = OfficeDocumentController();
/// await controller.load(DocumentSource.file(path));
/// controller.zoomListenable.addListener(() { ... });
/// ```
///
/// The controller is a [ChangeNotifier] that notifies on every change; use the
/// fine-grained listenables ([statusListenable], [partsListenable],
/// [currentPartListenable], [zoomListenable], [selectionListenable], [search],
/// [viewStateListenable]) to rebuild only what changed.
///
/// Every reader action can be observed and replayed: [viewStateListenable]
/// (part, zoom and position, every frame of a scroll, pinch or fling, with
/// [viewChangeSource]) and [applyViewState]; [selectionListenable] and
/// [setSelection]; [search] (query, hits, [OfficeSearchController.goToHit]).
/// That is enough to show one device's view on another: send the states as
/// JSON and apply them there.
///
/// One view may attach to a controller at a time. Navigation requested before
/// a view attaches is remembered and applied when it does.
class OfficeDocumentController extends ChangeNotifier {
  OfficeDocumentController({
    OfficeEngineRegistry? registry,
    OfficeViewOptions viewOptions = const OfficeViewOptions(),
    List<double> zoomSteps = defaultZoomSteps,
    double pointsToLogicalPixels = defaultPointsToLogicalPixels,
  }) : assert(zoomSteps.length > 1),
       assert(pointsToLogicalPixels > 0),
       _registry = registry ?? OfficeEngineRegistry.instance,
       _zoomSteps = List.unmodifiable(List<double>.of(zoomSteps)..sort()),
       _pointsToLogicalPixels = pointsToLogicalPixels,
       // ignore: prefer_initializing_formals
       _viewOptions = viewOptions {
    search = OfficeSearchController.internal(this);
    _zoomNotifier = ValueNotifier(_computeZoom());
  }

  final OfficeEngineRegistry _registry;
  final List<double> _zoomSteps;
  final double _pointsToLogicalPixels;

  /// Logical pixels per point at 100% zoom (96/72 by default; the
  /// [OfficeViewOptions.pointsToLogicalPixels] option overrides it).
  double get pointsToLogicalPixels =>
      _viewOptions.pointsToLogicalPixels ?? _pointsToLogicalPixels;

  /// The zoom percentages [zoomIn] and [zoomOut] step through.
  List<double> get zoomSteps {
    final custom = _viewOptions.zoomSteps;
    if (custom == null || custom.length < 2) return _zoomSteps;
    return List.unmodifiable(List<double>.of(custom)..sort());
  }

  /// Search over the open document.
  late final OfficeSearchController search;

  // --- status ---------------------------------------------------------------
  final ValueNotifier<OfficeLoadStatus> _status = ValueNotifier(
    const LoadIdle(),
  );
  OfficeDocumentHandle? _handle;
  final ValueNotifier<List<PartInfo>> _parts = ValueNotifier(const []);
  final ValueNotifier<int> _currentPartNotifier = ValueNotifier(0);
  final ValueNotifier<OfficeViewState> _viewStateNotifier = ValueNotifier(
    const OfficeViewState(),
  );
  OfficeViewChangeSource _viewChangeSource = OfficeViewChangeSource.layout;
  int _currentPart = 0;
  late final ValueNotifier<OfficeZoom> _zoomNotifier;
  final ValueNotifier<DocumentTextSelection?> _selection = ValueNotifier(null);
  bool _disposed = false;

  // --- load bookkeeping -------------------------------------------------------
  int _loadSeq = 0;
  CancellationSource? _loadCancel;
  DocumentSource? _source;
  OpenOptions _baseOptions = const OpenOptions();
  int? _pendingPart;
  int? _queuedPart;
  ZoomLevel? _pendingZoom;
  StreamSubscription<PartsUpdate>? _partsSub;

  // --- view plumbing ------------------------------------------------------------
  OfficeViewportBinding? _binding;
  (int, Rect?)? _pendingReveal;
  OfficeViewOptions _viewOptions;
  RenderCaches? _caches;
  Offset? _pendingPosition;

  // --- zoom -----------------------------------------------------------------------
  // What was asked for, or the last level the view reported. Null until a
  // document asks for one: the view then picks its per-kind default.
  ZoomLevel? _requestedLevel;
  ZoomLevel _level = ZoomLevel.fitWidth;
  // The zoom as reported by the attached view, null while it has not laid the
  // document out.
  OfficeZoom? _boundZoom;

  // --- content caches (per handle) ----------------------------------------------
  ByteBudgetLru<int, PartText>? _textCache;
  final Map<int, List<PartLink>> _linkCache = {};
  List<OutlineNode>? _outlineCache;

  // ===========================================================================
  // Status
  // ===========================================================================

  /// Where loading is. Switch on the sealed [OfficeLoadStatus].
  ValueListenable<OfficeLoadStatus> get statusListenable => _status;

  OfficeLoadStatus get status => _status.value;

  /// The coarse phase of [status].
  OfficeLoadState get state => _status.value.state;

  /// The open handle, or null unless [state] is ready.
  OfficeDocumentHandle? get handle => _handle;

  /// The error of a failed load, or of the password prompt.
  OfficeError? get error => switch (_status.value) {
    LoadFailed(:final error) => error,
    LoadPasswordNeeded(:final error) => error,
    _ => null,
  };

  // ===========================================================================
  // Parts and navigation
  // ===========================================================================

  /// The parts known so far; grows for progressive documents.
  ValueListenable<List<PartInfo>> get partsListenable => _parts;

  List<PartInfo> get parts => _parts.value;

  /// False while the engine may still discover parts.
  bool get partsFinal => _handle?.partsFinal ?? true;

  /// The index of the current part.
  ValueListenable<int> get currentPartListenable => _currentPartNotifier;

  int get currentPart => _currentPart;

  bool get hasNext => _currentPart + 1 < parts.length;
  bool get hasPrevious => _currentPart > 0;

  /// Makes [index] the current part and scrolls to it.
  ///
  /// Out-of-range indices are ignored, except beyond the parts discovered so
  /// far of a progressive document: those wait until the part arrives (and
  /// clamp to the last part when the document turns out shorter). Before a
  /// document is open the request is applied once it is. Before a view is
  /// attached only the state changes; the view scrolls when it attaches.
  void goToPart(int index) {
    if (index < 0) return;
    final h = _handle;
    if (h == null) {
      _pendingPart = index;
      return;
    }
    if (index >= parts.length) {
      if (!h.partsFinal) _queuedPart = index;
      return;
    }
    _queuedPart = null;
    if (index == _currentPart) return;
    _setCurrentPart(index);
    _notify();
    _binding?.goToPart(index);
  }

  void nextPart() => goToPart(_currentPart + 1);
  void previousPart() => goToPart(_currentPart - 1);
  void firstPart() => goToPart(0);
  void lastPart() => goToPart(parts.length - 1);

  /// Follows a link target: a [PartTarget] navigates (and zooms, if it asks
  /// to), a [NamedTarget] is resolved through the engine. Returns whether
  /// something happened. A [UriTarget] is the host's to open: returns false.
  Future<bool> goToTarget(LinkTarget target) async {
    switch (target) {
      case UriTarget():
        return false;
      case PartTarget(:final part, :final position, :final zoomPercent):
        if (part < 0 || (part >= parts.length && partsFinal)) return false;
        if (zoomPercent != null) setZoom(ZoomLevel.percent(zoomPercent));
        if (position != null) {
          reveal(part, Rect.fromLTWH(position.dx, position.dy, 1, 1));
        } else {
          goToPart(part);
        }
        return true;
      case NamedTarget(:final name):
        final h = _handle;
        if (h == null) return false;
        final resolved = await h.resolveNamedTarget(name);
        if (resolved == null || !identical(h, _handle)) return false;
        return goToTarget(resolved);
    }
  }

  /// Navigates to [part] and scrolls [rect] (part points) into view, e.g. a
  /// search hit. [rect] null shows the top of the part. Waits for a view to
  /// attach if none has.
  void reveal(int part, [Rect? rect]) {
    goToPart(part);
    final binding = _binding;
    if (binding == null) {
      _pendingReveal = (part, rect);
    } else {
      binding.revealRect(part, rect);
    }
  }

  // ===========================================================================
  // Loading
  // ===========================================================================

  /// Loads [source], replacing the current document.
  ///
  /// A newer [load] **cancels** the one before it: the superseded open is
  /// told to stop through its `CancellationToken`, and if it finishes anyway
  /// its handle is closed unused. The previous document is detached at once
  /// and closed in the background, so a slow `close()` never delays the next
  /// open.
  ///
  /// [initialPart] and [initialZoom] set where the reader starts; [restore]
  /// (from an earlier [viewState]) sets both. The password in [options] is
  /// used for this attempt only; it is not remembered.
  ///
  /// Completes when the load has settled: ready, password needed, failed or
  /// superseded.
  Future<void> load(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
    int? initialPart,
    ZoomLevel? initialZoom,
    OfficeViewState? restore,
  }) {
    _source = source;
    _baseOptions = options.copyWith(clearPassword: true);
    return _run(
      source,
      options,
      attempts: options.password != null ? 1 : 0,
      initialPart: initialPart ?? restore?.part,
      initialZoom: initialZoom ?? restore?.zoom,
      initialPosition: restore?.position,
    );
  }

  /// Tries [password] on a document that asked for one. Does nothing unless
  /// [status] is [LoadPasswordNeeded]. A wrong password leaves the status at
  /// [LoadPasswordNeeded] with `previousAttemptFailed: true`.
  Future<void> unlock(String password) {
    final s = _status.value;
    final source = _source;
    if (s is! LoadPasswordNeeded || source == null) return Future.value();
    return _run(
      source,
      _baseOptions.copyWith(password: password),
      attempts: s.attempts + 1,
      initialPart: _pendingPart,
      initialZoom: _pendingZoom,
      initialPosition: _pendingPosition,
    );
  }

  /// Gives up on a password prompt: [status] becomes [LoadFailed] with a
  /// [PasswordRequiredError]; [reload] asks again.
  void cancelUnlock() {
    if (_status.value is! LoadPasswordNeeded) return;
    _setStatus(
      const LoadFailed(PasswordRequiredError('Password entry was cancelled.')),
    );
    _notify();
  }

  /// Opens the last source again, keeping the reading position. A password
  /// is not remembered, so a protected document asks again.
  Future<void> reload() {
    final source = _source;
    if (source == null) return Future.value();
    final state = viewState;
    return _run(
      source,
      _baseOptions,
      attempts: 0,
      initialPart: state.part,
      initialZoom: state.zoom,
      initialPosition: state.position,
    );
  }

  /// Cancels any load, closes the document and returns to [LoadIdle].
  void unload() {
    _loadSeq++;
    _loadCancel?.cancel('unloaded');
    _loadCancel = null;
    _detachHandle();
    _source = null;
    _pendingPart = null;
    _queuedPart = null;
    _pendingZoom = null;
    _pendingPosition = null;
    _currentPart = 0;
    _currentPartNotifier.valueOrSkip(this, 0);
    _resetZoom();
    _setStatus(const LoadIdle());
    _notify();
  }

  Future<void> _run(
    DocumentSource source,
    OpenOptions options, {
    required int attempts,
    int? initialPart,
    ZoomLevel? initialZoom,
    Offset? initialPosition,
  }) async {
    if (_disposed) return;
    final seq = ++_loadSeq;
    _loadCancel?.cancel('superseded by a newer load');
    final cancel = CancellationSource.linked(options.cancel);
    _loadCancel = cancel;

    final hadHandle = _handle != null;
    _detachHandle();
    // A goToPart() made before this document opened is kept for it.
    _pendingPart = initialPart ?? _pendingPart;
    _pendingZoom = initialZoom;
    _pendingPosition = initialPosition;
    _queuedPart = null;
    _currentPart = 0;
    _currentPartNotifier.valueOrSkip(this, 0);
    _resetZoom();
    _setStatus(const LoadLoading());
    _notify();

    // Let the spinner paint before a (possibly synchronous-heavy) open.
    if (hadHandle) await Future<void>.delayed(Duration.zero);
    if (_disposed || seq != _loadSeq) return;

    final effective = options.copyWith(
      cancel: cancel.token,
      onProgress: (fraction) {
        if (_disposed || seq != _loadSeq) return;
        _setStatus(LoadLoading(progress: fraction));
        options.onProgress?.call(fraction);
      },
    );

    OfficeDocumentHandle? opened;
    OfficeError? failure;
    var cancelled = false;
    try {
      opened = await _registry.open(source, options: effective);
    } on OperationCancelledException {
      cancelled = true;
    } on OfficeError catch (e) {
      failure = e;
    } catch (e, st) {
      debugPrint('OfficeDocumentController: open failed: $e\n$st');
      failure = UnexpectedEngineError(e, st);
    }

    if (_disposed || seq != _loadSeq) {
      // Superseded or disposed: release whatever this load produced.
      if (opened != null) _closeDetached(opened);
      return;
    }
    _loadCancel = null;

    if (cancelled) {
      // The host's own token fired: nothing is open.
      _setStatus(const LoadIdle());
    } else if (failure is PasswordRequiredError) {
      _setStatus(
        LoadPasswordNeeded(
          previousAttemptFailed:
              attempts > 0 || failure is IncorrectPasswordError,
          attempts: attempts,
          error: failure,
        ),
      );
    } else if (failure != null) {
      _setStatus(LoadFailed(failure));
    } else {
      _adopt(opened!);
    }
    _notify();
  }

  /// Makes [opened] the current handle.
  void _adopt(OfficeDocumentHandle opened) {
    _handle = opened;
    if (_viewOptions.sheetHeaders) opened.setSheetHeaders(true);
    _textCache = ByteBudgetLru<int, PartText>(maxBytes: 8 * 1024 * 1024);
    _partsSub = opened.partsUpdates.listen(_onPartsUpdate);
    _parts.valueOrSkip(this, opened.parts);

    var target = _pendingPart ?? 0;
    _pendingPart = null;
    if (target >= opened.parts.length) {
      if (!opened.partsFinal) _queuedPart = target;
      target = opened.parts.isEmpty ? 0 : opened.parts.length - 1;
    }
    _currentPart = target;
    _currentPartNotifier.valueOrSkip(this, target);
    _setStatus(LoadReady(opened));

    // The view applies the requested zoom when it lays the document out.
    final zoom = _pendingZoom;
    _pendingZoom = null;
    _requestedLevel = zoom;
    if (zoom != null) _applyHeadlessLevel(zoom);
    _refreshZoom();
  }

  void _onPartsUpdate(PartsUpdate update) {
    if (_disposed) return;
    final known = _parts.value.length;
    _caches?.evictParts(update.changed.where((i) => i < known));
    // Once the document is final its bookmarks resolve: links cached while it
    // was paginating may hold unresolved names.
    if (update.isFinal) _linkCache.clear();
    // A part whose content changed (NUMPAGES settled) has new text and links.
    for (final i in update.changed) {
      if (i < known) {
        _textCache?.remove(i);
        _linkCache.remove(i);
      }
    }
    _parts.valueOrSkip(this, update.parts);
    final queued = _queuedPart;
    if (queued != null) {
      int? target;
      if (queued < update.parts.length) {
        target = queued;
      } else if (update.isFinal && update.parts.isNotEmpty) {
        target = update.parts.length - 1;
      }
      if (queued < update.parts.length || update.isFinal) _queuedPart = null;
      if (target != null && target != _currentPart) {
        _setCurrentPart(target);
        _binding?.goToPart(target);
      }
    }
    _refreshZoom();
    _notify();
  }

  /// Drops the current handle (closing it in the background) and everything
  /// derived from it.
  void _detachHandle() {
    final previous = _handle;
    _handle = null;
    unawaited(_partsSub?.cancel());
    _partsSub = null;
    _textCache?.clear();
    _textCache = null;
    _linkCache.clear();
    _outlineCache = null;
    search.clear();
    _caches?.resetForNewDocument();
    _selection.valueOrSkip(this, null);
    _parts.valueOrSkip(this, const []);
    if (previous != null) _closeDetached(previous);
  }

  /// Closes [handle] without awaiting it; failures are logged, not thrown.
  void _closeDetached(OfficeDocumentHandle handle) {
    unawaited(
      Future<void>.sync(handle.close).catchError((Object e) {
        debugPrint('OfficeDocumentController: close failed: $e');
      }),
    );
  }

  /// Where the reader is (part, zoom and position) while a view shows the
  /// document: updated on every change, each frame of a scroll, pinch,
  /// fling or animation included. [viewChangeSource] says what caused the
  /// latest value. It does not notify the controller itself (that would
  /// rebuild on every scroll frame).
  ///
  /// To mirror a view elsewhere, send `value.toJson()` when the source is
  /// [OfficeViewChangeSource.user] or [OfficeViewChangeSource.api] (throttled
  /// to a few dozen per second, plus the last one) and call [applyViewState]
  /// with it on the other side.
  ValueListenable<OfficeViewState> get viewStateListenable =>
      _viewStateNotifier;

  /// What caused the latest [viewStateListenable] value.
  OfficeViewChangeSource get viewChangeSource => _viewChangeSource;

  /// Shows [state] at once: its part, zoom and position. Fit zoom levels fit
  /// this viewport; percentages are absolute, and positions are in part
  /// points, so a state taken on another screen size lands on the same
  /// place of the document. [duration] animates the move (an interval
  /// matching the update rate smooths a stream of states); zero jumps.
  ///
  /// The change reports [OfficeViewChangeSource.applied]. Before the view has
  /// laid the document out, or while it loads, the view starts at [state].
  void applyViewState(
    OfficeViewState state, {
    Duration duration = Duration.zero,
  }) {
    if (_disposed) return;
    final binding = _binding;
    if (_handle != null && binding != null && _boundZoom != null) {
      binding.applyViewState(state, duration);
      return;
    }
    if (_handle == null) {
      // Nothing open yet (or still loading): where the view starts.
      _pendingPart = state.part;
      _pendingZoom = state.zoom;
      _pendingPosition = state.position;
      return;
    }
    // Open but not laid out: the view starts here when it is.
    if (state.part >= 0 &&
        state.part < parts.length &&
        state.part != _currentPart) {
      _setCurrentPart(state.part);
    }
    _requestedLevel = state.zoom;
    _applyHeadlessLevel(state.zoom);
    _refreshZoom();
    _pendingPosition = state.position;
    _notify();
  }

  /// Where the reader is, as persistable data. Pass it back as `restore:` to
  /// [load] to resume, or to [applyViewState].
  OfficeViewState get viewState => OfficeViewState(
    part: _currentPart,
    zoom: zoom.level,
    position: _binding?.viewPosition ?? _pendingPosition,
  );

  // ===========================================================================
  // Zoom
  // ===========================================================================

  /// The current zoom: level, scale, true percentage and whether zooming
  /// further is possible. Driven by the view while one is laid out.
  ValueListenable<OfficeZoom> get zoomListenable => _zoomNotifier;

  OfficeZoom get zoom => _zoomNotifier.value;

  /// Zooms to [level]. [focalPoint] (viewport coordinates) is the point that
  /// stays put; the default is the viewport centre. Requests beyond the zoom
  /// range of [OfficeViewOptions] are clamped.
  void setZoom(ZoomLevel level, {Offset? focalPoint}) {
    _requestedLevel = level;
    final binding = _binding;
    if (binding != null && _boundZoom != null) {
      binding.setZoom(level, focalPoint: focalPoint);
      return;
    }
    _applyHeadlessLevel(level);
    _refreshZoom();
    _notify();
  }

  /// Steps up the [zoomSteps] ladder.
  void zoomIn({Offset? focalPoint}) {
    final steps = zoomSteps;
    final current = _ladderPercent;
    for (final step in steps) {
      if (step > current + 0.5) {
        setZoom(ZoomLevel.percent(step), focalPoint: focalPoint);
        return;
      }
    }
    setZoom(ZoomLevel.percent(steps.last), focalPoint: focalPoint);
  }

  /// Steps down the [zoomSteps] ladder.
  void zoomOut({Offset? focalPoint}) {
    final steps = zoomSteps;
    final current = _ladderPercent;
    for (final step in steps.reversed) {
      if (step < current - 0.5) {
        setZoom(ZoomLevel.percent(step), focalPoint: focalPoint);
        return;
      }
    }
    setZoom(ZoomLevel.percent(steps.first), focalPoint: focalPoint);
  }

  // While an animated zoom is running the requested level is the target, so
  // repeated taps keep climbing the ladder.
  double get _ladderPercent => switch (_level) {
    ZoomPercent(:final percent) => percent,
    _ => zoom.percent,
  };

  void fitWidth() => setZoom(ZoomLevel.fitWidth);
  void fitPage() => setZoom(ZoomLevel.fitPage);
  void actualSize() => setZoom(const ZoomLevel.percent(100));

  double _scaleOf(ZoomLevel level) => switch (level) {
    ZoomPercent(:final percent) => percent / 100 * pointsToLogicalPixels,
    // Without a view there is no viewport to fit: a fit reads as 100%.
    _ => pointsToLogicalPixels,
  };

  void _applyHeadlessLevel(ZoomLevel level) {
    final lo = _scaleOf(_viewOptions.minZoom);
    final hi = _scaleOf(_viewOptions.maxZoom);
    final min = lo < hi ? lo : hi;
    final max = lo < hi ? hi : lo;
    final scale = _scaleOf(level).clamp(min, max).toDouble();
    // A request clamped by the zoom range is no longer what was asked for.
    _level = switch (level) {
      ZoomPercent(:final percent)
          when (scale / pointsToLogicalPixels * 100 - percent).abs() > 0.5 =>
        ZoomLevel.percent(scale / pointsToLogicalPixels * 100),
      _ => level,
    };
    _headlessScale = scale;
  }

  double _headlessScale = defaultPointsToLogicalPixels;

  void _resetZoom() {
    _requestedLevel = null;
    _boundZoom = null;
    _boundLevel = null;
    _boundScale = null;
    _applyHeadlessLevel(ZoomLevel.fitWidth);
  }

  OfficeZoom _computeZoom() {
    final bound = _boundZoom;
    if (bound != null && _binding != null) return bound;
    final scale = _headlessScale;
    final lo = _scaleOf(_viewOptions.minZoom);
    final hi = _scaleOf(_viewOptions.maxZoom);
    final min = lo < hi ? lo : hi;
    final max = lo < hi ? hi : lo;
    return OfficeZoom(
      level: _level,
      scale: scale,
      percent: scale / pointsToLogicalPixels * 100,
      canZoomIn: scale < max - 1e-4,
      canZoomOut: scale > min + 1e-4,
    );
  }

  void _refreshZoom() => _zoomNotifier.valueOrSkip(this, _computeZoom());

  // ===========================================================================
  // Content: text, links, outline, selection
  // ===========================================================================

  /// Loads and caches the text of [part], or null when the document has no
  /// text.
  Future<PartText?> loadPartText(int part, {CancellationToken? cancel}) async {
    final h = _handle;
    if (h == null || !h.capabilities.contains(OfficeCapability.text)) {
      return null;
    }
    final cached = _textCache?.get(part);
    if (cached != null) return cached;
    final text = await h.loadText(part, cancel: cancel);
    if (text != null && identical(h, _handle)) {
      _textCache?.put(
        part,
        text,
        text.text.length * 2 + text.fragments.length * 96 + 64,
      );
    }
    return text;
  }

  /// The links of [part] (cached), empty when the document has none.
  Future<List<PartLink>> loadLinks(int part) async {
    final h = _handle;
    if (h == null || !h.capabilities.contains(OfficeCapability.links)) {
      return const [];
    }
    final cached = _linkCache[part];
    if (cached != null) return cached;
    final links = await h.loadLinks(part);
    if (identical(h, _handle)) _linkCache[part] = links;
    return links;
  }

  /// The document outline (cached), empty when the document has none.
  Future<List<OutlineNode>> loadOutline() async {
    final h = _handle;
    if (h == null || !h.capabilities.contains(OfficeCapability.outline)) {
      return const [];
    }
    final cached = _outlineCache;
    if (cached != null) return cached;
    final outline = await h.loadOutline();
    if (identical(h, _handle)) _outlineCache = outline;
    return outline;
  }

  /// The current text selection, or null.
  ValueListenable<DocumentTextSelection?> get selectionListenable => _selection;

  DocumentTextSelection? get selection => _selection.value;

  /// Sets the selection (null clears it).
  void setSelection(DocumentTextSelection? selection) =>
      _selection.valueOrSkip(this, selection);

  /// False when the open document forbids copying its text (a PDF with the
  /// no-copy permission). Selection and highlighting still work; copying
  /// does not.
  bool get canCopy => _handle?.canCopyText ?? true;

  void clearSelection() => setSelection(null);

  /// Selects the text of every part known so far. Does nothing when there is
  /// none.
  Future<void> selectAll() async {
    final h = _handle;
    if (h == null) return;
    var first = -1;
    var last = -1;
    var lastLength = 0;
    for (var i = 0; i < parts.length; i++) {
      final text = await loadPartText(i);
      if (!identical(h, _handle)) return;
      if (text == null || text.text.isEmpty) continue;
      if (first < 0) first = i;
      last = i;
      lastLength = text.text.length;
    }
    if (first < 0) return;
    setSelection(
      DocumentTextSelection(
        base: DocumentTextPosition(first, 0),
        extent: DocumentTextPosition(last, lastLength),
      ),
    );
  }

  /// Selects all of [part]'s text. Does nothing when it has none.
  Future<void> selectAllInPart(int part) async {
    final text = await loadPartText(part);
    if (text == null || text.text.isEmpty) return;
    setSelection(
      DocumentTextSelection(
        base: DocumentTextPosition(part, 0),
        extent: DocumentTextPosition(part, text.text.length),
      ),
    );
  }

  /// The selected text; parts are joined with a newline. Empty when nothing
  /// is selected, or when the document forbids copying ([canCopy]).
  Future<String> selectedText() async {
    final sel = selection;
    if (sel == null || sel.isCollapsed || !canCopy) return '';
    final buffer = StringBuffer();
    for (var part = sel.start.part; part <= sel.end.part; part++) {
      final text = (await loadPartText(part))?.text ?? '';
      final from = part == sel.start.part
          ? sel.start.offset.clamp(0, text.length)
          : 0;
      final to = part == sel.end.part
          ? sel.end.offset.clamp(0, text.length)
          : text.length;
      if (buffer.isNotEmpty) buffer.write('\n');
      if (to > from) buffer.write(text.substring(from, to));
    }
    return buffer.toString();
  }

  /// Puts the selected text on the clipboard. Returns false when nothing was
  /// copied (no selection, or the document forbids copying).
  Future<bool> copySelection() async {
    final text = await selectedText();
    if (text.isEmpty) return false;
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  }

  // ===========================================================================
  // View options
  // ===========================================================================

  /// Current interaction / layout options (scroll modes, zoom range, locks).
  OfficeViewOptions get viewOptions => _viewOptions;

  /// Replaces the view options and notifies listeners (the view re-reads
  /// them).
  void setViewOptions(OfficeViewOptions options) {
    if (options == _viewOptions) return;
    final headersChanged = options.sheetHeaders != _viewOptions.sheetHeaders;
    _viewOptions = options;
    if (headersChanged) _handle?.setSheetHeaders(options.sheetHeaders);
    _caches?.setBudget(options.effectiveTileCacheBytes);
    if (_binding == null) _applyHeadlessLevel(_level);
    _refreshZoom();
    _notify();
  }

  /// Convenience for toggling gesture locks without rebuilding the whole
  /// options object by hand.
  void setInteraction({bool? panEnabled, bool? zoomEnabled}) {
    setViewOptions(
      _viewOptions.copyWith(panEnabled: panEnabled, zoomEnabled: zoomEnabled),
    );
  }

  /// Lock (or unlock) pan/scroll gestures.
  void lockPan([bool locked = true]) => setInteraction(panEnabled: !locked);

  /// Lock (or unlock) pinch / double-tap zoom gestures.
  void lockZoom([bool locked = true]) => setInteraction(zoomEnabled: !locked);

  // ===========================================================================
  // View plumbing (@internal: used by the view)
  // ===========================================================================

  /// The tile and base-image caches. Owned here so they survive the view
  /// being remounted.
  @internal
  RenderCaches get renderCaches =>
      _caches ??= RenderCaches(tileBytes: _viewOptions.effectiveTileCacheBytes);

  /// Attaches the view. Exactly one view may be attached.
  @internal
  void attachViewport(OfficeViewportBinding binding) {
    assert(
      _binding == null || identical(_binding, binding),
      'An OfficeDocumentController can drive only one OfficeDocumentView.',
    );
    _binding = binding;
    _refreshZoom();
    final pending = _pendingReveal;
    if (pending != null) {
      _pendingReveal = null;
      binding.revealRect(pending.$1, pending.$2);
    }
  }

  @internal
  void detachViewport(OfficeViewportBinding binding) {
    if (!identical(_binding, binding)) return;
    // Remember where the reader was for the next view.
    _pendingPosition = binding.viewPosition ?? _pendingPosition;
    _binding = null;
    _boundZoom = null;
    _level = _boundLevel ?? _level;
    _headlessScale = _boundScale ?? _headlessScale;
    if (!_disposed) _refreshZoom();
  }

  ZoomLevel? _boundLevel;
  double? _boundScale;

  /// The zoom the view should start the document at, or null when none was
  /// asked for.
  @internal
  ZoomLevel? get requestedZoom => _requestedLevel;

  /// The position (part points) to restore on the first layout; consumed.
  @internal
  Offset? takePendingPosition() {
    final p = _pendingPosition;
    _pendingPosition = null;
    return p;
  }

  /// The view calls this when the part at its reading line changes. The
  /// view is already there, so it is not asked to scroll.
  @internal
  void viewportPartChanged(int index) {
    if (_disposed || index < 0 || index >= parts.length) return;
    if (index == _currentPart) return;
    _setCurrentPart(index);
    _notify();
  }

  /// The view reports where it is (every frame of a move) and why.
  @internal
  void viewportViewStateChanged(
    OfficeViewState state,
    OfficeViewChangeSource source,
  ) {
    if (_disposed || state == _viewStateNotifier.value) return;
    _viewChangeSource = source;
    _viewStateNotifier.value = state;
  }

  /// The view reports the zoom it shows (every frame of a pinch).
  @internal
  void viewportZoomChanged(OfficeZoom zoom) {
    if (_disposed) return;
    _boundZoom = zoom;
    _boundLevel = zoom.level;
    _boundScale = zoom.scale;
    _requestedLevel = zoom.level;
    _level = zoom.level;
    _headlessScale = zoom.scale;
    final before = _zoomNotifier.value;
    _refreshZoom();
    if (before != _zoomNotifier.value) _notify();
  }

  void _setCurrentPart(int index) {
    _currentPart = index;
    _currentPartNotifier.valueOrSkip(this, index);
  }

  void _setStatus(OfficeLoadStatus status) => _status.valueOrSkip(this, status);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _loadSeq++;
    _loadCancel?.cancel('disposed');
    _loadCancel = null;
    unawaited(_partsSub?.cancel());
    _partsSub = null;
    final h = _handle;
    _handle = null;
    if (h != null) _closeDetached(h);
    search.dispose();
    _caches?.dispose();
    _status.dispose();
    _parts.dispose();
    _currentPartNotifier.dispose();
    _viewStateNotifier.dispose();
    _zoomNotifier.dispose();
    _selection.dispose();
    super.dispose();
  }
}

extension _GuardedValueNotifier<T> on ValueNotifier<T> {
  /// Sets [value] unless the owning controller was disposed.
  void valueOrSkip(OfficeDocumentController owner, T next) {
    if (owner._disposed) return;
    value = next;
  }
}
