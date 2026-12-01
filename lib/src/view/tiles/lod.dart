import 'dart:math' as math;
import 'dart:ui';

import '../../viewer_limits.dart' show clipTileRegionToPart;

/// Levels of detail. Level `k` renders at `2^(k/2)` device pixels per point,
/// so each step is a factor of about 1.41 and a tile is always 512 device
/// pixels square.
abstract final class Lod {
  /// Device pixels per tile edge.
  static const int tilePx = 512;

  /// The coarsest level (about 0.016 px/pt).
  static const int minLevel = -12;

  /// Longest part side that gets a whole-part base image; longer parts rely
  /// on coarser cached tiles instead.
  static const double maxBaseSide = 4096;

  /// Longest side of a base image, in device pixels.
  static const double baseImagePx = 384;

  static double scaleOf(int level) => math.pow(2, level / 2).toDouble();

  /// The highest level allowed under a cap of [maxScale] device px per point.
  static int maxLevelFor(double maxScale) =>
      (2 * math.log(maxScale) / math.ln2 + 1e-6).floor();

  /// The first level that is at least as sharp as [devicePxPerPoint] needs,
  /// capped by [maxScale].
  static int levelFor(double devicePxPerPoint, {double maxScale = 8}) {
    final needed = math.max(devicePxPerPoint, 1e-6);
    final k = (2 * math.log(needed) / math.ln2 - 1e-6).ceil();
    return k.clamp(minLevel, maxLevelFor(maxScale));
  }

  /// Tile edge in part points at [level].
  static double tilePoints(int level) => tilePx / scaleOf(level);

  /// Render scale (device px per point) of the base image of a part of
  /// [size], or null when the part is too large for one.
  static double? baseScaleFor(Size size) {
    final side = math.max(size.width, size.height);
    if (side > maxBaseSide) return null;
    return math.min(1.0, baseImagePx / side);
  }
}

/// The tile grid of one part at one level.
final class TileGrid {
  TileGrid(this.partSize, this.level)
    : tilePoints = Lod.tilePoints(level),
      cols = math.max(
        1,
        (partSize.width / Lod.tilePoints(level) - 1e-9).ceil(),
      ),
      rows = math.max(
        1,
        (partSize.height / Lod.tilePoints(level) - 1e-9).ceil(),
      );

  final Size partSize;
  final int level;
  final double tilePoints;
  final int cols;
  final int rows;

  double get scale => Lod.scaleOf(level);

  /// The region of tile ([col], [row]) in part points, clipped to the part.
  Rect tileRect(int col, int row) => clipTileRegionToPart(
    Rect.fromLTWH(col * tilePoints, row * tilePoints, tilePoints, tilePoints),
    partSize,
  );

  /// Inclusive tile ranges `(col0, col1, row0, row1)` covering [region]
  /// (part points), or null when it misses the part.
  (int, int, int, int)? range(Rect region) {
    final r = region.intersect(Offset.zero & partSize);
    if (r.width < 0 || r.height < 0) return null;
    final c0 = (r.left / tilePoints).floor().clamp(0, cols - 1);
    final r0 = (r.top / tilePoints).floor().clamp(0, rows - 1);
    final c1 = ((r.right / tilePoints - 1e-9).ceil() - 1).clamp(c0, cols - 1);
    final r1 = ((r.bottom / tilePoints - 1e-9).ceil() - 1).clamp(r0, rows - 1);
    return (c0, c1, r0, r1);
  }
}
