// Observing and replaying the reader's view: viewStateListenable with its
// change source, applyViewState, search.goToHit and the JSON helpers. The
// mirror test drives one view and shows its states in a second one of
// another size, the way a host would across devices.

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/tiles/tile_layer.dart';
import 'package:office_viewer/testing.dart';

import '../view/view_harness.dart';

/// Every view state the controller reports, with its source.
class _Log {
  _Log(this.c) {
    c.viewStateListenable.addListener(_on);
  }

  final OfficeDocumentController c;
  final entries = <(OfficeViewState, OfficeViewChangeSource)>[];

  void _on() => entries.add((c.viewStateListenable.value, c.viewChangeSource));

  Set<OfficeViewChangeSource> get sources => {for (final e in entries) e.$2};

  void clear() => entries.clear();
}

void _close(OfficeViewState a, OfficeViewState b, {double tol = 0.5}) {
  expect(a.part, b.part);
  // A percentage read back from the scale carries float noise.
  final za = a.zoom;
  final zb = b.zoom;
  if (za is ZoomPercent && zb is ZoomPercent) {
    expect(za.percent, closeTo(zb.percent, 1e-6));
  } else {
    expect(za, zb);
  }
  expect(a.position, isNotNull);
  expect(b.position, isNotNull);
  expect((a.position! - b.position!).distance, lessThan(tol));
}

void main() {
  group('viewStateListenable reports every move with its source', () {
    testWidgets('a drag reports part-point positions every frame, as user', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 5));
      final log = _Log(h.controller);
      final g = await tester.startGesture(const Offset(200, 500));
      for (var i = 0; i < 6; i++) {
        await g.moveBy(const Offset(0, -40));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(log.entries.length, greaterThanOrEqualTo(5));
      expect(log.sources, {OfficeViewChangeSource.user});
      final ys = [for (final e in log.entries) e.$1.position!.dy];
      for (var i = 1; i < ys.length; i++) {
        expect(ys[i], greaterThan(ys[i - 1]));
      }
      // The listenable value is the controller's view state.
      expect(h.controller.viewStateListenable.value, h.controller.viewState);
      await g.up();
      await tester.pumpAndSettle();
    });

    testWidgets('the fling after a drag keeps reporting user', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 8));
      final log = _Log(h.controller);
      await tester.flingFrom(
        const Offset(200, 500),
        const Offset(0, -150),
        2000,
      );
      final dragged = log.entries.length;
      await tester.pumpAndSettle();
      expect(log.entries.length, greaterThan(dragged + 3), reason: 'glide');
      expect(log.sources, {OfficeViewChangeSource.user});
      expect(h.controller.viewState.part, greaterThan(0));
    });

    testWidgets('a pinch reports percent zoom every frame, as user', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      final log = _Log(h.controller);
      final a = await tester.startGesture(const Offset(180, 300), pointer: 7);
      final b = await tester.startGesture(const Offset(220, 300), pointer: 8);
      await tester.pump();
      for (var i = 1; i <= 5; i++) {
        await a.moveTo(Offset(180 - 10.0 * i, 300));
        await b.moveTo(Offset(220 + 10.0 * i, 300));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final zooms = [for (final e in log.entries) e.$1.zoom];
      expect(zooms.whereType<ZoomPercent>().length, greaterThanOrEqualTo(4));
      expect(log.sources, {OfficeViewChangeSource.user});
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
    });

    testWidgets('wheel, keyboard and double tap report user', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 5));
      final log = _Log(h.controller);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(const Offset(200, 300)));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
      await tester.pumpAndSettle();
      expect(log.sources, {OfficeViewChangeSource.user}, reason: 'wheel');
      log.clear();
      // Zooming by keyboard goes through the controller, still the user's.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(log.entries, isNotEmpty);
      expect(log.sources, {OfficeViewChangeSource.user}, reason: 'keyboard');
      log.clear();
      await tester.tap(find.byType(TileLayer));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byType(TileLayer));
      await tester.pumpAndSettle();
      expect(log.entries, isNotEmpty);
      expect(log.sources, {OfficeViewChangeSource.user}, reason: 'double tap');
    });

    testWidgets('controller calls report api, opening reports layout', (
      tester,
    ) async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(
          engines: [FakeOfficeEngine(partCount: 5)],
        ),
      );
      final log = _Log(c);
      await pumpView(tester, controller: c);
      expect(log.entries, isNotEmpty);
      expect(log.sources, {OfficeViewChangeSource.layout});
      log.clear();
      c.goToPart(3);
      await tester.pumpAndSettle();
      c.setZoom(const ZoomLevel.percent(150));
      await tester.pumpAndSettle();
      c.reveal(1, const Rect.fromLTWH(10, 400, 50, 20));
      await tester.pumpAndSettle();
      expect(log.entries, isNotEmpty);
      expect(log.sources, {OfficeViewChangeSource.api});
      expect(c.viewState.zoom, const ZoomLevel.percent(150));
    });

    testWidgets('scrolling does not notify the controller on every frame', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 5));
      var notified = 0;
      h.controller.addListener(() => notified++);
      final log = _Log(h.controller);
      final g = await tester.startGesture(const Offset(200, 500));
      for (var i = 0; i < 8; i++) {
        await g.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await tester.pump();
      expect(log.entries.length, greaterThanOrEqualTo(4));
      expect(notified, lessThan(3), reason: 'no part change, no zoom change');
      await tester.pumpAndSettle();
    });
  });

  group('applyViewState', () {
    testWidgets('jumps to part, zoom and position at once, as applied', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 5));
      final log = _Log(h.controller);
      const target = OfficeViewState(
        part: 3,
        zoom: ZoomLevel.percent(150),
        position: Offset(40, 120),
      );
      h.controller.applyViewState(target);
      await tester.pump();
      _close(h.controller.viewState, target);
      expect(h.controller.currentPart, 3);
      expect(h.controller.zoom.percent, closeTo(150, 1e-6));
      expect(log.sources, {OfficeViewChangeSource.applied});
      expect(log.entries.length, 1, reason: 'one jump, one report');
    });

    testWidgets('animates over a duration, every frame reported as applied', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 5));
      final log = _Log(h.controller);
      const target = OfficeViewState(
        part: 2,
        zoom: ZoomLevel.percent(120),
        position: Offset(0, 200),
      );
      h.controller.applyViewState(
        target,
        duration: const Duration(milliseconds: 100),
      );
      for (var i = 0; i < 9; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      _close(h.controller.viewState, target);
      expect(log.entries.length, greaterThan(2));
      expect(log.sources, {OfficeViewChangeSource.applied});
    });

    testWidgets('fit levels fit this viewport; positions stay in part points', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 5));
      const target = OfficeViewState(
        part: 1,
        zoom: ZoomLevel.fitWidth,
        position: Offset(-12, 300),
      );
      h.controller.applyViewState(target);
      await tester.pump();
      expect(h.controller.viewState.zoom, ZoomLevel.fitWidth);
      expect(h.controller.viewState.part, 1);
      expect(h.controller.viewState.position!.dy, closeTo(300, 0.5));
    });

    testWidgets('while loading, the view opens at the state', (tester) async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(
          engines: [
            FakeOfficeEngine(
              partCount: 5,
              openDelay: const Duration(milliseconds: 30),
            ),
          ],
        ),
      );
      await pumpView(tester, controller: c, load: false);
      late Future<void> loading;
      await tester.runAsync(() async {
        loading = c.load(const DocumentSource.file('a.docx'));
      });
      const target = OfficeViewState(
        part: 2,
        zoom: ZoomLevel.percent(125),
        position: Offset(10, 50),
      );
      c.applyViewState(target);
      await tester.runAsync(() => loading);
      await tester.pump();
      await tester.pump();
      _close(c.viewState, target);
    });

    testWidgets('open but not shown yet: the view starts at the state', (
      tester,
    ) async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(
          engines: [FakeOfficeEngine(partCount: 5)],
        ),
      );
      await tester.runAsync(() => c.load(const DocumentSource.file('a.docx')));
      const target = OfficeViewState(
        part: 4,
        zoom: ZoomLevel.percent(110),
        position: Offset(0, 80),
      );
      c.applyViewState(target);
      await pumpView(tester, controller: c, load: false);
      await tester.pump();
      _close(c.viewState, target);
    });

    testWidgets('sheets: switches to the sheet and its position', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 3,
          kind: PartKind.sheet,
          partSize: const Size(3000, 4000),
        ),
        fileName: 'b.xlsx',
      );
      const target = OfficeViewState(
        part: 2,
        zoom: ZoomLevel.percent(100),
        position: Offset(500, 900),
      );
      h.controller.applyViewState(target);
      await tester.pump();
      _close(h.controller.viewState, target);
      expect(h.controller.currentPart, 2);
    });
  });

  testWidgets('mirror: two views of different sizes follow each other, '
      'without echo', (tester) async {
    OfficeDocumentController make() {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(
          engines: [FakeOfficeEngine(partCount: 6)],
        ),
      );
      addTearDown(c.dispose);
      return c;
    }

    final a = make();
    final b = make();
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 400,
              height: 600,
              child: OfficeDocumentView(controller: a),
            ),
            SizedBox(
              width: 300,
              height: 450,
              child: OfficeDocumentView(controller: b),
            ),
          ],
        ),
      ),
    );
    await tester.runAsync(() async {
      await a.load(const DocumentSource.file('a.docx'));
      await b.load(const DocumentSource.file('a.docx'));
    });
    await tester.pumpAndSettle();

    // Each side sends its own moves (as JSON, like a socket would) and
    // applies the other's; applied moves are never sent back.
    var sentByA = 0;
    var sentByB = 0;
    void link(
      OfficeDocumentController from,
      OfficeDocumentController to,
      void Function() count,
    ) {
      from.viewStateListenable.addListener(() {
        final source = from.viewChangeSource;
        if (source != OfficeViewChangeSource.user &&
            source != OfficeViewChangeSource.api) {
          return;
        }
        count();
        final wire = jsonEncode(from.viewStateListenable.value.toJson());
        to.applyViewState(
          OfficeViewState.fromJson(jsonDecode(wire) as Map<String, Object?>),
        );
      });
    }

    link(a, b, () => sentByA++);
    link(b, a, () => sentByB++);

    // A scrolls: B follows, nothing comes back.
    final g = await tester.startGesture(const Offset(200, 500));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(sentByA, greaterThan(5));
    expect(sentByB, 0, reason: 'B only applied');
    _close(b.viewState, a.viewState);

    // A zooms by API: B matches the percentage.
    a.setZoom(const ZoomLevel.percent(175));
    await tester.pumpAndSettle();
    expect(b.zoom.percent, closeTo(a.zoom.percent, 1e-6));
    _close(b.viewState, a.viewState);
    expect(sentByB, 0);

    // Now B leads: A follows.
    final before = sentByA;
    final gb = await tester.startGesture(const Offset(550, 300));
    for (var i = 0; i < 4; i++) {
      await gb.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gb.up();
    await tester.pumpAndSettle();
    expect(sentByB, greaterThan(3));
    expect(sentByA, before, reason: 'A only applied');
    _close(a.viewState, b.viewState);
  });

  group('search and selection replay', () {
    test('goToHit makes a hit current and reveals its part', () async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(
          engines: [
            FakeOfficeEngine(partCount: 3, partTexts: ['x y', 'x', 'y x']),
          ],
        ),
      );
      addTearDown(c.dispose);
      await c.load(const DocumentSource.file('a.pdf'));
      await c.search.start('x');
      expect(c.search.hitCount, 3);
      c.search.goToHit(2);
      expect(c.search.currentIndex, 2);
      expect(c.currentPart, 2);
      c.search.goToHit(0);
      expect(c.search.currentIndex, 0);
      c.search.goToHit(7); // out of range: ignored
      expect(c.search.currentIndex, 0);
    });

    test('selection and query survive JSON', () {
      const sel = DocumentTextSelection(
        base: DocumentTextPosition(1, 4),
        extent: DocumentTextPosition(3, 9),
      );
      final back = DocumentTextSelection.fromJson(
        jsonDecode(jsonEncode(sel.toJson())),
      );
      expect(back, sel);
      expect(DocumentTextSelection.fromJson({'base': 1}), isNull);
      expect(DocumentTextPosition.fromJson({'part': -1, 'offset': 0}), isNull);

      const q = SearchQuery(
        'Total',
        caseSensitive: true,
        wholeWord: true,
        parts: {2, 0},
      );
      expect(SearchQuery.fromJson(jsonDecode(jsonEncode(q.toJson()))), q);
      expect(
        SearchQuery.fromJson(
          jsonDecode(jsonEncode(const SearchQuery('a').toJson())),
        ),
        const SearchQuery('a'),
      );
      expect(SearchQuery.fromJson({'text': 3}), isNull);
    });

    test('view state survives JSON', () {
      const s = OfficeViewState(
        part: 2,
        zoom: ZoomLevel.percent(130),
        position: Offset(-4.5, 123.25),
      );
      expect(
        OfficeViewState.fromJson(
          jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>,
        ),
        s,
      );
    });
  });
}
