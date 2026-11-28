import 'dart:math' as math;
import 'dart:ui';

/// Hard limits for a phone-first Office *viewer* (no edit / search / print).
///
/// Keep Flutter tile memory predictable on mid-range devices.
abstract final class OfficeViewerLimits {
  /// Max tiles mounted for one part at a time (sheets use viewport cull).
  static const int maxMountedTiles = 24;

  /// Cap device-pixel canvas edge for a single paintTile call.
  static const int maxPaintPx = 1024;

  /// Sheets: never ask the engine for a canvas larger than this (per side).
  static const int maxSheetPaintPx = 768;

  /// Probe at most this many parts for size/name (huge PDFs / decks).
  static const int maxPartProbe = 48;

  /// Soft-cap reported sheet extent so tile grids stay finite.
  /// Content beyond is not scrolled/painted.
  static const double maxSheetExtentPoints = 24000;

  /// Default open size guard (~50 MB) — enough for typical office files.
  static const int defaultMaxBytes = 50 * 1024 * 1024;
}

/// Number of grid tiles needed to cover [partSize] at [tilePoints].
int tileGridCount(Size partSize, double tilePoints) {
  final cols = (partSize.width / tilePoints).ceil().clamp(1, 512);
  final rows = (partSize.height / tilePoints).ceil().clamp(1, 512);
  return cols * rows;
}

/// Compute tile rectangles to mount for [partSize].
///
/// * [cullToViewport] with a [visible] rect (sheets): only tiles overlapping
///   [visible] are returned.
/// * Not culled (pages/slides): every tile is mounted while the grid fits in
///   [maxMounted]. A bigger grid (a huge page at high zoom) is culled to
///   [visible] the same way; without a [visible] rect it falls back to a fixed
///   top-left window.
///
/// When more than [maxMounted] tiles qualify, the ones nearest the centre of
/// [visible] win (so the viewport centre is always covered), and the result
/// is returned in row-major order.
List<Rect> computeMountedTileRegions({
  required Size partSize,
  required double tilePoints,
  required bool cullToViewport,
  Rect? visible,
  int maxMounted = OfficeViewerLimits.maxMountedTiles,
}) {
  final tp = tilePoints;
  final cols = (partSize.width / tp).ceil().clamp(1, 512);
  final rows = (partSize.height / tp).ceil().clamp(1, 512);
  final overCap = cols * rows > maxMounted;

  if (visible != null && (cullToViewport || overCap)) {
    final c0 = math.min(cols - 1, math.max(0, (visible.left / tp).floor()));
    final r0 = math.min(rows - 1, math.max(0, (visible.top / tp).floor()));
    // ceil(edge/tp)-1 so we don't mount a tile that only touches the edge.
    final c1 = math.min(
      cols - 1,
      math.max(c0, (visible.right / tp).ceil() - 1),
    );
    final r1 = math.min(
      rows - 1,
      math.max(r0, (visible.bottom / tp).ceil() - 1),
    );
    final candidates = <({int r, int c, double d})>[];
    final center = visible.center;
    final halfW = math.max(1.0, visible.width / 2);
    final halfH = math.max(1.0, visible.height / 2);
    for (var r = r0; r <= r1; r++) {
      for (var c = c0; c <= c1; c++) {
        final dx = ((c + 0.5) * tp - center.dx) / halfW;
        final dy = ((r + 0.5) * tp - center.dy) / halfH;
        candidates.add((r: r, c: c, d: dx * dx + dy * dy));
      }
    }
    var picked = candidates;
    if (picked.length > maxMounted) {
      picked = [...candidates]..sort((a, b) => a.d.compareTo(b.d));
      picked = picked.sublist(0, maxMounted)
        ..sort((a, b) => a.r != b.r ? a.r.compareTo(b.r) : a.c.compareTo(b.c));
    }
    return [for (final t in picked) Rect.fromLTWH(t.c * tp, t.r * tp, tp, tp)];
  }

  // Non-culled with no viewport info: bounded top-left window when huge.
  if (overCap) {
    final showCols = math.min(cols, 8);
    final showRows = math.min(rows, math.max(1, maxMounted ~/ showCols));
    final out = <Rect>[];
    for (var r = 0; r < showRows; r++) {
      for (var c = 0; c < showCols; c++) {
        out.add(Rect.fromLTWH(c * tp, r * tp, tp, tp));
      }
    }
    return out;
  }

  final out = <Rect>[];
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      out.add(Rect.fromLTWH(c * tp, r * tp, tp, tp));
    }
  }
  return out;
}

/// Clip a full grid [region] so it does not extend past [partSize].
///
/// Tile grids emit full [tilePoints] cells; the last column/row may be shorter.
/// Engines and layout must use the clipped rect so bitmaps match the
/// [Positioned] box (avoids [BoxFit.fill] right-edge stretch on PDF).
Rect clipTileRegionToPart(Rect region, Size partSize) {
  final right = math.min(region.right, partSize.width);
  final bottom = math.min(region.bottom, partSize.height);
  if (right <= region.left || bottom <= region.top) {
    return Rect.fromLTWH(region.left, region.top, 0, 0);
  }
  return Rect.fromLTRB(region.left, region.top, right, bottom);
}

/// Layout size for a (possibly already clipped) tile [region] at [scale].
Size clampedTileLayoutSize({
  required Rect region,
  required Size partSize,
  required double tilePoints,
  required double scale,
}) {
  final clipped = clipTileRegionToPart(region, partSize);
  return Size(clipped.width * scale, clipped.height * scale);
}

Size clampSheetExtent(Size size) {
  return Size(
    math.min(size.width, OfficeViewerLimits.maxSheetExtentPoints),
    math.min(size.height, OfficeViewerLimits.maxSheetExtentPoints),
  );
}
