import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/viewer_limits.dart';

void main() {
  p1Tests();
  test('sheet cull mounts only overlapping tiles', () {
    final regions = computeMountedTileRegions(
      partSize: const Size(10000, 20000),
      tilePoints: 256,
      cullToViewport: true,
      visible: const Rect.fromLTWH(0, 0, 800, 600),
      maxMounted: 24,
    );
    expect(regions, isNotEmpty);
    expect(regions.length, lessThanOrEqualTo(24));
    expect(
      regions.every((r) => r.overlaps(const Rect.fromLTWH(0, 0, 800, 600))),
      isTrue,
    );
  });

  test('huge non-culled part mounts a bounded window', () {
    final regions = computeMountedTileRegions(
      partSize: const Size(8000, 8000),
      tilePoints: 256,
      cullToViewport: false,
      maxMounted: 24,
    );
    expect(regions.length, lessThanOrEqualTo(24));
  });

  test('clampSheetExtent caps runaway used-area', () {
    final s = clampSheetExtent(const Size(1e6, 1e6));
    expect(s.width, OfficeViewerLimits.maxSheetExtentPoints);
    expect(s.height, OfficeViewerLimits.maxSheetExtentPoints);
  });

  test('clipTileRegionToPart shrinks last-column / last-row cells', () {
    // Letter page 612×792 with 256pt tiles → last column is 100pt wide.
    final lastCol = clipTileRegionToPart(
      const Rect.fromLTWH(512, 0, 256, 256),
      const Size(612, 792),
    );
    expect(lastCol, const Rect.fromLTWH(512, 0, 100, 256));

    final lastRow = clipTileRegionToPart(
      const Rect.fromLTWH(0, 768, 256, 256),
      const Size(612, 792),
    );
    expect(lastRow, const Rect.fromLTWH(0, 768, 256, 24));

    final full = clipTileRegionToPart(
      const Rect.fromLTWH(0, 0, 256, 256),
      const Size(612, 792),
    );
    expect(full, const Rect.fromLTWH(0, 0, 256, 256));
  });

  test('clampedTileLayoutSize scales clipped content', () {
    final layout = clampedTileLayoutSize(
      region: const Rect.fromLTWH(512, 0, 256, 256),
      partSize: const Size(612, 792),
      tilePoints: 256,
      scale: 2,
    );
    expect(layout, const Size(200, 512));
  });
}

// P1 regression tests: tile selection under the mounted-tile cap.
void p1Tests() {
  group('P1 tile selection', () {
    Rect tileAt(Offset p) => Rect.fromLTWH(
      (p.dx / 256).floor() * 256.0,
      (p.dy / 256).floor() * 256.0,
      256,
      256,
    );

    test(
      'culled sheet over the cap keeps tiles nearest the viewport centre',
      () {
        // 7 x 6 = 42 overlapping tiles, cap 24. Row-major would drop every row
        // below the fourth, including the centre.
        const visible = Rect.fromLTWH(1000, 1000, 1792, 1536);
        final regions = computeMountedTileRegions(
          partSize: const Size(24000, 24000),
          tilePoints: 256,
          cullToViewport: true,
          visible: visible,
          maxMounted: 24,
        );
        expect(regions.length, 24);
        expect(regions, contains(tileAt(visible.center)));
        // The farthest corner is the first to go.
        expect(
          regions,
          isNot(contains(tileAt(visible.bottomRight - const Offset(1, 1)))),
        );
        expect(regions, isNot(contains(tileAt(visible.topLeft))));
      },
    );

    test('wide sheet at fit-width still covers the viewport rows', () {
      // 12 columns x 2 rows visible: row-major cap 24 happens to fit, but a
      // 3-row strip does not. The middle row must survive.
      const visible = Rect.fromLTWH(0, 0, 3072, 768);
      final regions = computeMountedTileRegions(
        partSize: const Size(24000, 24000),
        tilePoints: 256,
        cullToViewport: true,
        visible: visible,
        maxMounted: 24,
      );
      expect(regions.length, 24);
      final rows = regions.map((r) => r.top).toSet();
      expect(rows, containsAll([0.0, 256.0, 512.0]));
    });

    test('non-culled huge part with a visible rect mounts tiles around it', () {
      const visible = Rect.fromLTWH(2000, 3000, 600, 500);
      final regions = computeMountedTileRegions(
        partSize: const Size(2384, 3370),
        tilePoints: 256,
        cullToViewport: false,
        visible: visible,
        maxMounted: 24,
      );
      expect(regions.length, lessThanOrEqualTo(24));
      expect(regions, contains(tileAt(visible.center)));
      // Bottom-right tile of the part is reachable.
      expect(regions, contains(const Rect.fromLTWH(2304, 3328, 256, 256)));
    });

    test('non-culled part under the cap mounts everything', () {
      final regions = computeMountedTileRegions(
        partSize: const Size(612, 792),
        tilePoints: 256,
        cullToViewport: false,
        visible: const Rect.fromLTWH(0, 0, 100, 100),
        maxMounted: 24,
      );
      expect(regions.length, 12);
    });
  });
}
