import 'dart:ui';

import 'zoom.dart';

/// Where the reader is in a document, as plain data you can persist
/// (`jsonEncode(controller.viewState.toJson())`) and pass back as
/// `restore:` when loading the same document again.
final class OfficeViewState {
  const OfficeViewState({
    this.part = 0,
    this.zoom = ZoomLevel.fitWidth,
    this.position,
  });

  /// The current part index.
  final int part;

  final ZoomLevel zoom;

  /// The scroll position within the part, in part points, when known.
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
  String toString() => 'OfficeViewState(part $part, $zoom)';
}
