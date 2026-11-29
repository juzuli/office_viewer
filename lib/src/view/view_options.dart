import 'package:flutter/foundation.dart';

import '../controller/zoom.dart';

/// How the parts of a document are laid out and scrolled.
enum OfficeScrollMode {
  /// Parts in a vertical strip scrolled freely (the default for pages).
  continuousVertical,

  /// A vertical strip that settles on one part at a time (the default for
  /// slides), with the part at the top of the viewport. A part larger than
  /// the viewport scrolls freely inside itself and a fling past its edge
  /// pages on.
  pagedVertical,

  /// Like [pagedVertical] with a horizontal strip; a part that fits the
  /// viewport settles centred.
  pagedHorizontal,

  /// One part at a time, no strip (the default for sheets). Each part keeps
  /// its own zoom and scroll position.
  singlePart,
}

/// Interaction and layout options of `OfficeDocumentView`.
///
/// Held by `OfficeDocumentController.viewOptions`, so the host can change
/// them from outside the widget tree:
///
/// ```dart
/// controller.setViewOptions(
///   controller.viewOptions.copyWith(panEnabled: false),
/// );
/// ```
@immutable
class OfficeViewOptions {
  const OfficeViewOptions({
    this.pagesScrollMode = OfficeScrollMode.continuousVertical,
    this.slidesScrollMode = OfficeScrollMode.pagedVertical,
    this.sheetsScrollMode = OfficeScrollMode.singlePart,
    this.minZoom = ZoomLevel.fitPage,
    this.maxZoom = const ZoomLevel.percent(500),
    this.initialZoom,
    this.zoomSteps,
    this.pointsToLogicalPixels,
    this.panEnabled = true,
    this.directionalPanLock = true,
    this.zoomEnabled = true,
    this.doubleTapZoomEnabled = true,
    this.selectionEnabled = true,
    this.linksEnabled = true,
    this.keyboardEnabled = true,
    this.wheelEnabled = true,
    this.scrollbarsEnabled = true,
    this.tileCacheBytes,
    this.maxPageDevicePxPerPoint = 8,
    this.maxSheetDevicePxPerPoint = 4,
    this.announcePartChanges = true,
    this.sheetHeaders = false,
  }) : assert(maxPageDevicePxPerPoint >= 1),
       assert(maxSheetDevicePxPerPoint >= 1);

  /// Scroll mode of documents whose parts are pages (Word, PDF).
  final OfficeScrollMode pagesScrollMode;

  /// Scroll mode of documents whose parts are slides.
  final OfficeScrollMode slidesScrollMode;

  /// Scroll mode of documents whose parts are sheets.
  final OfficeScrollMode sheetsScrollMode;

  /// The smallest zoom. Default: the whole part fits.
  final ZoomLevel minZoom;

  /// The largest zoom. Default: 500%.
  final ZoomLevel maxZoom;

  /// The zoom a document opens at. Null picks a default per part kind: pages
  /// and slides fit the width (at most 150%), sheets open at 100%.
  final ZoomLevel? initialZoom;

  /// The percentages `zoomIn`/`zoomOut` step through. Null: the controller's.
  final List<double>? zoomSteps;

  /// Logical pixels per point at 100% (96/72 = browsers and word processors).
  /// Null: the controller's.
  final double? pointsToLogicalPixels;

  /// When false, dragging does not move the document. Programmatic
  /// navigation still works.
  final bool panEnabled;

  /// Keeps a drag on the axis it starts along, so a vertical scroll by thumb
  /// (rarely a straight line) does not drift sideways. A drag that starts
  /// within about 35 degrees of the scrolling axis, or 30 degrees of the
  /// other one, moves along that axis only until the finger lifts, and so
  /// does its fling; a clearly diagonal drag pans freely. Pinch zoom is never
  /// locked.
  ///
  /// Independently of this, a drag never moves the document sideways when it
  /// does not overflow sideways (fit width), and likewise vertically.
  final bool directionalPanLock;

  /// When false, pinch and Ctrl+wheel do not zoom. `setZoom` still works.
  final bool zoomEnabled;

  /// When false, double-tap does not toggle zoom.
  final bool doubleTapZoomEnabled;

  /// Text selection by gesture (completed by a later release).
  final bool selectionEnabled;

  /// Tapping links.
  final bool linksEnabled;

  /// Keyboard shortcuts.
  final bool keyboardEnabled;

  /// Mouse wheel and trackpad scrolling.
  final bool wheelEnabled;

  /// The scrollbars.
  final bool scrollbarsEnabled;

  /// Budget of the rendered-tile cache in bytes. Null: 64 MB on phones and
  /// tablets, 192 MB on desktop and web.
  final int? tileCacheBytes;

  /// Highest device pixels per point rendered for pages and slides.
  final double maxPageDevicePxPerPoint;

  /// Highest device pixels per point rendered for sheets.
  final double maxSheetDevicePxPerPoint;

  /// Announce the part number to screen readers when it changes.
  final bool announcePartChanges;

  /// Show the column letters (A, B, ...) and row numbers (1, 2, ...) of
  /// sheets, as bands that stay pinned while the sheet scrolls. Off by
  /// default. Documents without sheets ignore it.
  final bool sheetHeaders;

  /// [tileCacheBytes] or the platform default.
  int get effectiveTileCacheBytes =>
      tileCacheBytes ??
      switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.fuchsia => 64 * 1024 * 1024,
        _ => 192 * 1024 * 1024,
      };

  OfficeViewOptions copyWith({
    OfficeScrollMode? pagesScrollMode,
    OfficeScrollMode? slidesScrollMode,
    OfficeScrollMode? sheetsScrollMode,
    ZoomLevel? minZoom,
    ZoomLevel? maxZoom,
    ZoomLevel? initialZoom,
    List<double>? zoomSteps,
    double? pointsToLogicalPixels,
    bool? panEnabled,
    bool? directionalPanLock,
    bool? zoomEnabled,
    bool? doubleTapZoomEnabled,
    bool? selectionEnabled,
    bool? linksEnabled,
    bool? keyboardEnabled,
    bool? wheelEnabled,
    bool? scrollbarsEnabled,
    int? tileCacheBytes,
    double? maxPageDevicePxPerPoint,
    double? maxSheetDevicePxPerPoint,
    bool? announcePartChanges,
    bool? sheetHeaders,
  }) {
    return OfficeViewOptions(
      pagesScrollMode: pagesScrollMode ?? this.pagesScrollMode,
      slidesScrollMode: slidesScrollMode ?? this.slidesScrollMode,
      sheetsScrollMode: sheetsScrollMode ?? this.sheetsScrollMode,
      minZoom: minZoom ?? this.minZoom,
      maxZoom: maxZoom ?? this.maxZoom,
      initialZoom: initialZoom ?? this.initialZoom,
      zoomSteps: zoomSteps ?? this.zoomSteps,
      pointsToLogicalPixels:
          pointsToLogicalPixels ?? this.pointsToLogicalPixels,
      panEnabled: panEnabled ?? this.panEnabled,
      directionalPanLock: directionalPanLock ?? this.directionalPanLock,
      zoomEnabled: zoomEnabled ?? this.zoomEnabled,
      doubleTapZoomEnabled: doubleTapZoomEnabled ?? this.doubleTapZoomEnabled,
      selectionEnabled: selectionEnabled ?? this.selectionEnabled,
      linksEnabled: linksEnabled ?? this.linksEnabled,
      keyboardEnabled: keyboardEnabled ?? this.keyboardEnabled,
      wheelEnabled: wheelEnabled ?? this.wheelEnabled,
      scrollbarsEnabled: scrollbarsEnabled ?? this.scrollbarsEnabled,
      tileCacheBytes: tileCacheBytes ?? this.tileCacheBytes,
      maxPageDevicePxPerPoint:
          maxPageDevicePxPerPoint ?? this.maxPageDevicePxPerPoint,
      maxSheetDevicePxPerPoint:
          maxSheetDevicePxPerPoint ?? this.maxSheetDevicePxPerPoint,
      announcePartChanges: announcePartChanges ?? this.announcePartChanges,
      sheetHeaders: sheetHeaders ?? this.sheetHeaders,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OfficeViewOptions &&
      other.pagesScrollMode == pagesScrollMode &&
      other.slidesScrollMode == slidesScrollMode &&
      other.sheetsScrollMode == sheetsScrollMode &&
      other.minZoom == minZoom &&
      other.maxZoom == maxZoom &&
      other.initialZoom == initialZoom &&
      listEquals(other.zoomSteps, zoomSteps) &&
      other.pointsToLogicalPixels == pointsToLogicalPixels &&
      other.panEnabled == panEnabled &&
      other.directionalPanLock == directionalPanLock &&
      other.zoomEnabled == zoomEnabled &&
      other.doubleTapZoomEnabled == doubleTapZoomEnabled &&
      other.selectionEnabled == selectionEnabled &&
      other.linksEnabled == linksEnabled &&
      other.keyboardEnabled == keyboardEnabled &&
      other.wheelEnabled == wheelEnabled &&
      other.scrollbarsEnabled == scrollbarsEnabled &&
      other.tileCacheBytes == tileCacheBytes &&
      other.maxPageDevicePxPerPoint == maxPageDevicePxPerPoint &&
      other.maxSheetDevicePxPerPoint == maxSheetDevicePxPerPoint &&
      other.announcePartChanges == announcePartChanges &&
      other.sheetHeaders == sheetHeaders;

  @override
  int get hashCode => Object.hashAll([
    pagesScrollMode,
    slidesScrollMode,
    sheetsScrollMode,
    minZoom,
    maxZoom,
    initialZoom,
    zoomSteps == null ? null : Object.hashAll(zoomSteps!),
    pointsToLogicalPixels,
    panEnabled,
    directionalPanLock,
    zoomEnabled,
    doubleTapZoomEnabled,
    selectionEnabled,
    linksEnabled,
    keyboardEnabled,
    wheelEnabled,
    scrollbarsEnabled,
    tileCacheBytes,
    maxPageDevicePxPerPoint,
    maxSheetDevicePxPerPoint,
    announcePartChanges,
    sheetHeaders,
  ]);
}
