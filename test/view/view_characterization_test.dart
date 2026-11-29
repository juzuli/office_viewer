// The P0 characterization checklist (CHAR-01..07) of the old PageView based
// view, ported to the custom document viewport.
//
// Each behaviour is still covered; where the decided defaults (roadmap Q1-Q3)
// deliberately changed it, the test says so:
//
//   CHAR-01 snap paging: now `OfficeScrollMode.pagedVertical` (the default for
//           slides), each part settling at the top of the viewport. Pages
//           default to continuous scrolling.
//   CHAR-02 minimum zoom: was "fit width"; now the minimum is fit page and
//           the initial zoom fits the width, capped at 150% (Q3). A page is
//           inset by `OfficePartDecoration.padding` (points) instead of a
//           fixed 12 logical px.
//   CHAR-03 centring of small parts: changed. A part shorter than the
//           viewport starts at the top in every vertical mode (a single
//           part, a paged or a continuous strip): centred slides floated
//           mid-screen on phones. It is still centred across, and a
//           horizontal strip still centres its parts.
//   CHAR-04 horizontal pan only on overflow: unchanged.
//   CHAR-05 sheet culling: sheets are `singlePart`; only the visible window
//           plus half a viewport of prefetch is requested.
//   CHAR-06 goToPart animates (~360 ms): unchanged, now a viewport motion.
//   CHAR-07 double-tap toggles zoom: now zooms around the tapped position;
//           honours doubleTapZoomEnabled / zoomEnabled / maxZoom.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

const _pad = 12.0; // OfficePartDecoration.padding default (points)

/// Where an aligned part's top sits: the strip padding, at the view's scale.
double _top(ViewHarness h) => _pad * h.viewport.transform.scale;

/// Fit-width scale for a [width]-pt part in the 400 px wide test viewport.
double _fit(double width, [double viewW = 400]) => viewW / (width + 2 * _pad);

const _paged = OfficeViewOptions(
  pagesScrollMode: OfficeScrollMode.pagedVertical,
);

Future<void> _drag(
  WidgetTester tester,
  Offset from,
  Offset by, {
  int steps = 8,
}) async {
  final g = await tester.startGesture(from);
  for (var i = 1; i <= steps; i++) {
    await g.moveTo(from + by * (i / steps));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await tester.pumpAndSettle();
}

void main() {
  group('CHAR-01 paged vertical scrolling', () {
    testWidgets('CHAR-01 a paged strip starts with part 0 at the top', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 3),
        options: _paged,
      );
      expect(h.viewport.scrollMode, OfficeScrollMode.pagedVertical);
      expect(h.controller.currentPart, 0);
      expect(partBounds(h, 0).top, closeTo(_top(h), 1.0));
    });

    testWidgets('CHAR-01 slides default to paged vertical', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 3, kind: PartKind.slide),
      );
      expect(h.viewport.scrollMode, OfficeScrollMode.pagedVertical);
    });

    testWidgets('CHAR-01 drag past half a part settles on the next part', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 3),
        options: _paged,
      );
      await _drag(tester, const Offset(200, 500), const Offset(0, -350));
      expect(h.controller.currentPart, 1);
      expect(partBounds(h, 1).top, closeTo(_top(h), 1.0));
    });

    testWidgets('CHAR-01 short drag springs back to the same part', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 3),
        options: _paged,
      );
      await _drag(tester, const Offset(200, 400), const Offset(0, -120));
      expect(h.controller.currentPart, 0);
      expect(partBounds(h, 0).top, closeTo(_top(h), 1.0));
    });

    testWidgets('CHAR-01 cannot page past the last part', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 2),
        options: _paged,
      );
      await _drag(tester, const Offset(200, 500), const Offset(0, -350));
      await _drag(tester, const Offset(200, 500), const Offset(0, -350));
      expect(h.controller.currentPart, 1);
      expect(partBounds(h, 1).top, closeTo(_top(h), 1.0));
    });

    testWidgets('CHAR-01 panEnabled: false disables paging by drag', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 3),
        options: _paged.copyWith(panEnabled: false),
      );
      await _drag(tester, const Offset(200, 500), const Offset(0, -350));
      expect(h.controller.currentPart, 0);
      // Programmatic goToPart still works while pan is locked.
      h.controller.goToPart(1);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 1);
      expect(partBounds(h, 1).top, closeTo(_top(h), 1.0));
    });

    testWidgets('CHAR-01 pages scroll continuously by default', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      expect(h.viewport.scrollMode, OfficeScrollMode.continuousVertical);
      await _drag(tester, const Offset(200, 500), const Offset(0, -120));
      // Free scrolling: it stays where the finger left it (plus fling),
      // it does not snap to a part.
      final top = partBounds(h, 0).top;
      expect(top, lessThan(-60));
      expect(top, greaterThan(-400));
    });
  });

  group('CHAR-02 zoom range and fit', () {
    testWidgets('CHAR-02 the initial zoom fits the width (inset by padding)', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      final b = partBounds(h, 0);
      final s = _fit(612);
      expect(b.left, closeTo(_pad * s, 0.5));
      expect(b.width, closeTo(612 * s, 0.5));
      expect(b.height, closeTo(792 * s, 0.5));
      expect(h.controller.zoom.fit, ZoomFit.width);
    });

    testWidgets('CHAR-02 same fit width in the multi-part layout', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      final b = partBounds(h, 0);
      expect(b.width, closeTo(612 * _fit(612), 0.5));
    });

    testWidgets('CHAR-02 the initial fit width is capped at 150% (Q3)', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        size: const Size(1600, 900),
      );
      expect(h.controller.zoom.percent, closeTo(150, 0.01));
      expect(h.controller.zoom.fit, ZoomFit.width);
      // An explicit fit width is not capped.
      h.controller.fitWidth();
      await tester.pumpAndSettle();
      expect(h.controller.zoom.percent, greaterThan(150));
    });

    testWidgets('CHAR-02 sheets open at 100% (Q3)', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 1,
          kind: PartKind.sheet,
          partSize: const Size(2000, 3000),
        ),
        fileName: 'b.xlsx',
      );
      expect(h.controller.zoom.percent, closeTo(100, 0.01));
      expect(h.controller.zoom.fit, isNull);
    });

    testWidgets('CHAR-02 setZoom below the minimum is clamped to fit page', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      final fitPercent = h.controller.zoom.percent;
      h.controller.setZoom(const ZoomLevel.percent(10));
      await tester.pumpAndSettle();
      expect(h.controller.zoom.percent, closeTo(fitPercent, 0.01));
      expect(h.controller.zoom.canZoomOut, isFalse);
      expect(partBounds(h, 0).width, closeTo(612 * _fit(612), 0.5));
    });

    testWidgets('CHAR-02 zoom 2x doubles the content width (both layouts)', (
      tester,
    ) async {
      for (final parts in [1, 3]) {
        final h = await pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts),
        );
        final fit = h.controller.zoom.percent;
        h.controller.setZoom(ZoomLevel.percent(2 * fit));
        await tester.pumpAndSettle();
        expect(
          partBounds(h, 0).width,
          closeTo(2 * 612 * _fit(612), 1.0),
          reason: '$parts part(s)',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('CHAR-02 setZoom above the maximum is clamped to 500%', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      h.controller.setZoom(const ZoomLevel.percent(9999));
      await tester.pumpAndSettle();
      expect(h.controller.zoom.percent, closeTo(500, 0.01));
      expect(h.controller.zoom.canZoomIn, isFalse);
    });
  });

  group('CHAR-03 a part smaller than the viewport', () {
    const short = Size(612, 200);

    testWidgets('CHAR-03 a single part starts at the top, centred across', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1, partSize: short),
      );
      final b = partBounds(h, 0);
      expect(b.height, closeTo(200 * _fit(612), 0.5));
      expect(b.top, closeTo(_pad * _fit(612), 0.5));
      expect(b.left, closeTo(_pad * _fit(612), 0.5));
      expect(b.right, closeTo(400 - _pad * _fit(612), 0.5));
    });

    testWidgets('CHAR-03 a paged strip starts each part at the top', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 2, partSize: short),
        options: _paged,
      );
      expect(partBounds(h, 0).top, closeTo(_pad * _fit(612), 0.5));
    });

    testWidgets('CHAR-03 a horizontal strip still centres its parts', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 3,
          partSize: short,
          kind: PartKind.slide,
        ),
        options: const OfficeViewOptions(
          slidesScrollMode: OfficeScrollMode.pagedHorizontal,
        ),
      );
      final b = partBounds(h, 0);
      expect(b.top, closeTo(600 - b.bottom, 1.0));
      expect(b.center.dx, closeTo(200, 1.0));
    });

    testWidgets('CHAR-03 a continuous strip starts at the top too', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 10, partSize: short),
      );
      expect(partBounds(h, 0).top, closeTo(_pad * _fit(612), 0.5));
    });

    testWidgets('CHAR-03 a taller-than-viewport page is not shifted down', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1, partSize: const Size(612, 2000)),
      );
      final b = partBounds(h, 0);
      expect(b.top, closeTo(_pad * _fit(612), 0.5));
      expect(b.height, greaterThan(600));
    });
  });

  group('CHAR-04 horizontal pan only when content overflows', () {
    for (final parts in [1, 3]) {
      testWidgets('CHAR-04 no horizontal movement at fit width ($parts)', (
        tester,
      ) async {
        final h = await pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts),
        );
        final before = partBounds(h, 0).left;
        await _drag(tester, const Offset(300, 300), const Offset(-120, 0));
        expect(partBounds(h, 0).left, closeTo(before, 0.01));
      });

      testWidgets('CHAR-04 pans horizontally once zoomed in ($parts)', (
        tester,
      ) async {
        final h = await pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts),
        );
        h.controller.setZoom(ZoomLevel.percent(2 * h.controller.zoom.percent));
        await tester.pumpAndSettle();
        final before = partBounds(h, 0).left;
        await _drag(tester, const Offset(300, 300), const Offset(-120, 0));
        expect(partBounds(h, 0).left, lessThan(before - 50));
        // Clamped at the far edge: the page's right edge meets the viewport's
        // (inset by the padding).
        for (var i = 0; i < 3; i++) {
          await _drag(tester, const Offset(350, 300), const Offset(-340, 0));
        }
        final right = partBounds(h, 0).right;
        expect(right, closeTo(400 - _pad * h.viewport.transform.scale, 1.0));
      });
    }

    testWidgets('CHAR-04 panEnabled: false locks horizontal pan when zoomed', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(panEnabled: false),
      );
      h.controller.setZoom(ZoomLevel.percent(2 * h.controller.zoom.percent));
      await tester.pumpAndSettle();
      final before = partBounds(h, 0).left;
      await _drag(tester, const Offset(300, 300), const Offset(-120, 0));
      expect(partBounds(h, 0).left, closeTo(before, 0.01));
    });
  });

  group('CHAR-05 sheet culling', () {
    // Narrow, very tall sheet: 612 x 20000 pt. Its tile grid has hundreds of
    // tiles, but only the ones near the viewport may be requested.
    const sheet = Size(612, 20000);

    void expectOnlyNear(
      List<TileRequest> requests, {
      required double topPt,
      required double heightPt,
    }) {
      final tiles = requests.where((r) => r.region != Offset.zero & sheet);
      expect(tiles, isNotEmpty);
      // The visible window plus half a viewport of prefetch on each side,
      // and a tile of slack for the grid alignment.
      const tile = 512 / 4.0; // largest level for sheets: 4 px/pt
      final lo = topPt - heightPt / 2 - 2 * tile;
      final hi = topPt + heightPt + heightPt / 2 + 2 * tile;
      for (final r in tiles) {
        expect(
          r.region.bottom > lo && r.region.top < hi,
          isTrue,
          reason: 'tile ${r.region} is outside the window [$lo, $hi]',
        );
      }
      expect(tiles.map((r) => r.region).toSet().length, lessThan(60));
    }

    testWidgets('CHAR-05 a sheet requests only the visible window', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(
        partCount: 1,
        kind: PartKind.sheet,
        partSize: sheet,
      );
      final h = await pumpView(tester, engine: engine, fileName: 'book.xlsx');
      final s = h.viewport.transform.scale;
      expectOnlyNear(engine.requestLog, topPt: 0, heightPt: 600 / s);

      // Scroll far down: a different window is requested, row 0 is not.
      engine.clearRequestLog();
      h.viewport.jumpTo(
        h.viewport.transform.withOrigin(const Offset(0, 3000 / 1.0)),
      );
      await h.settle();
      expectOnlyNear(engine.requestLog, topPt: 3000, heightPt: 600 / s);
      expect(
        engine.requestLog
            .where((r) => r.region != Offset.zero & sheet)
            .every((r) => r.region.top > 0),
        isTrue,
      );
    });

    testWidgets('CHAR-05 a multi-sheet document shows one sheet at a time', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(
        partCount: 2,
        kind: PartKind.sheet,
        partSize: sheet,
      );
      final h = await pumpView(tester, engine: engine, fileName: 'book.xlsx');
      expect(h.viewport.scrollMode, OfficeScrollMode.singlePart);
      expect(engine.requestLog.map((r) => r.partIndex).toSet(), {0});
      h.controller.goToPart(1);
      await h.settle();
      expect(engine.requestLog.map((r) => r.partIndex).toSet(), {0, 1});
    });

    testWidgets('CHAR-05 a fit-page part is covered by its tiles', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(partCount: 1);
      await pumpView(tester, engine: engine);
      // A normal 612x792 page: its tile requests cover the whole page.
      final part = Offset.zero & const Size(612, 792);
      final tiles = engine.requestLog.where((r) => r.region != part);
      final union = tiles
          .map((r) => r.region)
          .reduce((a, b) => a.expandToInclude(b));
      expect(union, part);
    });
  });

  group('CHAR-06 goToPart animates to the part', () {
    testWidgets('CHAR-06 animates (not jumps) and ends on the target', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 8));
      final start = partBounds(h, 2).top;
      h.controller.goToPart(2);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final mid = partBounds(h, 2).top;
      expect(mid, lessThan(start));
      expect(mid, greaterThan(_pad * _fit(612) + 1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(partBounds(h, 2).top, closeTo(_pad * _fit(612), 1.0));
      expect(h.controller.currentPart, 2);
    });

    testWidgets('CHAR-06 the animation is monotonic and takes ~360 ms', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 8));
      h.controller.goToPart(3);
      await tester.pump();
      var last = h.viewport.transform.origin.dy;
      var settledAtMs = -1;
      final target = h.viewport.layout!.partRect(3).top - _pad;
      for (var ms = 20; ms <= 600; ms += 20) {
        await tester.pump(const Duration(milliseconds: 20));
        final y = h.viewport.transform.origin.dy;
        expect(y, greaterThanOrEqualTo(last - 1e-6));
        last = y;
        if (settledAtMs < 0 && (y - target).abs() < 1e-6) settledAtMs = ms;
      }
      expect(settledAtMs, inInclusiveRange(300, 440));
      expect(h.controller.currentPart, 3);
    });

    testWidgets('CHAR-06 an out-of-range goToPart is ignored', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      final before = h.viewport.transform;
      h.controller.goToPart(9);
      h.controller.goToPart(-1);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 0);
      expect(h.viewport.transform, before);
    });

    testWidgets('CHAR-06 reduced motion jumps instead of animating', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 8),
        disableAnimations: true,
      );
      h.controller.goToPart(2);
      await tester.pump();
      expect(partBounds(h, 2).top, closeTo(_pad * _fit(612), 1.0));
    });
  });

  group('CHAR-07 double-tap zooms', () {
    Future<void> doubleTap(WidgetTester tester, Offset p) async {
      await tester.tapAt(p);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(p);
      await tester.pumpAndSettle();
    }

    for (final parts in [1, 3]) {
      testWidgets('CHAR-07 zooms in, then back out ($parts part layout)', (
        tester,
      ) async {
        final h = await pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts),
        );
        final fit = h.viewport.transform.scale;
        await doubleTap(tester, const Offset(200, 300));
        expect(h.viewport.transform.scale, closeTo(2 * fit, 1e-6));
        await tester.pump(const Duration(seconds: 1));
        await doubleTap(tester, const Offset(200, 300));
        expect(h.viewport.transform.scale, closeTo(fit, 1e-6));
      });
    }

    testWidgets('CHAR-07 zooms around the tapped position', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      const tap = Offset(300, 200);
      final doc = h.viewport.transform.viewportToDoc(tap);
      await doubleTap(tester, tap);
      final back = h.viewport.transform.docToViewport(doc);
      expect((back - tap).distance, lessThan(0.5));
    });

    testWidgets('CHAR-07 doubleTapZoomEnabled: false ignores double-tap', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(doubleTapZoomEnabled: false),
      );
      final fit = h.viewport.transform.scale;
      await doubleTap(tester, const Offset(200, 300));
      expect(h.viewport.transform.scale, fit);
    });

    testWidgets('CHAR-07 zoomEnabled: false ignores double-tap', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(zoomEnabled: false),
      );
      final fit = h.viewport.transform.scale;
      await doubleTap(tester, const Offset(200, 300));
      expect(h.viewport.transform.scale, fit);
      // The host can still drive zoom from chrome.
      h.controller.setZoom(const ZoomLevel.percent(150));
      await tester.pumpAndSettle();
      expect(h.controller.zoom.percent, closeTo(150, 0.01));
    });

    testWidgets('CHAR-07 the double-tap target is capped by maxZoom', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: OfficeViewOptions(
          maxZoom: ZoomLevel.percent(
            // 1.5x the fit zoom of the 400 px viewport.
            1.5 * _fit(612) * 72 / 96 * 100,
          ),
        ),
      );
      final fit = h.viewport.transform.scale;
      await doubleTap(tester, const Offset(200, 300));
      expect(h.viewport.transform.scale, closeTo(1.5 * fit, 1e-6));
    });
  });
}
