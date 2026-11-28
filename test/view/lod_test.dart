import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/view/tiles/lod.dart';
import 'package:office_viewer/src/view/tiles/tile_key.dart';

void main() {
  group('level of detail', () {
    test('levels are 2^(k/2) device px per point', () {
      expect(Lod.scaleOf(0), 1);
      expect(Lod.scaleOf(2), closeTo(2, 1e-12));
      expect(Lod.scaleOf(1), closeTo(math.sqrt2, 1e-12));
      expect(Lod.scaleOf(-2), closeTo(0.5, 1e-12));
      expect(Lod.scaleOf(6), closeTo(8, 1e-12));
    });

    test('the chosen level is the first at least as sharp as needed', () {
      expect(Lod.levelFor(1.0), 0);
      expect(Lod.levelFor(1.01), 1);
      expect(Lod.levelFor(1.4), 1);
      expect(Lod.levelFor(1.5), 2);
      expect(Lod.levelFor(2.0), 2);
      expect(Lod.levelFor(3.0), 4);
      expect(Lod.levelFor(0.7), -1);
      for (var px = 0.05; px < 8; px *= 1.07) {
        final l = Lod.levelFor(px);
        expect(Lod.scaleOf(l), greaterThanOrEqualTo(px - 1e-9));
        // Never more than one step (x1.41) sharper than needed.
        expect(Lod.scaleOf(l - 1), lessThan(px + 1e-9));
      }
    });

    test('caps: 8 px/pt for pages, 4 for sheets, a floor at the coarsest', () {
      expect(Lod.maxLevelFor(8), 6);
      expect(Lod.maxLevelFor(4), 4);
      expect(Lod.levelFor(50, maxScale: 8), 6);
      expect(Lod.levelFor(50, maxScale: 4), 4);
      expect(Lod.levelFor(3.9, maxScale: 4), 4);
      expect(Lod.levelFor(1e-9), Lod.minLevel);
    });

    test('tiles are 512 device pixels', () {
      for (final level in [-3, 0, 1, 4, 6]) {
        final grid = TileGrid(const Size(5000, 5000), level);
        expect(grid.tilePoints * grid.scale, closeTo(512, 1e-9));
      }
    });

    test('base images exist for parts up to 4096 pt', () {
      expect(Lod.baseScaleFor(const Size(612, 792)), closeTo(384 / 792, 1e-12));
      expect(Lod.baseScaleFor(const Size(100, 100)), 1.0);
      expect(Lod.baseScaleFor(const Size(24000, 600)), isNull);
    });
  });

  group('tile grid and visible ranges', () {
    test('the last tile is clipped to the part', () {
      final g = TileGrid(const Size(2384, 3370), 6); // 8 px/pt, 64 pt tiles
      expect(g.cols, 38);
      expect(g.rows, 53);
      expect(g.tileRect(0, 0), const Rect.fromLTWH(0, 0, 64, 64));
      expect(g.tileRect(37, 52), const Rect.fromLTWH(2368, 3328, 16, 42));
    });

    test('far corner of a huge page: the window gives just the last tiles', () {
      final g = TileGrid(const Size(2384, 3370), 6);
      // A 400x600 px viewport at 8 px/pt is 50x75 pt; plus half a viewport.
      const window = Rect.fromLTRB(2384 - 75, 3370 - 112, 2384, 3370);
      final r = g.range(window)!;
      expect(r.$2, 37, reason: 'last column');
      expect(r.$4, 52, reason: 'last row');
      expect((r.$2 - r.$1 + 1) * (r.$4 - r.$3 + 1), lessThan(40));
      // Top-left corner likewise.
      final tl = g.range(const Rect.fromLTWH(0, 0, 75, 112))!;
      expect((tl.$1, tl.$3), (0, 0));
    });

    test('far right end of a wide sheet', () {
      final g = TileGrid(const Size(24000, 600), 4); // 4 px/pt, 128 pt tiles
      expect(g.cols, 188);
      expect(g.rows, 5);
      final r = g.range(const Rect.fromLTWH(23800, 0, 200, 600))!;
      expect(r.$2, 187);
      expect(r.$1, 185);
      expect((r.$3, r.$4), (0, 4));
    });

    test('a region outside the part has no tiles; one touching an edge does '
        'not spill into the next tile', () {
      final g = TileGrid(const Size(1000, 1000), 0); // 512 pt tiles
      expect(g.range(const Rect.fromLTWH(2000, 2000, 10, 10)), isNull);
      expect(g.range(const Rect.fromLTWH(0, 0, 512, 512)), (0, 0, 0, 0));
      expect(g.range(const Rect.fromLTWH(0, 0, 513, 10)), (0, 1, 0, 0));
    });

    test('tile keys include document, revision and level', () {
      const a = TileKey(
        docId: 1,
        part: 2,
        revision: 0,
        level: 3,
        col: 4,
        row: 5,
      );
      const b = TileKey(
        docId: 1,
        part: 2,
        revision: 0,
        level: 3,
        col: 4,
        row: 5,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(
          const TileKey(
            docId: 2,
            part: 2,
            revision: 0,
            level: 3,
            col: 4,
            row: 5,
          ),
        ),
      );
      expect(
        a,
        isNot(
          const TileKey(
            docId: 1,
            part: 2,
            revision: 1,
            level: 3,
            col: 4,
            row: 5,
          ),
        ),
      );
      expect(
        a,
        isNot(
          const TileKey(
            docId: 1,
            part: 2,
            revision: 0,
            level: 4,
            col: 4,
            row: 5,
          ),
        ),
      );
      const base = TileKey.base(docId: 1, part: 2, revision: 0);
      expect(base.isBase, isTrue);
      expect(a.isBase, isFalse);
    });
  });
}
