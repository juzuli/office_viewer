import 'dart:ui';

import 'zoom.dart';

/// What moved the view, for `OfficeDocumentController.viewChangeSource`.
///
/// A host that mirrors one device's view on another broadcasts [user] and
/// [api] changes and ignores [applied] ones (they are the mirror itself), so
/// an applied state is never echoed back.
enum OfficeViewChangeSource {
  /// A gesture (drag, fling, pinch, double tap), the mouse wheel, the
  /// keyboard, a scrollbar or a selection drag that scrolls.
  user,

  /// A controller call other than `applyViewState`: `goToPart`, `setZoom`,
  /// `goToTarget`, `reveal`, search stepping, and the ready-made outline,
  /// thumbnail and search widgets, which call those.
  api,

  /// `OfficeDocumentController.applyViewState`.
  applied,

  /// The view itself: the first layout, a resize or rotation that re-fits,
  /// parts arriving or changing size.
  layout,
}

/// Where the reader is in a document, as plain data you can persist
/// (`jsonEncode(controller.viewState.toJson())`), pass back as `restore:`
/// when loading the same document again, or apply to an open document with
/// `OfficeDocumentController.applyViewState` (for example to show another
/// device's view: part points and zoom levels do not depend on the screen).
final class OfficeViewState {
  const OfficeViewState({
    this.part = 0,
    this.zoom = ZoomLevel.fitWidth,
    this.position,
  });

  /// The current part index.
  final int part;

  final ZoomLevel zoom;

  /// The document point at the viewport's top-left corner, in points
  /// relative to the top-left of [part] (negative when the part is narrower
  /// than the viewport and centred), when known.
  final Offset? position;

  Map<String, Object?> toJson() => {
    'part': part,
    'zoom': zoom.toJson(),
    if (position != null) 'x': position!.dx,
    if (position != null) 'y': position!.dy,
  };

  /// Reads the output of [toJson]; tolerant of missing or malformed fields.
  factory OfficeViewState.fromJson(Map<String, Object?> json) {
    final part = json['part'];
    final x = json['x'];
    final y = json['y'];
    return OfficeViewState(
      part: part is int && part >= 0 ? part : 0,
      zoom: ZoomLevel.fromJson(json['zoom']) ?? ZoomLevel.fitWidth,
      position: x is num && y is num
          ? Offset(x.toDouble(), y.toDouble())
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OfficeViewState &&
      other.part == part &&
      other.zoom == zoom &&
      other.position == position;
  @override
  int get hashCode => Object.hash(part, zoom, position);
  @override
  String toString() => 'OfficeViewState(part $part, $zoom, $position)';
}
