// Characterization tests for today's `OfficeDocumentView` (lib/src/view.dart).
//
// These pin down the behaviour of the CURRENT view (PageView snap paging, a
// ScrollView per part, per-sheet viewport culling) so that the P2b rewrite
// (single custom document viewport) can be checked against it. This file is
// deleted after P2.
//
// P2b CHECKLIST: the new viewport must preserve each of these behaviours, or
// deliberately change it with a documented reason.
//
//   CHAR-01 multi-part vertical snap paging
//           (a drag past half a slot settles on the next part; a short drag
//            springs back; the controller's currentPart follows the scroll)
//   CHAR-02 fit-width minimum zoom
//           (content is exactly viewport width minus padding; setZoom below
//            minZoom is clamped; zoom 2 doubles the content width)
//   CHAR-03 centring of a part smaller than the viewport
//           (equal top/bottom gap, single-part and multi-part layouts)
//   CHAR-04 horizontal pan only when content overflows
//           (no horizontal movement at fit-width; pans once zoomed in;
//            panEnabled: false locks it)
//   CHAR-05 sheet viewport culling requests only overlapping tiles
//           (single-part sheet and multi-part sheet slots)
//   CHAR-06 goToPart animates to the part (about 360 ms, not a jump)
//   CHAR-07 double-tap toggles zoom (1.0 <-> 2.0; honours
//           doubleTapZoomEnabled)
//
// Tests use FakeOfficeEngine on a fixed 400x600 logical viewport at DPR 1.
// Layout maths asserted below (tolerances are deliberate, not pixel-exact):
//   canvasW = viewportW - 2 * pagePadding     (400 - 24 = 376)
//   fit     = canvasW / part.size.width
//   content = part.size * fit * tileZoom

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

const _viewport = Size(400, 600);
const _pad = 12.0; // OfficeViewOptions.pagePadding default
const _canvasW = 400.0 - 2 * _pad;

class _Harness {
  _Harness(this.engine, this.controller);
  final FakeOfficeEngine engine;
  final OfficeDocumentController controller;
}

Future<_Harness> _pumpView(
  WidgetTester tester, {
  required FakeOfficeEngine engine,
  OfficeViewOptions options = const OfficeViewOptions(),
  String fileName = 'doc.docx',
}) async {
  tester.view.physicalSize = _viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final registry = OfficeEngineRegistry.instance
    ..clear()
    ..register(engine);
  final controller = OfficeDocumentController(
    registry: registry,
    viewOptions: options,
  );
  addTearDown(() {
    controller.dispose();
    registry.clear();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: OfficeDocumentView(controller: controller)),
    ),
  );
  await tester.runAsync(() => controller.load(DocumentSource.file(fileName)));
  await tester.pump();
  await tester.pump();
  return _Harness(engine, controller);
}

/// Global rects of every mounted tile (RawImage), in tree order.
List<Rect> _tileRects(WidgetTester tester) => [
  for (final e in find.byType(RawImage).evaluate())
    tester.getRect(find.byElementPredicate((x) => x == e)),
];

Rect _union(Iterable<Rect> rects) =>
    rects.reduce((a, b) => a.expandToInclude(b));

PageController _pageController(WidgetTester tester) =>
    tester.widget<PageView>(find.byType(PageView)).controller!;

Finder _verticalScrollable() =>
    find.byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical);

void main() {
  tearDown(() => OfficeEngineRegistry.instance.clear());

  group('CHAR-01 multi-part vertical snap paging', () {
    testWidgets(
      'CHAR-01 uses a vertical PageView with one viewport-high slot per part',
      (tester) async {
        final h = await _pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: 3),
        );
        final pv = tester.widget<PageView>(find.byType(PageView));
        expect(pv.scrollDirection, Axis.vertical);
        expect(pv.physics, isA<PageScrollPhysics>());
        expect(h.controller.currentPart, 0);
        expect(_pageController(tester).page, 0.0);
        // Slot height equals the viewport height.
        expect(_pageController(tester).position.viewportDimension, 600.0);
      },
    );

    testWidgets('CHAR-01 drag past half a slot settles on the next part', (
      tester,
    ) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      await tester.drag(find.byType(PageView), const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(_pageController(tester).page, 1.0);
      expect(_pageController(tester).position.pixels, 600.0);
      // Scroll-driven change is mirrored to the controller (chrome follows).
      expect(h.controller.currentPart, 1);
    });

    testWidgets('CHAR-01 short drag springs back to the same part', (
      tester,
    ) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      await tester.drag(find.byType(PageView), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(_pageController(tester).page, 0.0);
      expect(h.controller.currentPart, 0);
    });

    testWidgets('CHAR-01 cannot page past the last part', (tester) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 2));
      await tester.drag(find.byType(PageView), const Offset(0, -350));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(PageView), const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(_pageController(tester).page, 1.0);
      expect(h.controller.currentPart, 1);
    });

    testWidgets('CHAR-01 panEnabled: false disables snap paging by drag', (
      tester,
    ) async {
      final h = await _pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 3),
        options: const OfficeViewOptions(panEnabled: false),
      );
      expect(
        tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>(),
      );
      await tester.drag(find.byType(PageView), const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 0);
      // Programmatic goToPart still works while pan is locked.
      h.controller.goToPart(1);
      await tester.pumpAndSettle();
      expect(_pageController(tester).page, 1.0);
    });

    testWidgets('CHAR-01 single-part documents do not use a PageView', (
      tester,
    ) async {
      await _pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      expect(find.byType(PageView), findsNothing);
    });
  });

  group('CHAR-02 fit-width minimum zoom', () {
    testWidgets('CHAR-02 content width is viewport minus padding at zoom 1', (
      tester,
    ) async {
      await _pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      final rects = _tileRects(tester);
      expect(rects, isNotEmpty);
      final r = _union(rects);
      expect(r.left, closeTo(_pad, 0.5));
      expect(r.width, closeTo(_canvasW, 0.5));
      // Height keeps the 612x792 aspect ratio.
      expect(r.height, closeTo(_canvasW * 792 / 612, 0.5));
    });

    testWidgets('CHAR-02 same fit-width width in the multi-part layout', (
      tester,
    ) async {
      await _pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      final r = _union(_tileRects(tester));
      expect(r.left, closeTo(_pad, 0.5));
      expect(r.width, closeTo(_canvasW, 0.5));
    });

    testWidgets('CHAR-02 setZoom below minZoom is clamped to fit-width', (
      tester,
    ) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      h.controller.setTileZoom(0.4);
      await tester.pump();
      await tester.pump();
      expect(h.controller.tileZoom, 1.0);
      expect(_union(_tileRects(tester)).width, closeTo(_canvasW, 0.5));
    });

    testWidgets('CHAR-02 zoom 2 doubles the content width (both layouts)', (
      tester,
    ) async {
      for (final parts in [1, 3]) {
        final h = await _pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts),
        );
        h.controller.setTileZoom(2.0);
        await tester.pump();
        await tester.pump();
        expect(
          _union(_tileRects(tester)).width,
          closeTo(2 * _canvasW, 1.0),
          reason: '$parts part(s)',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('CHAR-02 setZoom above maxZoom is clamped', (tester) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      h.controller.setTileZoom(99);
      expect(h.controller.tileZoom, 5.0);
    });
  });

  group('CHAR-03 centring of a part smaller than the viewport', () {
    // 612x200 at fit-width is 376 x 122.9, far shorter than the 576 high slot.
    const short = Size(612, 200);
    final contentH = short.height * _canvasW / short.width;

    for (final parts in [1, 2]) {
      testWidgets('CHAR-03 vertically centred ($parts part layout)', (
        tester,
      ) async {
        await _pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts, partSize: short),
        );
        // Only part 0 is on screen; keep rects that start inside the viewport.
        final rects = _tileRects(tester)
            .where((r) => r.top < _viewport.height)
            .toList();
        expect(rects, isNotEmpty);
        final r = _union(rects);
        expect(r.height, closeTo(contentH, 0.5));
        final gapTop = r.top;
        final gapBottom = _viewport.height - r.bottom;
        expect(gapTop, closeTo(gapBottom, 1.0));
        expect(gapTop, greaterThan(100));
        // And horizontally the page fills the padded width.
        expect(r.left, closeTo(_pad, 0.5));
        expect(r.right, closeTo(_viewport.width - _pad, 0.5));
      });
    }

    testWidgets('CHAR-03 a taller-than-viewport page is not shifted down', (
      tester,
    ) async {
      // 612x792 at fit-width is 486.6 high: fits (576). Make it too tall.
      await _pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1, partSize: const Size(612, 2000)),
      );
      final r = _union(_tileRects(tester));
      expect(r.top, closeTo(_pad, 0.5));
      expect(r.height, greaterThan(_viewport.height));
    });
  });

  group('CHAR-04 horizontal pan only when content overflows', () {
    for (final parts in [1, 3]) {
      testWidgets('CHAR-04 no horizontal movement at fit-width ($parts)', (
        tester,
      ) async {
        await _pumpView(tester, engine: FakeOfficeEngine(partCount: parts));
        final before = _union(_tileRects(tester)).left;
        await tester.dragFrom(const Offset(200, 300), const Offset(-120, 0));
        await tester.pumpAndSettle();
        expect(_union(_tileRects(tester)).left, closeTo(before, 0.01));
      });

      testWidgets('CHAR-04 pans horizontally once zoomed in ($parts)', (
        tester,
      ) async {
        final h = await _pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts),
        );
        h.controller.setTileZoom(2.0);
        await tester.pump();
        await tester.pump();
        final before = _union(_tileRects(tester)).left;
        await tester.dragFrom(const Offset(200, 300), const Offset(-120, 0));
        await tester.pumpAndSettle();
        final after = _union(_tileRects(tester)).left;
        expect(after, lessThan(before - 50));
        // Clamped: cannot scroll further than the overflow (376 px).
        await tester.dragFrom(const Offset(350, 300), const Offset(-340, 0));
        await tester.pumpAndSettle();
        await tester.dragFrom(const Offset(350, 300), const Offset(-340, 0));
        await tester.pumpAndSettle();
        final right = _union(_tileRects(tester));
        expect(right.right, closeTo(_viewport.width - _pad, 1.0));
      });
    }

    testWidgets('CHAR-04 panEnabled: false locks horizontal pan when zoomed', (
      tester,
    ) async {
      final h = await _pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(panEnabled: false),
      );
      h.controller.setTileZoom(2.0);
      await tester.pump();
      await tester.pump();
      final before = _union(_tileRects(tester)).left;
      await tester.dragFrom(const Offset(200, 300), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(_union(_tileRects(tester)).left, closeTo(before, 0.01));
    });
  });

  group('CHAR-05 sheet viewport culling', () {
    // Narrow, very tall sheet: 612 x 20000 pt. Tile grid is 3 x 79 = 237
    // tiles, but only the ones near the viewport may be requested.
    const sheet = Size(612, 20000);
    const tp = OfficeDocumentView.tilePoints; // 256
    final ppp = _canvasW / sheet.width; // px per point at zoom 1

    void expectOnlyNear(
      List<TileRequest> requests, {
      required double topPt,
      required double heightPt,
    }) {
      expect(requests, isNotEmpty);
      final lo = topPt - tp; // view inflates the visible window by one tile
      final hi = topPt + heightPt + tp;
      for (final r in requests) {
        expect(
          r.region.bottom > lo && r.region.top < hi,
          isTrue,
          reason: 'tile ${r.region} is outside visible window [$lo, $hi]',
        );
      }
      // Far fewer than the 237 tiles of the whole sheet.
      expect(requests.map((r) => r.region).toSet().length, lessThan(30));
    }

    testWidgets('CHAR-05 single-part sheet requests only visible tiles', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(
        partCount: 1,
        kind: PartKind.sheet,
        partSize: sheet,
      );
      await _pumpView(tester, engine: engine, fileName: 'book.xlsx');
      await tester.pump();
      expectOnlyNear(
        engine.requestLog,
        topPt: 0,
        heightPt: _viewport.height / ppp,
      );

      // Scroll down 3000 px; a different window is requested, row 0 is not.
      engine.clearRequestLog();
      tester
          .state<ScrollableState>(_verticalScrollable().first)
          .position
          .jumpTo(3000);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expectOnlyNear(
        engine.requestLog,
        topPt: 3000 / ppp,
        heightPt: _viewport.height / ppp,
      );
      expect(engine.requestLog.every((r) => r.region.top > 0), isTrue);
    });

    testWidgets('CHAR-05 multi-part sheet slot culls the same way', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(
        partCount: 2,
        kind: PartKind.sheet,
        partSize: sheet,
      );
      await _pumpView(tester, engine: engine, fileName: 'book.xlsx');
      await tester.pump();
      // Part 0 is on screen. Part 1 may be pre-built (implicit scrolling), but
      // each part may only request its own visible window: rows near the top.
      expectOnlyNear(
        engine.requestLog,
        topPt: 0,
        heightPt: _viewport.height / ppp,
      );
      expect(engine.requestLog.map((r) => r.partIndex).toSet(), contains(0));
    });

    testWidgets('CHAR-05 non-sheet pages are not culled (fit-width page)', (
      tester,
    ) async {
      // A normal 612x792 page mounts its whole 3x4 grid: 12 tiles.
      final engine = FakeOfficeEngine(partCount: 1);
      await _pumpView(tester, engine: engine);
      final distinct = engine.requestLog.map((r) => r.region).toSet();
      expect(distinct.length, 12);
    });
  });

  group('CHAR-06 goToPart animates to the part', () {
    testWidgets('CHAR-06 animates (not jumps) and ends on the target part', (
      tester,
    ) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      h.controller.goToPart(2);
      await tester.pump(); // start the animation
      await tester.pump(const Duration(milliseconds: 100));
      final mid = _pageController(tester).page!;
      expect(mid, greaterThan(0.0));
      expect(mid, lessThan(2.0));
      // Settles within the 360 ms animation.
      await tester.pump(const Duration(milliseconds: 400));
      expect(_pageController(tester).page, 2.0);
      expect(h.controller.currentPart, 2);
    });

    testWidgets('CHAR-06 animation is monotonic and takes about 360 ms', (
      tester,
    ) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      h.controller.goToPart(3);
      await tester.pump();
      var last = 0.0;
      var settledAtMs = -1;
      for (var ms = 20; ms <= 600; ms += 20) {
        await tester.pump(const Duration(milliseconds: 20));
        final p = _pageController(tester).page!;
        expect(p, greaterThanOrEqualTo(last - 1e-6));
        last = p;
        if (settledAtMs < 0 && (p - 3.0).abs() < 1e-6) settledAtMs = ms;
      }
      expect(last, 3.0);
      expect(settledAtMs, inInclusiveRange(300, 440));
    });

    testWidgets('CHAR-06 out-of-range goToPart is ignored', (tester) async {
      final h = await _pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      h.controller.goToPart(9);
      h.controller.goToPart(-1);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 0);
      expect(_pageController(tester).page, 0.0);
    });
  });

  group('CHAR-07 double-tap toggles zoom', () {
    Future<void> doubleTap(WidgetTester tester) async {
      const p = Offset(200, 300);
      await tester.tapAt(p);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(p);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
    }

    for (final parts in [1, 3]) {
      testWidgets('CHAR-07 1.0 -> 2.0 -> 1.0 ($parts part layout)', (
        tester,
      ) async {
        final h = await _pumpView(
          tester,
          engine: FakeOfficeEngine(partCount: parts),
        );
        expect(h.controller.tileZoom, 1.0);
        await doubleTap(tester);
        expect(h.controller.tileZoom, 2.0);
        await tester.pump(const Duration(seconds: 1));
        await doubleTap(tester);
        expect(h.controller.tileZoom, 1.0);
      });
    }

    testWidgets('CHAR-07 doubleTapZoomEnabled: false ignores double-tap', (
      tester,
    ) async {
      final h = await _pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(doubleTapZoomEnabled: false),
      );
      await doubleTap(tester);
      expect(h.controller.tileZoom, 1.0);
    });

    testWidgets('CHAR-07 zoomEnabled: false ignores double-tap', (
      tester,
    ) async {
      final h = await _pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(zoomEnabled: false),
      );
      await doubleTap(tester);
      expect(h.controller.tileZoom, 1.0);
      // The host can still drive zoom from chrome.
      h.controller.setTileZoom(1.5);
      expect(h.controller.tileZoom, 1.5);
    });

    testWidgets('CHAR-07 double-tap target is capped by maxZoom', (
      tester,
    ) async {
      final h = await _pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(maxZoom: 1.5),
      );
      await doubleTap(tester);
      expect(h.controller.tileZoom, math.min(2.0, 1.5));
    });
  });
}
