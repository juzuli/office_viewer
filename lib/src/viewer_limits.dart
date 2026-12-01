import 'dart:math' as math;
import 'dart:ui';

/// Limits shared by the viewer and the engines.
abstract final class OfficeViewerLimits {
  /// Probe at most this many parts for size/name (huge PDFs / decks).
  static const int maxPartProbe = 48;

  /// Soft-cap reported sheet extent so tile grids stay finite.
  /// Content beyond is not scrolled/painted.
  static const double maxSheetExtentPoints = 24000;

  /// Default open size guard (~50 MB) — enough for typical office files.
  static const int defaultMaxBytes = 50 * 1024 * 1024;
}

/// Clip a full grid [region] so it does not extend past [partSize].
///
/// Tile grids emit full cells; the last column/row may be shorter. Engines
/// and the viewer use the clipped rect so bitmaps match the rectangle they
/// are drawn into (no stretching at the right and bottom edges).
Rect clipTileRegionToPart(Rect region, Size partSize) {
  final right = math.min(region.right, partSize.width);
  final bottom = math.min(region.bottom, partSize.height);
  if (right <= region.left || bottom <= region.top) {
    return Rect.fromLTWH(region.left, region.top, 0, 0);
  }
  return Rect.fromLTRB(region.left, region.top, right, bottom);
}

/// Caps a sheet's used-area size at [OfficeViewerLimits.maxSheetExtentPoints].
Size clampSheetExtent(Size size) {
  return Size(
    math.min(size.width, OfficeViewerLimits.maxSheetExtentPoints),
    math.min(size.height, OfficeViewerLimits.maxSheetExtentPoints),
  );
}
