// P1 regression tests for OfficeDocumentView: large-page tile coverage,
// clamped pinch, and failed-tile retry.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

const _viewport = Size(400, 600);

Future<OfficeDocumentController> _pump(
  WidgetTester tester,
  OfficeEngine engine, {
  OfficeViewOptions options = const OfficeViewOptions(),
  String fileName = 'doc.pdf',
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
  return controller;
}

/// Jumps every inner (non-PageView) scrollable to its far end.
Future<void> _scrollToEnd(WidgetTester tester) async {
  for (final e in find.byType(Scrollable).evaluate()) {
    final state = (e as StatefulElement).state as ScrollableState;
    if (state.widget.controller is PageController) continue;
    final pos = state.position;
    pos.jumpTo(pos.maxScrollExtent);
  }
  await tester.pump();
  await tester.pump();
}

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
  await tester.pump();
  await tester.pump();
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
  tearDown(() => OfficeEngineRegistry.instance.clear());

  group('large non-culled pages paint every tile (P1-6)', () {
    // A0 at 5x: 10 x 14 tiles, far over the 24-tile cap.
    const a0 = Size(2384, 3370);
    const lastTile = Rect.fromLTWH(2304, 3328, 80, 42);

    testWidgets('single-part page: bottom-right tile is requested', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(partCount: 1, partSize: a0);
      final c = await _pump(tester, engine);
      c.setTileZoom(5);
      await tester.pump();
      await tester.pump();
      engine.clearRequestLog();
      await _scrollToEnd(tester);
      expect(
        engine.requestLog.map((r) => r.region),
        contains(lastTile),
        reason: 'lower-right tile must be requested after scrolling there',
      );
      // And the mounted set stays bounded.
      expect(find.byType(RawImage).evaluate().length, lessThanOrEqualTo(24));
    });

    testWidgets('multi-part pages: bottom-right tile is requested', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(partCount: 2, partSize: a0);
      final c = await _pump(tester, engine);
      c.setTileZoom(5);
      await tester.pump();
      await tester.pump();
      engine.clearRequestLog();
      await _scrollToEnd(tester);
      expect(
        engine.requestLog.where((r) => r.partIndex == 0).map((r) => r.region),
        contains(lastTile),
      );
      expect(find.byType(RawImage).evaluate().length, lessThanOrEqualTo(24));
    });
  });

  group('clamped pinch does not remount tiles (P1-8)', () {
    for (final multi in [false, true]) {
      testWidgets('pinch-in at min zoom re-requests nothing '
          '(${multi ? 'multi' : 'single'}-part)', (tester) async {
        final engine = FakeOfficeEngine(
          partCount: multi ? 2 : 1,
          partSize: const Size(612, 792),
        );
        final c = await _pump(tester, engine);

        // Prove pinch gestures are recognised in this harness: a pinch-out
        // commits a new zoom.
        await _pinch(tester, out: true);
        expect(c.tileZoom, greaterThan(1.0));

        // Back to min zoom (nothing scrolls there, so a pinch is not stolen).
        c.setTileZoom(1.0);
        await tester.pump();
        await tester.pump();
        engine.clearRequestLog();
        var notifications = 0;
        c.addListener(() => notifications++);

        await _pinch(tester, out: false); // scale < 1, clamped at minZoom
        expect(notifications, greaterThan(0), reason: 'pinch was recognised');
        expect(c.tileZoom, 1.0);
        expect(c.isZoomGestureActive, isFalse);
        expect(engine.requestLog, isEmpty);
        // Let the double-tap timers from the synthetic taps expire.
        await tester.pump(const Duration(seconds: 1));
      });
    }
  });

  group('failed tile retry (P1-9)', () {
    testWidgets('a tile that fails once is retried and then paints', (
      tester,
    ) async {
      final engine = _FlakyEngine(failFirst: 1);
      await _pump(tester, engine);
      expect(engine.calls.values, everyElement(1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(engine.calls.values, everyElement(2));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      await tester.pump();
      final raw = tester.widget<RawImage>(find.byType(RawImage));
      expect(raw.image, isNotNull);
    });

    testWidgets('a tile that keeps failing is retried once, then gives up', (
      tester,
    ) async {
      final engine = _FlakyEngine(failFirst: 100);
      await _pump(tester, engine);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 5));
      expect(engine.calls.values, everyElement(2));
      expect(tester.takeException(), isNull);
    });
  });
}
