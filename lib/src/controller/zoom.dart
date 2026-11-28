/// How a document is zoomed: fit the width, fit the whole part, or an exact
/// percentage.
///
/// "100%" is **actual size**: one point (1/72 in) is 96/72 logical pixels,
/// the way word processors and browsers define it (configurable through
/// `OfficeDocumentController.pointsToLogicalPixels`).
sealed class ZoomLevel {
  const ZoomLevel();

  /// Scale so the part is as wide as the viewport.
  static const ZoomLevel fitWidth = ZoomFitWidth._();

  /// Scale so the whole part is visible.
  static const ZoomLevel fitPage = ZoomFitPage._();

  /// An exact zoom, 100 being actual size.
  const factory ZoomLevel.percent(double percent) = ZoomPercent;

  /// A JSON-compatible form, for `OfficeViewState`.
  Map<String, Object?> toJson();

  /// The inverse of [toJson]; null for unrecognised input.
  static ZoomLevel? fromJson(Object? json) {
    if (json is! Map) return null;
    return switch (json['type']) {
      'fitWidth' => fitWidth,
      'fitPage' => fitPage,
      'percent' when json['value'] is num => ZoomPercent(
        (json['value'] as num).toDouble(),
      ),
      _ => null,
    };
  }
}

/// See [ZoomLevel.fitWidth].
final class ZoomFitWidth extends ZoomLevel {
  const ZoomFitWidth._();
  @override
  Map<String, Object?> toJson() => const {'type': 'fitWidth'};
  @override
  String toString() => 'ZoomLevel.fitWidth';
}

/// See [ZoomLevel.fitPage].
final class ZoomFitPage extends ZoomLevel {
  const ZoomFitPage._();
  @override
  Map<String, Object?> toJson() => const {'type': 'fitPage'};
  @override
  String toString() => 'ZoomLevel.fitPage';
}

/// See [ZoomLevel.percent].
final class ZoomPercent extends ZoomLevel {
  const ZoomPercent(this.percent);
  final double percent;

  @override
  Map<String, Object?> toJson() => {'type': 'percent', 'value': percent};

  @override
  bool operator ==(Object other) =>
      other is ZoomPercent && other.percent == percent;
  @override
  int get hashCode => percent.hashCode;
  @override
  String toString() => 'ZoomLevel.percent($percent)';
}

/// Which fit mode a zoom is in, if any.
enum ZoomFit { width, page }

/// The current zoom, as published by `OfficeDocumentController.zoomListenable`.
final class OfficeZoom {
  const OfficeZoom({
    required this.level,
    required this.scale,
    required this.percent,
    required this.canZoomIn,
    required this.canZoomOut,
  });

  /// What was asked for. During a pinch this is a [ZoomPercent].
  final ZoomLevel level;

  /// Logical pixels per point.
  final double scale;

  /// The true zoom percentage (100 = actual size), also while fitting.
  final double percent;

  final bool canZoomIn;
  final bool canZoomOut;

  /// The active fit mode, or null for an exact zoom.
  ZoomFit? get fit => switch (level) {
    ZoomFitWidth() => ZoomFit.width,
    ZoomFitPage() => ZoomFit.page,
    ZoomPercent() => null,
  };

  @override
  bool operator ==(Object other) =>
      other is OfficeZoom &&
      other.level == level &&
      other.scale == scale &&
      other.percent == percent &&
      other.canZoomIn == canZoomIn &&
      other.canZoomOut == canZoomOut;

  @override
  int get hashCode => Object.hash(level, scale, percent, canZoomIn, canZoomOut);

  @override
  String toString() => 'OfficeZoom(${percent.toStringAsFixed(0)}%, $level)';
}

/// The default ladder for `zoomIn`/`zoomOut`, in percent.
const List<double> defaultZoomSteps = [
  25,
  50,
  75,
  100,
  125,
  150,
  200,
  300,
  400,
  500,
];

/// Logical pixels per point at 100% (96 dpi over 72 points per inch).
const double defaultPointsToLogicalPixels = 96 / 72;
