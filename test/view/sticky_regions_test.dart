// P9b: sticky regions (frozen panes) pinned by the viewport: geometry,
// hit-testing, tile requests for the pinned bands, painting.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

Future<(ViewHarness, FakeOfficeEngine)> _pump(
  WidgetTester tester, {
  double rows = 30,
  double cols = 60,
  Size size = const Size(2000, 4000),
}) async {
  final engine = FakeOfficeEngine(
    partCount: 1,
    kind: PartKind.sheet,
    partSize: size,
    stickyRows: rows,
    stickyCols: cols,
  );
  final h = await pumpView(tester, engine: engine, fileName: 'a.xlsx');
  return (h, engine);
}

void main() {
  group('sticky regions', () {
    testWidgets('nothing is displaced while the sheet origin is on screen', (
      tester,
    ) async {
      final (h, _) = await _pump(tester);
      final geo = h.viewport.geometry!;
      expect(geo.stickyShift(0), Offset.zero);
      expect(geo.stickyExtent(0), (rows: 30.0, cols: 60.0));
      // Identity mapping.
      expect(
        geo.partToViewport(0, const Offset(10, 10)),
        geo.transform.docToViewport(
          geo.layout.partRect(0).topLeft + const Offset(10, 10),
        ),
      );
    });

    testWidgets('panning pins the frozen rows to the top of the viewport', (
      tester,
    ) async {
      final (h, _) = await _pump(tester);
      h.viewport.scrollBy(const Offset(0, 600));
      await tester.pump();
      final geo = h.viewport.geometry!;
      final shift = geo.stickyShift(0);
      expect(shift.dx, 0);
      expect(shift.dy, greaterThan(100));
      // A cell of the frozen rows is still at the top of the viewport.
      final cell = geo.partRectToViewport(
        0,
        const Rect.fromLTWH(70, 0, 60, 30),
      );
      expect(cell.top, closeTo(0, 1e-6));
      expect(cell.height, closeTo(30 * geo.transform.scale, 1e-6));
      // A body cell moved with the scroll.
      final body = geo.partRectToViewport(
        0,
        const Rect.fromLTWH(70, 31, 60, 15),
      );
      expect(body.top, lessThan(0));
    });

    testWidgets('panning right pins the frozen columns to the left edge', (
      tester,
    ) async {
      final (h, _) = await _pump(tester);
      h.viewport.scrollBy(const Offset(500, 0));
      await tester.pump();
      final geo = h.viewport.geometry!;
      final shift = geo.stickyShift(0);
      expect(shift.dx, greaterThan(100));
      expect(shift.dy, 0);
      final cell = geo.partRectToViewport(
        0,
        const Rect.fromLTWH(0, 100, 60, 15),
      );
      expect(cell.left, closeTo(0, 1e-6));
    });

    testWidgets('hit-testing maps the pinned bands to their own cells', (
      tester,
    ) async {
      final (h, _) = await _pump(tester);
      h.viewport.scrollBy(const Offset(400, 600));
      await tester.pump();
      final geo = h.viewport.geometry!;
      final s = geo.transform.scale;

      // Top-left corner of the screen: the frozen corner cell.
      final corner = geo.hitTest(const Offset(5, 5))!;
      expect(corner.position.dx, closeTo(5 / s, 1e-6));
      expect(corner.position.dy, closeTo(5 / s, 1e-6));

      // Under the frozen rows, right of the frozen columns: scrolled content.
      final body = geo.hitTest(Offset(60 * s + 20, 30 * s + 20))!;
      expect(body.position.dx, greaterThan(300));
      expect(body.position.dy, greaterThan(300));

      // On the frozen rows but in the scrolled columns.
      final top = geo.hitTest(Offset(60 * s + 20, 5))!;
      expect(top.position.dy, closeTo(5 / s, 1e-6));
      expect(top.position.dx, greaterThan(300));

      // Round trip of a pinned point.
      final p = geo.viewportToPart(0, const Offset(5, 5));
      expect(geo.partToViewport(0, p).dx, closeTo(5, 1e-6));
      expect(geo.partToViewport(0, p).dy, closeTo(5, 1e-6));
    });

    testWidgets('tiles of the pinned bands are requested while scrolled away', (
      tester,
    ) async {
      final (h, engine) = await _pump(tester);
      h.controller.renderCaches.tiles.clear();
      engine.clearRequestLog();
      h.viewport.scrollBy(const Offset(0, 1500));
      await h.settle();
      final tiles = engine.requestLog
          .where((r) => r.region.height < 4000)
          .toList();
      expect(
        tiles.any((r) => r.region.top == 0 && r.region.bottom >= 30),
        isTrue,
        reason: 'the tile row holding the frozen rows is requested',
      );
      expect(
        tiles.any((r) => r.region.top > 1000),
        isTrue,
        reason: 'and the tiles of the scrolled body',
      );
      expect(h.layer.debugUncoveredSlots, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('bands taller than 60% of the viewport are not pinned', (
      tester,
    ) async {
      final (h, _) = await _pump(tester, rows: 600);
      h.viewport.scrollBy(const Offset(0, 800));
      await tester.pump();
      expect(h.viewport.geometry!.stickyShift(0), Offset.zero);
      expect(h.viewport.geometry!.stickyExtent(0).rows, 0);
    });

    testWidgets('parts without sticky bands are unaffected', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 1,
          kind: PartKind.sheet,
          partSize: const Size(2000, 4000),
        ),
        fileName: 'a.xlsx',
      );
      h.viewport.scrollBy(const Offset(300, 600));
      await tester.pump();
      expect(h.viewport.geometry!.stickyShift(0), Offset.zero);
    });

    testWidgets('painting with pinned bands shows the band tiles on top', (
      tester,
    ) async {
      final (h, _) = await _pump(tester);
      h.viewport.scrollBy(const Offset(300, 700));
      await h.settle();
      expect(tester.takeException(), isNull);
      expect(h.layer.debugVisibleSlots, greaterThan(0));
      expect(h.layer.debugExactSlots, h.layer.debugVisibleSlots);
    });
  });
}
