// P1 regression tests of the view, ported to the viewport: big-page corners
// and wide sheets are fully covered, a pinch clamped at the zoom limits does
// not re-request tiles, and failed tiles are retried then given up on.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

int _pointerBase = 10;

Future<void> _pinch(WidgetTester tester, {required bool out}) async {
  // Let any pending double-tap window expire between pinches.
  await tester.pump(const Duration(seconds: 1));
  _pointerBase += 2;
  final a = await tester.startGesture(
    Offset(out ? 180 : 60, 300),
    pointer: _pointerBase,
  );
  final b = await tester.startGesture(
    Offset(out ? 220 : 340, 300),
    pointer: _pointerBase + 1,
  );
  await tester.pump();
  await a.moveTo(Offset(out ? 60 : 190, 300));
  await b.moveTo(Offset(out ? 340 : 210, 300));
  await tester.pump();
  await a.up();
  await b.up();
  await tester.pumpAndSettle();
}

class _FlakyEngine extends OfficeEngine {
  _FlakyEngine({required this.failFirst});

  /// How many renderTile calls per request fail before one succeeds.
  final int failFirst;
  final Map<TileRequest, int> calls = {};

  @override
  String get id => 'flaky';
  @override
  Set<OfficeFormat> get formats => {OfficeFormat.pdf};
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async => _FlakyHandle(this);
}

class _FlakyHandle extends OfficeDocumentHandle {
  _FlakyHandle(this.engine);
  final _FlakyEngine engine;
  bool _closed = false;

  @override
  OfficeFormat get format => OfficeFormat.pdf;
  @override
  List<PartInfo> get parts => const [
    PartInfo(index: 0, kind: PartKind.page, size: Size(200, 200)),
  ];

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) async {
    final n = engine.calls.update(request, (v) => v + 1, ifAbsent: () => 1);
    if (n <= engine.failFirst) throw StateError('render failed');
    return PixelTile(pixels: Uint8List(4 * 4 * 4), width: 4, height: 4);
  }

  @override
  bool get isClosed => _closed;
  @override
  Future<void> close() async => _closed = true;
}

void main() {
  group('large pages paint every tile (P1-6)', () {
    // A0 at 500%: far more tiles than any fixed window could mount.
    const a0 = Size(2384, 3370);
    const corner = Rect.fromLTWH(2376, 3360, 8, 10);

    for (final parts in [1, 2]) {
      testWidgets('$parts-part pages: the bottom-right corner is rendered', (
        tester,
      ) async {
        final engine = FakeOfficeEngine(partCount: parts, partSize: a0);
        final h = await pumpView(tester, engine: engine);
        h.controller.setZoom(const ZoomLevel.percent(500));
        await tester.pumpAndSettle();
        engine.clearRequestLog();
        h.controller.reveal(0, corner);
        await tester.pumpAndSettle();
        await h.settle();
        final regions = engine.requestLog
            .where((r) => r.partIndex == 0)
            .map((r) => r.region);
        expect(
          regions.any((r) => r.contains(const Offset(2383, 3369))),
          isTrue,
          reason: 'the lower-right tile must be requested after scrolling',
        );
        // Everything visible is drawn from its exact tile, and the cache
        // stays small: only the visible window is mounted.
        expect(h.layer.debugUncoveredSlots, 0);
        expect(h.layer.debugExactSlots, h.layer.debugVisibleSlots);
        expect(h.layer.debugVisibleSlots, lessThan(40));
        expect(h.controller.renderCaches.tiles.length, lessThan(150));
      });
    }

    testWidgets('a wide sheet is covered to its far right end', (tester) async {
      const wide = Size(24000, 600);
      final engine = FakeOfficeEngine(
        partCount: 1,
        kind: PartKind.sheet,
        partSize: wide,
      );
      final h = await pumpView(tester, engine: engine, fileName: 'b.xlsx');
      h.controller.reveal(0, const Rect.fromLTWH(23990, 300, 8, 8));
      await tester.pumpAndSettle();
      await h.settle();
      expect(
        engine.requestLog.any(
          (r) => r.region.contains(const Offset(23999, 300)),
        ),
        isTrue,
      );
      expect(h.layer.debugUncoveredSlots, 0);
      expect(h.layer.debugExactSlots, h.layer.debugVisibleSlots);
      expect(h.layer.debugVisibleSlots, greaterThan(0));
    });
  });

  group('clamped pinch does not remount tiles (P1-8)', () {
    for (final multi in [false, true]) {
      testWidgets('pinch-in at the minimum zoom re-requests nothing '
          '(${multi ? 'multi' : 'single'}-part)', (tester) async {
        final engine = FakeOfficeEngine(partCount: multi ? 2 : 1);
        final h = await pumpView(tester, engine: engine);
        final fit = h.viewport.transform.scale;

        // Prove pinch gestures are recognised in this harness: a pinch-out
        // zooms in.
        await _pinch(tester, out: true);
        expect(h.viewport.transform.scale, greaterThan(fit * 1.5));
        await h.settle();

        // Back to the minimum (zoom out by a pinch beyond the limit).
        h.controller.setZoom(ZoomLevel.fitPage);
        await tester.pumpAndSettle();
        await h.settle();
        expect(h.viewport.transform.scale, closeTo(fit, 1e-9));
        engine.clearRequestLog();
        var notifications = 0;
        h.controller.addListener(() => notifications++);

        await _pinch(tester, out: false); // scale < 1, clamped at the minimum
        await h.settle();
        expect(notifications, greaterThan(0), reason: 'pinch was recognised');
        expect(h.viewport.transform.scale, closeTo(fit, 1e-9));
        expect(engine.requestLog, isEmpty);
        await tester.pump(const Duration(seconds: 1));
      });
    }
  });

  group('failed tile retry (P1-9)', () {
    testWidgets('a tile that fails once is retried and then paints', (
      tester,
    ) async {
      final engine = _FlakyEngine(failFirst: 1);
      final h = await pumpView(
        tester,
        engine: engine,
        fileName: 'a.pdf',
        settle: false,
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(engine.calls.values, everyElement(1));
      await tester.pump(const Duration(milliseconds: 400));
      await h.settle();
      expect(engine.calls.values, everyElement(2));
      expect(h.layer.debugExactSlots, h.layer.debugVisibleSlots);
      expect(h.controller.renderCaches.tiles.length, greaterThan(0));
    });

    testWidgets('a tile that keeps failing backs off, then gives up', (
      tester,
    ) async {
      final engine = _FlakyEngine(failFirst: 100);
      final h = await pumpView(tester, engine: engine, fileName: 'a.pdf');
      await tester.pump(const Duration(seconds: 5));
      await h.settle();
      // Three attempts per tile (the base image succeeds with failFirst 100
      // never: it fails the same way), then it is left alone.
      expect(engine.calls.values, everyElement(3));
      await tester.pump(const Duration(seconds: 20));
      expect(engine.calls.values, everyElement(3));
      expect(tester.takeException(), isNull);
    });
  });
}
