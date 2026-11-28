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
import '../view_options.dart';
import 'load_status.dart';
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
/// [currentPartListenable], [zoomListenable], [selectionListenable], [search])
/// to rebuild only what changed.
///
/// One view may attach to a controller at a time. Navigation requested before
/// a view attaches is remembered and applied when it does.
class OfficeDocumentController extends ChangeNotifier {
  OfficeDocumentController({
    OfficeEngineRegistry? registry,
    OfficeViewOptions viewOptions = const OfficeViewOptions(),
    List<double> zoomSteps = defaultZoomSteps,
    this.pointsToLogicalPixels = defaultPointsToLogicalPixels,
  }) : assert(zoomSteps.length > 1),
       assert(pointsToLogicalPixels > 0),
       _registry = registry ?? OfficeEngineRegistry.instance,
       _zoomSteps = List.unmodifiable(List<double>.of(zoomSteps)..sort()),
       // ignore: prefer_initializing_formals
       _viewOptions = viewOptions {
    search = OfficeSearchController.internal(this);
    _zoomNotifier = ValueNotifier(_computeZoom());
  }

  /// Defaults used when [OfficeViewOptions] is not customized.
  static const double defaultMinZoom = 1.0;
  static const double defaultMaxZoom = 5.0;

  final OfficeEngineRegistry _registry;
  final List<double> _zoomSteps;

  /// Logical pixels per point at 100% zoom (96/72 by default).
  final double pointsToLogicalPixels;

  /// The zoom percentages [zoomIn] and [zoomOut] step through.
  List<double> get zoomSteps => _zoomSteps;

  /// Search over the open document.
  late final OfficeSearchController search;

  // --- status ---------------------------------------------------------------
  final ValueNotifier<OfficeLoadStatus> _status = ValueNotifier(
    const LoadIdle(),
  );
  OfficeDocumentHandle? _handle;
  final ValueNotifier<List<PartInfo>> _parts = ValueNotifier(const []);
  final ValueNotifier<int> _currentPartNotifier = ValueNotifier(0);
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
  bool _partSyncFromScroll = false;
  OfficeViewOptions _viewOptions;

  // --- zoom -----------------------------------------------------------------------
  ZoomLevel _level = ZoomLevel.fitWidth;
  double _tileZoom = 1.0;
  double? _tileZoomPreview;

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
    _setCurrentPart(index, fromScroll: false);
    _tileZoomPreview = null;
    _refreshZoom();
    _notify();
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
    _currentPart = 0;
    _currentPartNotifier.valueOrSkip(this, 0);
    _applyZoomLevel(ZoomLevel.fitWidth);
    _setStatus(const LoadIdle());
    _notify();
  }

  Future<void> _run(
    DocumentSource source,
    OpenOptions options, {
    required int attempts,
    int? initialPart,
    ZoomLevel? initialZoom,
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
    _queuedPart = null;
    _currentPart = 0;
    _currentPartNotifier.valueOrSkip(this, 0);
    _applyZoomLevel(ZoomLevel.fitWidth);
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

    final zoom = _pendingZoom;
    _pendingZoom = null;
    if (zoom != null && zoom != ZoomLevel.fitWidth) {
      setZoom(zoom);
    } else {
      _refreshZoom();
    }
  }

  void _onPartsUpdate(PartsUpdate update) {
    if (_disposed) return;
    _parts.valueOrSkip(this, update.parts);
    final queued = _queuedPart;
    if (queued != null) {
      if (queued < update.parts.length) {
        _queuedPart = null;
        _setCurrentPart(queued, fromScroll: false);
      } else if (update.isFinal) {
        _queuedPart = null;
        if (update.parts.isNotEmpty) {
          _setCurrentPart(update.parts.length - 1, fromScroll: false);
        }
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

  /// Where the reader is, as persistable data. Pass it back as `restore:` to
  /// [load] to resume.
  OfficeViewState get viewState =>
      OfficeViewState(part: _currentPart, zoom: _levelForState);

  ZoomLevel get _levelForState => _tileZoomPreview != null
      ? ZoomLevel.percent(_computeZoom().percent)
      : _level;

  // ===========================================================================
  // Zoom
  // ===========================================================================

  /// The current zoom: level, scale, true percentage and whether zooming
  /// further is possible.
  ValueListenable<OfficeZoom> get zoomListenable => _zoomNotifier;

  OfficeZoom get zoom => _zoomNotifier.value;

  /// Zooms to [level]. [focalPoint] (viewport coordinates) is the point that
  /// should stay put; it is honoured by the viewport introduced in P2b.
  void setZoom(ZoomLevel level, {Offset? focalPoint}) {
    _tileZoomPreview = null;
    _applyZoomLevel(level);
    _refreshZoom();
    _notify();
  }

  /// Steps up the [zoomSteps] ladder.
  void zoomIn({Offset? focalPoint}) {
    final current = zoom.percent;
    for (final step in _zoomSteps) {
      if (step > current + 0.5) {
        setZoom(ZoomLevel.percent(step), focalPoint: focalPoint);
        return;
      }
    }
    setZoom(ZoomLevel.percent(_zoomSteps.last), focalPoint: focalPoint);
  }

  /// Steps down the [zoomSteps] ladder.
  void zoomOut({Offset? focalPoint}) {
    final current = zoom.percent;
    for (final step in _zoomSteps.reversed) {
      if (step < current - 0.5) {
        setZoom(ZoomLevel.percent(step), focalPoint: focalPoint);
        return;
      }
    }
    setZoom(ZoomLevel.percent(_zoomSteps.first), focalPoint: focalPoint);
  }

  void fitWidth() => setZoom(ZoomLevel.fitWidth);
  void fitPage() => setZoom(ZoomLevel.fitPage);
  void actualSize() => setZoom(const ZoomLevel.percent(100));

  double get _fitWidthScale =>
      _binding?.fitWidthScale(_currentPart) ?? pointsToLogicalPixels;

  double _tileZoomFor(ZoomLevel level) {
    final fitScale = _fitWidthScale;
    final raw = switch (level) {
      ZoomFitWidth() => 1.0,
      ZoomFitPage() =>
        (_binding?.fitPageScale(_currentPart) ?? fitScale) / fitScale,
      ZoomPercent(:final percent) =>
        percent / 100 * pointsToLogicalPixels / fitScale,
    };
    return raw.clamp(_viewOptions.minZoom, _viewOptions.maxZoom).toDouble();
  }

  void _applyZoomLevel(ZoomLevel level) {
    final tileZoom = _tileZoomFor(level);
    _tileZoom = tileZoom;
    // A request clamped by the zoom range is no longer what was asked for.
    _level = switch (level) {
      ZoomPercent(:final percent)
          when (tileZoom * _fitWidthScale / pointsToLogicalPixels * 100 -
                      percent)
                  .abs() >
              0.5 =>
        ZoomLevel.percent(
          tileZoom * _fitWidthScale / pointsToLogicalPixels * 100,
        ),
      _ => level,
    };
  }

  OfficeZoom _computeZoom() {
    final tileZoom = _tileZoomPreview ?? _tileZoom;
    final scale = tileZoom * _fitWidthScale;
    final percent = scale / pointsToLogicalPixels * 100;
    return OfficeZoom(
      level: _tileZoomPreview != null ? ZoomLevel.percent(percent) : _level,
      scale: scale,
      percent: percent,
      canZoomIn: tileZoom < _viewOptions.maxZoom - 1e-4,
      canZoomOut: tileZoom > _viewOptions.minZoom + 1e-4,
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

  void clearSelection() => setSelection(null);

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
  /// is selected.
  Future<String> selectedText() async {
    final sel = selection;
    if (sel == null || sel.isCollapsed) return '';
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
  /// copied.
  Future<bool> copySelection() async {
    final text = await selectedText();
    if (text.isEmpty) return false;
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  }

  // ===========================================================================
  // View options (old view; moves to the view in P2b)
  // ===========================================================================

  /// Current interaction / layout options (pan/zoom locks, zoom range, ...).
  OfficeViewOptions get viewOptions => _viewOptions;

  /// Minimum / maximum zoom as multiples of the fit-width scale.
  double get minZoom => _viewOptions.minZoom;
  double get maxZoom => _viewOptions.maxZoom;

  /// Replace view options and notify listeners (the view rebuilds).
  void setViewOptions(OfficeViewOptions options) {
    if (options == _viewOptions) return;
    _viewOptions = options;
    // Keep zoom inside the new range.
    final clamped = _tileZoom
        .clamp(options.minZoom, options.maxZoom)
        .toDouble();
    if (clamped != _tileZoom) {
      _tileZoom = clamped;
      _tileZoomPreview = null;
    }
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
  // View plumbing (@internal: used by the old view, replaced in P2b)
  // ===========================================================================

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
    if (identical(_binding, binding)) _binding = null;
  }

  /// The view calls this after layout changes that move the fit scales.
  @internal
  void invalidateZoomMetrics() => _refreshZoom();

  /// True once after a scroll-driven part sync; clears when read.
  @internal
  bool takePartSyncFromScroll() {
    if (!_partSyncFromScroll) return false;
    _partSyncFromScroll = false;
    return true;
  }

  /// Zoom used to size and paint tiles, as a multiple of the fit-width scale.
  /// Stable until a gesture commits.
  @internal
  double get tileZoom => _tileZoom;

  /// [tileZoom] including an in-progress pinch.
  @internal
  double get displayTileZoom => _tileZoomPreview ?? _tileZoom;

  @internal
  bool get isZoomGestureActive => _tileZoomPreview != null;

  /// Commits a tile zoom (a multiple of fit width), e.g. at pinch end.
  @internal
  void setTileZoom(double value) {
    final next = value.clamp(minZoom, maxZoom).toDouble();
    if (_tileZoomPreview == null && (next - _tileZoom).abs() < 0.0001) return;
    _tileZoom = next;
    _tileZoomPreview = null;
    _level = (next - 1.0).abs() < 1e-4
        ? ZoomLevel.fitWidth
        : ZoomLevel.percent(
            next * _fitWidthScale / pointsToLogicalPixels * 100,
          );
    _refreshZoom();
    _notify();
  }

  /// Live chrome update during pinch; does not rebuild tiles.
  @internal
  void previewTileZoom(double value) {
    final next = value.clamp(minZoom, maxZoom).toDouble();
    if (_tileZoomPreview != null && (next - _tileZoomPreview!).abs() < 0.0001) {
      return;
    }
    _tileZoomPreview = next;
    _refreshZoom();
    _notify();
  }

  /// Apply [previewTileZoom] as the committed tile zoom, or discard if none.
  @internal
  void commitZoomPreview() {
    final preview = _tileZoomPreview;
    if (preview == null) return;
    setTileZoom(preview);
  }

  @internal
  void cancelZoomPreview() {
    if (_tileZoomPreview == null) return;
    _tileZoomPreview = null;
    _refreshZoom();
    _notify();
  }

  /// Update current part while the user scrolls the stack. The chrome
  /// follows; the view does not re-scroll.
  @internal
  void syncPartFromScroll(int index) {
    if (index < 0 || index >= parts.length || index == _currentPart) return;
    _setCurrentPart(index, fromScroll: true);
    _notify();
  }

  void _setCurrentPart(int index, {required bool fromScroll}) {
    _currentPart = index;
    _partSyncFromScroll = fromScroll;
    _currentPartNotifier.valueOrSkip(this, index);
    _refreshZoom();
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
    _status.dispose();
    _parts.dispose();
    _currentPartNotifier.dispose();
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
