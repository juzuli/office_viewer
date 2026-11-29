// Gesture, wheel, keyboard and scrollbar behaviour of the document viewport.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/viewport/scrollbars.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

int _ptr = 100;

/// A two finger pinch around [centre] from [from] px half-span to [to].
Future<void> _pinch(
  WidgetTester tester, {
  Offset centre = const Offset(200, 300),
  required double from,
  required double to,
  bool release = true,
  int steps = 6,
}) async {
  await tester.pump(const Duration(seconds: 1));
  _ptr += 2;
  final a = await tester.startGesture(centre - Offset(from, 0), pointer: _ptr);
  final b = await tester.startGesture(
    centre + Offset(from, 0),
    pointer: _ptr + 1,
  );
  await tester.pump();
  for (var i = 1; i <= steps; i++) {
    final span = from + (to - from) * i / steps;
    await a.moveTo(centre - Offset(span, 0));
    await b.moveTo(centre + Offset(span, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  if (release) {
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
  }
}

Future<void> _wheel(
  WidgetTester tester,
  Offset at,
  Offset delta, {
  LogicalKeyboardKey? hold,
}) async {
  final pointer = TestPointer(1, PointerDeviceKind.mouse);
  await tester.sendEventToBinding(pointer.hover(at));
  if (hold != null) await tester.sendKeyDownEvent(hold);
  await tester.sendEventToBinding(pointer.scroll(delta));
  if (hold != null) await tester.sendKeyUpEvent(hold);
  await tester.pump();
}

/// Drags from [start] in [steps] equal moves of [step], pumping a frame after
/// each, and calls [during] after every move (before the finger lifts).
Future<void> _drag(
  WidgetTester tester,
  Offset start,
  Offset step, {
  int steps = 6,
  void Function()? during,
  bool release = true,
}) async {
  final g = await tester.startGesture(start);
  await tester.pump();
  for (var i = 0; i < steps; i++) {
    await g.moveBy(step);
    await tester.pump(const Duration(milliseconds: 16));
    during?.call();
  }
  if (release) {
    await g.up();
    await tester.pumpAndSettle();
  }
}

/// Zooms to [percent] and centres the view on the middle of part 1, so a drag
/// can move either way along both axes.
Future<void> _zoomToMiddle(ViewHarness h, double percent) async {
  h.controller.setZoom(ZoomLevel.percent(percent));
  await h.tester.pumpAndSettle();
  final vp = h.viewport;
  final t = vp.transform;
  final mid = vp.layout!.partRect(1).center;
  final origin = mid - Offset(200 / t.scale, 300 / t.scale);
  vp.jumpTo(t.withOrigin(vp.clampOrigin(origin, t.scale)));
  await h.tester.pump();
  final (lo, hi) = vp.originBounds(t.scale);
  expect(hi.dx - lo.dx, greaterThan(100), reason: 'wider than the view');
  expect(vp.transform.origin.dx, inExclusiveRange(lo.dx, hi.dx));
}

void main() {
  group('pinch', () {
    testWidgets('two fingers zoom around the point between them', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      final fit = h.viewport.transform.scale;
      const centre = Offset(200, 300);
      final doc = h.viewport.transform.viewportToDoc(centre);
      await _pinch(tester, centre: centre, from: 20, to: 70);
      final t = h.viewport.transform;
      expect(t.scale, closeTo(fit * 3.5, fit * 0.3));
      expect(
        (t.docToViewport(doc) - centre).distance,
        lessThan(2.0),
        reason: 'the content under the fingers stays under them',
      );
      expect(
        h.controller.zoom.percent,
        closeTo(t.scale / (96 / 72) * 100, 1e-6),
      );
      expect(h.controller.zoom.fit, isNull);
    });

    testWidgets('an off-centre pinch keeps its own focal point fixed', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      const centre = Offset(120, 180);
      final doc = h.viewport.transform.viewportToDoc(centre);
      await _pinch(tester, centre: centre, from: 20, to: 50);
      final back = h.viewport.transform.docToViewport(doc);
      expect((back - centre).distance, lessThan(2.5));
    });

    testWidgets('the level of detail is frozen during the pinch and commits '
        'when the scale is stable', (tester) async {
      final engine = FakeOfficeEngine(partCount: 1);
      final h = await pumpView(tester, engine: engine);
      final before = engine.requestLog.length;
      final beforeScale = engine.requestLog.last.scale;
      await _pinch(tester, from: 20, to: 90, release: false);
      await h.settle(rounds: 1);
      expect(
        engine.requestLog.length,
        before,
        reason: 'tiles are GPU scaled while the fingers are down',
      );
      expect(h.layer.debugUncoveredSlots, 0);
      // Release and wait for the scale to settle: sharper tiles are asked for.
      for (final p in [_ptr, _ptr + 1]) {
        await tester.sendEventToBinding(
          PointerUpEvent(pointer: p, position: const Offset(200, 300)),
        );
      }
      await tester.pumpAndSettle();
      await h.settle();
      expect(engine.requestLog.length, greaterThan(before));
      expect(engine.requestLog.last.scale, greaterThan(beforeScale));
    });

    testWidgets('beyond the limits the view rubber-bands, then clamps', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      h.controller.setZoom(const ZoomLevel.percent(450));
      await tester.pumpAndSettle();
      const max = 5 * 96 / 72;
      await _pinch(tester, from: 20, to: 120, release: false);
      final during = h.viewport.transform.scale;
      expect(during, greaterThan(max), reason: 'rubber band lets it overshoot');
      expect(during, lessThanOrEqualTo(max * 1.25 + 1e-9));
      for (final p in [_ptr, _ptr + 1]) {
        await tester.sendEventToBinding(
          PointerUpEvent(pointer: p, position: const Offset(200, 300)),
        );
      }
      await tester.pumpAndSettle();
      expect(h.viewport.transform.scale, closeTo(max, 1e-9));
      expect(h.controller.zoom.canZoomIn, isFalse);
    });

    testWidgets('zoomEnabled: false ignores pinch', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        options: const OfficeViewOptions(zoomEnabled: false),
      );
      final fit = h.viewport.transform.scale;
      await _pinch(tester, from: 20, to: 80);
      expect(h.viewport.transform.scale, fit);
    });
  });

  group('fling and snap per scroll mode', () {
    testWidgets('continuous: a fling carries on past the drag and does not '
        'snap', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 10));
      final before = h.viewport.transform.origin.dy;
      await tester.flingFrom(
        const Offset(200, 500),
        const Offset(0, -150),
        1500,
      );
      await tester.pumpAndSettle();
      final moved = h.viewport.transform.origin.dy - before;
      expect(
        moved * h.viewport.transform.scale,
        greaterThan(200),
        reason: 'inertia',
      );
      expect(h.controller.currentPart, greaterThan(0));
      // Part boundaries are not aligned: it stopped wherever the fling ended.
      final b = partBounds(h, h.controller.currentPart);
      expect((b.center.dy - 300).abs(), greaterThan(1));
    });

    testWidgets('continuous: the current part follows a 35% reading line', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 10));
      final s = h.viewport.transform.scale;
      final layout = h.viewport.layout!;
      // Put the top of part 4 exactly at the reading line (35% of 600 px).
      final origin = layout.partRect(4).top - 0.35 * 600 / s + 1 / s;
      h.viewport.jumpTo(h.viewport.transform.withOrigin(Offset(0, origin)));
      await tester.pump();
      expect(h.controller.currentPart, 4);
      h.viewport.jumpTo(
        h.viewport.transform.withOrigin(Offset(0, origin - 3 / s)),
      );
      await tester.pump();
      expect(h.controller.currentPart, 3);
    });

    testWidgets('paged vertical: a fling turns exactly one page and aligns it '
        'to the top', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 5),
        options: const OfficeViewOptions(
          pagesScrollMode: OfficeScrollMode.pagedVertical,
        ),
      );
      await tester.flingFrom(
        const Offset(200, 500),
        const Offset(0, -120),
        3000,
      );
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 1);
      expect(
        partBounds(h, 1).top,
        closeTo(12 * h.viewport.transform.scale, 1.0),
      );
      await tester.flingFrom(
        const Offset(200, 100),
        const Offset(0, 120),
        3000,
      );
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 0);
      expect(
        partBounds(h, 0).top,
        closeTo(12 * h.viewport.transform.scale, 1.0),
      );
    });

    testWidgets('paged horizontal: a sideways fling turns the page', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 4, kind: PartKind.slide),
        options: const OfficeViewOptions(
          slidesScrollMode: OfficeScrollMode.pagedHorizontal,
        ),
      );
      expect(h.viewport.scrollMode, OfficeScrollMode.pagedHorizontal);
      await tester.flingFrom(
        const Offset(350, 300),
        const Offset(-120, 0),
        3000,
      );
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 1);
      expect(partBounds(h, 1).center.dx, closeTo(200, 1.0));
    });

    testWidgets('paged: a zoomed part scrolls freely, a fling past its edge '
        'pages on', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 4),
        options: const OfficeViewOptions(
          pagesScrollMode: OfficeScrollMode.pagedVertical,
        ),
      );
      h.controller.setZoom(const ZoomLevel.percent(250));
      await tester.pumpAndSettle();
      final top0 = partBounds(h, 0).top;
      // A slow drag moves inside the part and stays (no snapping).
      final g = await tester.startGesture(const Offset(200, 500));
      await g.moveBy(const Offset(0, -100));
      await tester.pump(const Duration(milliseconds: 100));
      await g.moveBy(const Offset(0, -100));
      await tester.pump(const Duration(milliseconds: 100));
      await g.up();
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 0);
      expect(partBounds(h, 0).top, closeTo(top0 - 200, 25));
      // A hard fling towards the end of the part carries into the next one.
      for (var i = 0; i < 4 && h.controller.currentPart == 0; i++) {
        await tester.flingFrom(
          const Offset(200, 550),
          const Offset(0, -300),
          6000,
        );
        await tester.pumpAndSettle();
      }
      expect(h.controller.currentPart, 1);
      // The next part arrives top-aligned (it does not fit the viewport).
      expect(partBounds(h, 1).top, closeTo(0, 40));
    });

    testWidgets('singlePart: the sheet pans freely and never changes part', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 3,
          kind: PartKind.sheet,
          partSize: const Size(4000, 6000),
        ),
        fileName: 'b.xlsx',
      );
      final before = h.viewport.transform.origin;
      // Clearly diagonal (37 degrees off vertical), so it is not axis-locked.
      await tester.flingFrom(
        const Offset(300, 500),
        const Offset(-150, -200),
        2000,
      );
      await tester.pumpAndSettle();
      final after = h.viewport.transform.origin;
      expect(after.dx, greaterThan(before.dx));
      expect(after.dy, greaterThan(before.dy));
      expect(h.controller.currentPart, 0);
      // 2D: far fling clamps at the sheet's end.
      for (var i = 0; i < 12; i++) {
        await tester.flingFrom(
          const Offset(300, 500),
          const Offset(-100, -300),
          6000,
        );
        await tester.pumpAndSettle();
      }
      final (_, hi) = h.viewport.originBounds(h.viewport.transform.scale);
      expect(h.viewport.transform.origin.dy, closeTo(hi.dy, 1e-6));
      expect(h.controller.currentPart, 0);
    });

    testWidgets('panEnabled: false stops dragging and flinging', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 10),
        options: const OfficeViewOptions(panEnabled: false),
      );
      final before = h.viewport.transform;
      await tester.flingFrom(
        const Offset(200, 500),
        const Offset(0, -200),
        2000,
      );
      await tester.pumpAndSettle();
      expect(h.viewport.transform, before);
    });
  });

  group('drag direction', () {
    testWidgets('fit width: a slanted vertical drag never moves sideways, '
        'not even while the finger is down', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 10));
      final x0 = h.viewport.transform.origin.dx;
      final y0 = h.viewport.transform.origin.dy;
      // About 17 degrees off vertical: a thumb's arc.
      await _drag(
        tester,
        const Offset(150, 500),
        const Offset(12, -40),
        during: () => expect(
          h.viewport.transform.origin.dx,
          closeTo(x0, 1e-9),
          reason: 'no sideways stretch during the drag',
        ),
      );
      expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
      expect(h.viewport.transform.origin.dy, greaterThan(y0));
    });

    testWidgets('fit width: even a diagonal drag or fling stays vertical', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 10));
      final x0 = h.viewport.transform.origin.dx;
      await _drag(
        tester,
        const Offset(100, 500),
        const Offset(30, -30),
        during: () => expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9)),
      );
      await tester.flingFrom(
        const Offset(100, 500),
        const Offset(120, -120),
        2500,
      );
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
    });

    testWidgets('zoomed in: a mostly vertical drag is locked to vertical', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      await _zoomToMiddle(h, 250);
      final x0 = h.viewport.transform.origin.dx;
      final y0 = h.viewport.transform.origin.dy;
      await _drag(
        tester,
        const Offset(150, 450),
        const Offset(14, -45),
        during: () => expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9)),
      );
      expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
      expect(h.viewport.transform.origin.dy, greaterThan(y0));
    });

    testWidgets('zoomed in: a mostly horizontal drag is locked to horizontal', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      await _zoomToMiddle(h, 250);
      final x0 = h.viewport.transform.origin.dx;
      final y0 = h.viewport.transform.origin.dy;
      await _drag(
        tester,
        const Offset(300, 300),
        const Offset(-45, 12),
        during: () => expect(h.viewport.transform.origin.dy, closeTo(y0, 1e-9)),
      );
      expect(h.viewport.transform.origin.dy, closeTo(y0, 1e-9));
      expect(h.viewport.transform.origin.dx, greaterThan(x0));
    });

    testWidgets('zoomed in: a clearly diagonal drag pans both ways', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      await _zoomToMiddle(h, 250);
      final o0 = h.viewport.transform.origin;
      final s = h.viewport.transform.scale;
      await _drag(tester, const Offset(300, 450), const Offset(-30, -30));
      final o = h.viewport.transform.origin;
      expect((o.dx - o0.dx) * s, closeTo(180, 2));
      expect((o.dy - o0.dy) * s, closeTo(180, 2));
    });

    testWidgets('zoomed in: the lock holds until the finger lifts', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      await _zoomToMiddle(h, 250);
      final x0 = h.viewport.transform.origin.dx;
      final g = await tester.startGesture(const Offset(200, 450));
      await tester.pump();
      for (var i = 0; i < 3; i++) {
        await g.moveBy(const Offset(0, -30));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Now sideways without lifting: still locked to vertical.
      for (var i = 0; i < 3; i++) {
        await g.moveBy(const Offset(-40, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
      }
      await g.up();
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
      // A new drag decides again: this one is horizontal.
      await _drag(tester, const Offset(300, 300), const Offset(-40, 0));
      expect(h.viewport.transform.origin.dx, greaterThan(x0));
    });

    testWidgets('zoomed in: a slanted fling glides along its axis only', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      await _zoomToMiddle(h, 250);
      final x0 = h.viewport.transform.origin.dx;
      final y0 = h.viewport.transform.origin.dy;
      await tester.flingFrom(
        const Offset(200, 450),
        const Offset(40, -150),
        2500,
      );
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
      expect(h.viewport.transform.origin.dy, greaterThan(y0));
    });

    testWidgets('directionalPanLock: false pans freely when zoomed, but still '
        'never sideways at fit width', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 4),
        options: const OfficeViewOptions(directionalPanLock: false),
      );
      final xFit = h.viewport.transform.origin.dx;
      await _drag(tester, const Offset(150, 500), const Offset(14, -45));
      expect(h.viewport.transform.origin.dx, closeTo(xFit, 1e-9));
      await _zoomToMiddle(h, 250);
      final x0 = h.viewport.transform.origin.dx;
      await _drag(tester, const Offset(150, 450), const Offset(14, -45));
      expect(h.viewport.transform.origin.dx, lessThan(x0));
    });

    testWidgets('a slanted two-finger trackpad scroll stays on its axis', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      await _zoomToMiddle(h, 250);
      final x0 = h.viewport.transform.origin.dx;
      final y0 = h.viewport.transform.origin.dy;
      final pad = TestPointer(7, PointerDeviceKind.trackpad);
      const at = Offset(200, 300);
      await tester.sendEventToBinding(pad.panZoomStart(at));
      await tester.pump();
      for (var i = 1; i <= 8; i++) {
        await tester.sendEventToBinding(
          pad.panZoomUpdate(at, pan: Offset(4.0 * i, -14.0 * i)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
      }
      await tester.sendEventToBinding(pad.panZoomEnd());
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin.dx, closeTo(x0, 1e-9));
      expect(h.viewport.transform.origin.dy, greaterThan(y0));
    });

    testWidgets('a pinch is never axis-locked', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      await _zoomToMiddle(h, 200);
      // A pinch whose centre also travels diagonally keeps the content under
      // the fingers.
      const c0 = Offset(200, 300);
      final doc = h.viewport.transform.viewportToDoc(c0);
      _ptr += 2;
      final a = await tester.startGesture(
        c0 - const Offset(30, 0),
        pointer: _ptr,
      );
      final b = await tester.startGesture(
        c0 + const Offset(30, 0),
        pointer: _ptr + 1,
      );
      await tester.pump();
      var c = c0;
      for (var i = 1; i <= 6; i++) {
        c = c0 + Offset(8.0 * i, 10.0 * i);
        final span = 30 + 8.0 * i;
        await a.moveTo(c - Offset(span, 0));
        await b.moveTo(c + Offset(span, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(
        (h.viewport.transform.docToViewport(doc) - c).distance,
        lessThan(2.5),
      );
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
    });
  });

  group('mouse wheel and trackpad', () {
    testWidgets('the wheel pans', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 6));
      final before = h.viewport.transform.origin.dy;
      await _wheel(tester, const Offset(200, 300), const Offset(0, 120));
      final moved =
          (h.viewport.transform.origin.dy - before) *
          h.viewport.transform.scale;
      expect(moved, closeTo(120, 1e-6));
      await _wheel(tester, const Offset(200, 300), const Offset(0, -120));
      expect(h.viewport.transform.origin.dy, closeTo(before, 1e-6));
    });

    testWidgets('Shift + wheel pans sideways when zoomed', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      h.controller.setZoom(ZoomLevel.percent(2 * h.controller.zoom.percent));
      await tester.pumpAndSettle();
      final before = h.viewport.transform.origin.dx;
      await _wheel(
        tester,
        const Offset(200, 300),
        const Offset(0, 60),
        hold: LogicalKeyboardKey.shiftLeft,
      );
      expect(h.viewport.transform.origin.dx, greaterThan(before));
    });

    testWidgets('Ctrl + wheel zooms at the cursor', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      const at = Offset(300, 200);
      final fit = h.viewport.transform.scale;
      final doc = h.viewport.transform.viewportToDoc(at);
      await _wheel(
        tester,
        at,
        const Offset(0, -240),
        hold: LogicalKeyboardKey.controlLeft,
      );
      final t = h.viewport.transform;
      expect(t.scale, greaterThan(fit * 1.5));
      expect((t.docToViewport(doc) - at).distance, lessThan(0.5));
      // Scrolling the other way zooms out again, clamped at the minimum.
      await _wheel(
        tester,
        at,
        const Offset(0, 2400),
        hold: LogicalKeyboardKey.controlLeft,
      );
      expect(h.viewport.transform.scale, closeTo(fit, 1e-9));
    });

    testWidgets('Cmd + wheel zooms as well', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      final fit = h.viewport.transform.scale;
      await _wheel(
        tester,
        const Offset(200, 300),
        const Offset(0, -240),
        hold: LogicalKeyboardKey.metaLeft,
      );
      expect(h.viewport.transform.scale, greaterThan(fit));
    });

    testWidgets('wheelEnabled: false ignores the wheel', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 6),
        options: const OfficeViewOptions(wheelEnabled: false),
      );
      final before = h.viewport.transform;
      await _wheel(tester, const Offset(200, 300), const Offset(0, 120));
      expect(h.viewport.transform, before);
    });

    testWidgets('paged: wheel scrolling settles on a part after a pause', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 4),
        options: const OfficeViewOptions(
          pagesScrollMode: OfficeScrollMode.pagedVertical,
        ),
      );
      await _wheel(tester, const Offset(200, 300), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 1);
      expect(
        partBounds(h, 1).top,
        closeTo(12 * h.viewport.transform.scale, 1.0),
      );
    });
  });

  group('keyboard', () {
    testWidgets('arrows scroll, PageDown/PageUp/Space page, Home/End jump', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 10));
      final s = h.viewport.transform.scale;
      final y0 = h.viewport.transform.origin.dy;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect((h.viewport.transform.origin.dy - y0) * s, closeTo(48, 1e-6));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin.dy, closeTo(y0, 1e-6));

      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect((h.viewport.transform.origin.dy - y0) * s, closeTo(540, 1e-6));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect((h.viewport.transform.origin.dy - y0) * s, closeTo(1080, 1e-6));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect((h.viewport.transform.origin.dy - y0) * s, closeTo(540, 1e-6));
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      final (_, hi) = h.viewport.originBounds(s);
      expect(h.viewport.transform.origin.dy, closeTo(hi.dy, 1e-6));
      expect(h.controller.currentPart, 9);
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin.dy, closeTo(0, 1e-6));
      expect(h.controller.currentPart, 0);
    });

    testWidgets('paged: PageDown, Space and arrows turn pages', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 4),
        options: const OfficeViewOptions(
          pagesScrollMode: OfficeScrollMode.pagedVertical,
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 2);
    });

    testWidgets('Ctrl +, - and 0 zoom in, out and fit the width', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 2));
      Future<void> chord(LogicalKeyboardKey k) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(k);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      // Fit width of a 612 pt page in 400 px is about 47%.
      await chord(LogicalKeyboardKey.equal);
      expect(h.controller.zoom.percent, closeTo(50, 1e-6));
      await chord(LogicalKeyboardKey.equal);
      expect(h.controller.zoom.percent, closeTo(75, 1e-6));
      await chord(LogicalKeyboardKey.numpadAdd);
      expect(h.controller.zoom.percent, closeTo(100, 1e-6));
      await chord(LogicalKeyboardKey.minus);
      expect(h.controller.zoom.percent, closeTo(75, 1e-6));
      await chord(LogicalKeyboardKey.digit0);
      expect(h.controller.zoom.fit, ZoomFit.width);
    });

    testWidgets('Ctrl+F, Ctrl+C and Ctrl+A call their hooks', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      var finds = 0;
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 2, partTexts: ['hello world', 'x']),
        onFind: () => finds++,
      );
      Future<void> chord(LogicalKeyboardKey k) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(k);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      await chord(LogicalKeyboardKey.keyF);
      expect(finds, 1);
      await chord(LogicalKeyboardKey.keyA);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(h.controller.selection, isNotNull);
      await chord(LogicalKeyboardKey.keyC);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(copied, ['hello world']);
    });

    testWidgets('keyboardEnabled: false ignores keys', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 10),
        options: const OfficeViewOptions(keyboardEnabled: false),
      );
      final before = h.viewport.transform;
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(h.viewport.transform, before);
    });
  });

  group('scrollbars', () {
    test('geometry: thumb length and position follow the content', () {
      expect(
        ScrollbarGeometry.of(viewExtent: 600, contentExtent: 600, scrolled: 0),
        isNull,
        reason: 'nothing to scroll',
      );
      final g = ScrollbarGeometry.of(
        viewExtent: 600,
        contentExtent: 2400,
        scrolled: 0,
      )!;
      expect(g.thumbLength, 150);
      expect(g.thumbStart, 0);
      expect(g.maxScroll, 1800);
      final end = ScrollbarGeometry.of(
        viewExtent: 600,
        contentExtent: 2400,
        scrolled: 1800,
      )!;
      expect(end.thumbStart, closeTo(450, 1e-9));
      final mid = ScrollbarGeometry.of(
        viewExtent: 600,
        contentExtent: 2400,
        scrolled: 900,
      )!;
      expect(mid.thumbStart, closeTo(225, 1e-9));
      // A huge document keeps a grabbable thumb.
      final tiny = ScrollbarGeometry.of(
        viewExtent: 600,
        contentExtent: 6e6,
        scrolled: 0,
      )!;
      expect(tiny.thumbLength, 36);
      expect(g.scrollPerThumbPixel, closeTo(1800 / 450, 1e-9));
    });

    testWidgets('dragging the thumb scrolls the document', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 10));
      final thumb = find.byKey(const ValueKey('office-scrollbar-v'));
      expect(thumb, findsOneWidget);
      final y0 = h.viewport.transform.origin.dy;
      final s = h.viewport.transform.scale;
      await tester.drag(thumb, const Offset(0, 60));
      await tester.pumpAndSettle();
      final moved = (h.viewport.transform.origin.dy - y0) * s;
      final geo = ScrollbarGeometry.of(
        viewExtent: 600,
        contentExtent: h.viewport.layout!.contentSize.height * s,
        scrolled: 0,
      )!;
      // drag() starts with a touch slop (the first ~20 px are not delivered).
      expect(moved, greaterThanOrEqualTo(40 * geo.scrollPerThumbPixel - 1e-6));
      expect(moved, lessThan(60.5 * geo.scrollPerThumbPixel));
      // The thumb moved with the content.
      final rect = tester.getRect(thumb);
      expect(rect.top, greaterThan(20));
      expect(h.controller.currentPart, greaterThan(0));
    });

    testWidgets('a horizontal thumb appears when zoomed in and drags', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      expect(find.byKey(const ValueKey('office-scrollbar-h')), findsNothing);
      h.controller.setZoom(ZoomLevel.percent(3 * h.controller.zoom.percent));
      await tester.pumpAndSettle();
      final thumb = find.byKey(const ValueKey('office-scrollbar-h'));
      expect(thumb, findsOneWidget);
      final x0 = h.viewport.transform.origin.dx;
      await tester.drag(thumb, const Offset(40, 0));
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin.dx, greaterThan(x0));
    });

    testWidgets('scrollbarsEnabled: false removes them', (tester) async {
      await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 10),
        options: const OfficeViewOptions(scrollbarsEnabled: false),
      );
      expect(find.byKey(const ValueKey('office-scrollbar-v')), findsNothing);
    });
  });

  group('reduced motion', () {
    testWidgets('double-tap zoom, navigation and flings take no frames', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 8),
        disableAnimations: true,
      );
      final fit = h.viewport.transform.scale;
      h.controller.setZoom(const ZoomLevel.percent(200));
      await tester.pump();
      expect(h.viewport.transform.scale, closeTo(200 / 100 * 96 / 72, 1e-9));
      h.controller.setZoom(ZoomLevel.fitWidth);
      await tester.pump();
      expect(
        h.viewport.transform.scale,
        closeTo(fit * 636 / 612 * 612 / 636, 1e-6),
      );
      // A fling does not coast.
      final before = h.viewport.transform.origin;
      await tester.flingFrom(
        const Offset(200, 500),
        const Offset(0, -150),
        3000,
      );
      await tester.pump();
      final after = h.viewport.transform.origin;
      await tester.pump(const Duration(seconds: 2));
      expect(h.viewport.transform.origin, after);
      expect(after.dy, greaterThan(before.dy));
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
}
