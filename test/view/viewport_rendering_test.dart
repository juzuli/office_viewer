// Rendering, caching and lifecycle behaviour of the document viewport:
// no white flash, no leaks, progressive parts, overlays, links, semantics,
// per-sheet transforms, resize and remount.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/overlays/highlight_layer.dart';
import 'package:office_viewer/src/view/tiles/tile_key.dart';
import 'package:office_viewer/src/view/tiles/tile_layer.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

void main() {
  group('no white flash', () {
    testWidgets('after a zoom commit nothing is uncovered once the base '
        'images are cached', (tester) async {
      final engine = FakeOfficeEngine(partCount: 3);
      final h = await pumpView(tester, engine: engine);
      expect(h.layer.debugUncoveredSlots, 0);
      expect(h.layer.debugExactSlots, h.layer.debugVisibleSlots);

      // Zoom in. Fake time only: no new tile can arrive (they need real
      // async), so every frame shows what was cached before.
      h.controller.setZoom(const ZoomLevel.percent(300));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          h.layer.debugUncoveredSlots,
          0,
          reason: 'frame $i of the zoom animation',
        );
      }
      // Past the 120 ms settle: the level of detail committed, new tiles are
      // wanted, but none has arrived yet.
      await tester.pump(const Duration(milliseconds: 200));
      expect(h.layer.debugVisibleSlots, greaterThan(0));
      expect(
        h.layer.debugExactSlots,
        lessThan(h.layer.debugVisibleSlots),
        reason: 'the sharp tiles are still on their way',
      );
      expect(h.layer.debugUncoveredSlots, 0, reason: 'no white flash');
    });

    testWidgets('scrolling to a nearby part is covered by its base image', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 5));
      // The base images of the parts around the viewport were prefetched.
      h.viewport.scrollBy(const Offset(0, 250), animate: true);
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(h.layer.debugUncoveredSlots, 0, reason: 'frame $i');
      }
    });

    testWidgets('the exact level takes over once its tiles arrive', (
      tester,
    ) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 1));
      h.controller.setZoom(const ZoomLevel.percent(300));
      await tester.pumpAndSettle();
      await h.settle();
      expect(h.layer.debugExactSlots, h.layer.debugVisibleSlots);
      expect(h.layer.debugUncoveredSlots, 0);
    });

    testWidgets('the visible set includes half a viewport of prefetch for '
        'every part kind', (tester) async {
      for (final kind in PartKind.values) {
        final engine = FakeOfficeEngine(
          partCount: 1,
          kind: kind,
          partSize: const Size(612, 6000),
        );
        final h = await pumpView(
          tester,
          engine: engine,
          fileName: kind == PartKind.sheet ? 'a.xlsx' : 'a.docx',
          options: const OfficeViewOptions(
            slidesScrollMode: OfficeScrollMode.singlePart,
          ),
        );
        final s = h.viewport.transform.scale;
        final visibleBottom = 600 / s;
        final tiles = engine.requestLog.where(
          (r) => r.region != Offset.zero & const Size(612, 6000),
        );
        final bottoms = tiles.map((r) => r.region.bottom);
        final maxBottom = bottoms.reduce((a, b) => a > b ? a : b);
        expect(
          maxBottom,
          greaterThan(visibleBottom + 0.4 * 600 / s),
          reason: '$kind: prefetch below the viewport',
        );
        expect(
          maxBottom,
          lessThan(visibleBottom + 0.5 * 600 / s + 2 * 512 / s + 700),
          reason: '$kind: but not much more than half a viewport',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  });

  group('image leaks', () {
    testWidgets('every ui.Image the viewer adopted is disposed with the '
        'controller', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 4));
      final caches = h.controller.renderCaches;
      final ledger = caches.ledger;
      // Churn: zooms, jumps and flings create and evict many tiles.
      h.controller.setZoom(const ZoomLevel.percent(300));
      await tester.pumpAndSettle();
      await h.settle();
      for (var i = 0; i < 4; i++) {
        h.controller.goToPart(i);
        await tester.pumpAndSettle();
        await h.settle(rounds: 2);
      }
      caches.setBudget(64 * 1024); // force evictions
      await h.settle(rounds: 3);
      expect(ledger.created, greaterThan(10));
      expect(ledger.created - ledger.disposed, ledger.live);
      expect(
        caches.tiles.length + caches.thumbnails.length,
        lessThanOrEqualTo(ledger.live + 0),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      h.controller.dispose();
      expect(ledger.live, 0);
      expect(ledger.created, ledger.disposed);
    });

    testWidgets('renders still in flight when the controller goes away are '
        'dropped and disposed', (tester) async {
      final engine = FakeOfficeEngine(
        partCount: 2,
        tileDelay: const Duration(milliseconds: 40),
      );
      final h = await pumpView(tester, engine: engine, settle: false);
      final caches = h.controller.renderCaches;
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpWidget(const SizedBox.shrink());
      h.controller.dispose();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      expect(caches.ledger.live, 0);
      expect(caches.ledger.created, caches.ledger.disposed);
      expect(caches.tiles.isClosed, isTrue);
    });

    testWidgets('a new document clears the caches (the tile key includes the '
        'document)', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 2));
      final caches = h.controller.renderCaches;
      final docId = caches.docId;
      expect(caches.tiles.length, greaterThan(0));
      await tester.runAsync(
        () => h.controller.load(const DocumentSource.file('b.docx')),
      );
      expect(caches.docId, docId + 1);
      await tester.pump();
      await h.settle();
      expect(caches.tiles.keys.every((k) => k.docId == caches.docId), isTrue);
      expect(
        caches.ledger.created - caches.ledger.disposed,
        caches.ledger.live,
      );
    });
  });

  group('memory pressure', () {
    testWidgets('pressure trims the cache; pausing drops everything off '
        'screen', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 6),
        options: const OfficeViewOptions(tileCacheBytes: 4 * 1024 * 1024),
      );
      final caches = h.controller.renderCaches;
      for (var i = 0; i < 6; i++) {
        h.controller.goToPart(i);
        await tester.pumpAndSettle();
        await h.settle(rounds: 2);
      }
      final before = caches.tiles.length;
      expect(before, greaterThan(3));
      tester.binding.handleMemoryPressure();
      expect(caches.tiles.usedBytes, lessThanOrEqualTo(2 * 1024 * 1024));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final pinned = caches.tiles.keys.where(caches.tiles.isPinned).length;
      expect(caches.tiles.length, pinned);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  });

  group('progressive parts', () {
    testWidgets('appended parts never move the existing ones and the ghost '
        'slot shows the placeholder', (tester) async {
      final engine = FakeOfficeEngine(partCount: 6, progressiveInitialParts: 2);
      final h = await pumpView(
        tester,
        engine: engine,
        placeholder: (context, index) => Text('pending $index'),
      );
      final handle = h.controller.handle! as FakeDocumentHandle;
      expect(h.viewport.parts.length, 2);
      final before = partBounds(h, 0);
      final layout = h.viewport.layout!;
      expect(layout.pendingRect, isNotNull);
      expect(find.byKey(const ValueKey('office-placeholder')), findsOneWidget);
      expect(find.text('pending 2'), findsOneWidget);

      handle.appendParts(2);
      await tester.pump();
      expect(h.viewport.parts.length, 4);
      expect(partBounds(h, 0), before, reason: 'nothing shifted');
      expect(h.viewport.layout!.pendingRect, isNotNull);

      handle.appendParts(2, isFinal: true);
      await tester.pump();
      expect(h.viewport.parts.length, 6);
      expect(partBounds(h, 0), before);
      expect(h.viewport.layout!.pendingRect, isNull);
      expect(find.byKey(const ValueKey('office-placeholder')), findsNothing);
    });

    testWidgets('a wider part keeps what is on screen where it is', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(
        partCount: 3,
        partSizes: const [Size(612, 792), Size(612, 792), Size(900, 792)],
        progressiveInitialParts: 2,
      );
      final h = await pumpView(
        tester,
        engine: engine,
        options: const OfficeViewOptions(minZoom: ZoomLevel.percent(10)),
      );
      h.controller.setZoom(const ZoomLevel.percent(150));
      await tester.pumpAndSettle();
      final before = partBounds(h, 0);
      (h.controller.handle! as FakeDocumentHandle).appendParts(
        1,
        isFinal: true,
      );
      await tester.pump();
      final after = partBounds(h, 0);
      expect((after.topLeft - before.topLeft).distance, lessThan(0.01));
    });

    testWidgets('goToPart beyond the paginated count waits for the part', (
      tester,
    ) async {
      final engine = FakeOfficeEngine(partCount: 6, progressiveInitialParts: 2);
      final h = await pumpView(tester, engine: engine);
      h.controller.goToPart(4);
      expect(h.controller.currentPart, 0);
      (h.controller.handle! as FakeDocumentHandle).appendParts(
        4,
        isFinal: true,
      );
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 4);
      expect(partBounds(h, 4).top, lessThan(40));
    });
  });

  group('overlays and builders', () {
    testWidgets('partOverlayBuilder follows each visible part', (tester) async {
      final seen = <int>{};
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 5),
        overlay: (context, part, scale) {
          seen.add(part.index);
          return Align(
            alignment: Alignment.topLeft,
            child: Text('overlay ${part.index}'),
          );
        },
      );
      expect(find.text('overlay 0'), findsOneWidget);
      final rect = tester.getRect(
        find.byKey(const ValueKey('office-overlay-0')),
      );
      expect(
        rect,
        partBounds(
          h,
          0,
        ).shift(tester.getTopLeft(find.byType(OfficeDocumentView))),
      );
      expect(seen, isNot(contains(4)));
      h.controller.goToPart(4);
      await tester.pumpAndSettle();
      expect(find.text('overlay 4'), findsOneWidget);
    });

    testWidgets('custom strings and background colour are used', (
      tester,
    ) async {
      final controller = OfficeDocumentController(
        registry: OfficeEngineRegistry(
          engines: [FakeOfficeEngine(requiredPassword: 'x')],
        ),
      );
      addTearDown(controller.dispose);
      tester.view.physicalSize = kViewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OfficeDocumentView(
              controller: controller,
              backgroundColor: const Color(0xFF123456),
              strings: const OfficeViewerStrings(
                passwordTitle: 'Mot de passe requis',
                open: 'Ouvrir',
                cancel: 'Annuler',
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => controller.load(const DocumentSource.file('a.docx')),
      );
      await tester.pump();
      expect(find.text('Mot de passe requis'), findsOneWidget);
      expect(find.text('Ouvrir'), findsOneWidget);
      expect(find.text('Annuler'), findsOneWidget);
      final box = tester.widget<ColoredBox>(
        find
            .descendant(
              of: find.byType(OfficeDocumentView),
              matching: find.byType(ColoredBox),
            )
            .first,
      );
      expect(box.color, const Color(0xFF123456));
    });
  });

  group('highlights', () {
    testWidgets('search hits are painted over the part', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 2, partTexts: ['hello world', 'x']),
      );
      await tester.runAsync(() => h.controller.search.start('world'));
      await tester.pumpAndSettle();
      final paint = tester.renderObject<RenderCustomPaint>(
        find.descendant(
          of: find.byType(HighlightLayer),
          matching: find.byType(CustomPaint),
        ),
      );
      final hit = h.controller.search.currentHit!;
      final rect = h.viewport.geometry!.partRectToViewport(0, hit.rects.first);
      expect(rect.width, greaterThan(0));
      expect(paint, paints..rect(rect: rect, color: const Color(0x99FF9100)));
    });
  });

  group('links', () {
    const target = Rect.fromLTWH(100, 100, 120, 20);

    Future<Offset> tapLink(ViewHarness h, WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      final p = h.viewport.geometry!.partToViewport(0, target.center);
      await tester.tapAt(
        p + tester.getTopLeft(find.byType(OfficeDocumentView)),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      return p;
    }

    PartLink link(LinkTarget t) =>
        PartLink(partIndex: 0, rects: const [target], target: t);

    testWidgets('an external link goes to onExternalLink', (tester) async {
      final opened = <Uri>[];
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 2,
          links: {
            0: [link(UriTarget(Uri.parse('https://example.com/x')))],
          },
        ),
        onExternalLink: opened.add,
      );
      await tapLink(h, tester);
      expect(opened, [Uri.parse('https://example.com/x')]);
    });

    testWidgets('javascript:, file: and data: links are blocked', (
      tester,
    ) async {
      for (final uri in [
        'javascript:alert(1)',
        'JavaScript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,hi',
      ]) {
        final opened = <Uri>[];
        final h = await pumpView(
          tester,
          engine: FakeOfficeEngine(
            partCount: 1,
            links: {
              0: [link(UriTarget(Uri.parse(uri)))],
            },
          ),
          onExternalLink: opened.add,
        );
        await tapLink(h, tester);
        expect(opened, isEmpty, reason: uri);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('an internal link navigates; onLinkTap can take over', (
      tester,
    ) async {
      final taken = <PartLink>[];
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 4,
          links: {
            0: [link(const PartTarget(3))],
          },
        ),
        onLinkTap: (l) {
          taken.add(l);
          return false;
        },
      );
      await tapLink(h, tester);
      expect(taken, hasLength(1));
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 3);
    });

    testWidgets('onLinkTap returning true suppresses the default', (
      tester,
    ) async {
      final opened = <Uri>[];
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 2,
          links: {
            0: [link(UriTarget(Uri.parse('https://example.com')))],
          },
        ),
        onExternalLink: opened.add,
        onLinkTap: (_) => true,
      );
      await tapLink(h, tester);
      expect(opened, isEmpty);
    });

    testWidgets('a tap that is not on a link calls onTap', (tester) async {
      var taps = 0;
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(partCount: 1),
        onTap: () => taps++,
      );
      await tester.tapAt(const Offset(30, 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      expect(taps, 1);
      expect(h.controller.status, isA<LoadReady>());
    });
  });

  group('per-sheet transforms, resize and remount', () {
    testWidgets('each sheet keeps its own zoom and position', (tester) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 2,
          kind: PartKind.sheet,
          partSize: const Size(2000, 3000),
        ),
        fileName: 'b.xlsx',
      );
      h.controller.setZoom(const ZoomLevel.percent(200));
      await tester.pumpAndSettle();
      h.viewport.jumpTo(
        h.viewport.transform.withOrigin(const Offset(120, 500)),
      );
      final first = h.viewport.transform;
      h.controller.goToPart(1);
      await tester.pumpAndSettle();
      expect(h.controller.currentPart, 1);
      expect(h.controller.zoom.percent, closeTo(100, 1e-6), reason: 'fresh');
      h.viewport.jumpTo(h.viewport.transform.withOrigin(const Offset(10, 20)));
      h.controller.goToPart(0);
      await tester.pumpAndSettle();
      expect(h.viewport.transform, first);
      expect(h.controller.zoom.percent, closeTo(200, 1e-6));
      h.controller.goToPart(1);
      await tester.pumpAndSettle();
      expect(h.viewport.transform.origin, const Offset(10, 20));
    });

    testWidgets('a resize re-fits in fit modes and keeps the anchor '
        'otherwise', (tester) async {
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      final fit = h.viewport.transform.scale;
      tester.view.physicalSize = const Size(600, 400);
      await tester.pump();
      await tester.pump();
      expect(h.viewport.transform.scale, closeTo(600 / 636, 1e-9));
      expect(h.viewport.transform.scale, greaterThan(fit));
      expect(h.controller.zoom.fit, ZoomFit.width);
      expect(
        h.controller.zoom.percent,
        closeTo(600 / 636 / (96 / 72) * 100, 1e-6),
      );

      // Zoomed in: the scale is kept, and the point at the centre stays.
      h.controller.setZoom(const ZoomLevel.percent(200));
      await tester.pumpAndSettle();
      final centreDoc = h.viewport.transform.viewportToDoc(
        const Offset(300, 200),
      );
      tester.view.physicalSize = const Size(400, 600);
      await tester.pump();
      await tester.pump();
      expect(h.controller.zoom.percent, closeTo(200, 1e-6));
      final now = h.viewport.transform.viewportToDoc(const Offset(200, 300));
      expect((now - centreDoc).distance, lessThan(1.0));
    });

    testWidgets('a remounted view restores part, zoom and position without '
        'rendering again', (tester) async {
      final engine = FakeOfficeEngine(partCount: 8);
      final h = await pumpView(tester, engine: engine);
      h.controller.setZoom(const ZoomLevel.percent(150));
      await tester.pumpAndSettle();
      h.controller.goToPart(4);
      await tester.pumpAndSettle();
      await h.settle();
      final controller = h.controller;
      final position = controller.viewState.position!;
      final percent = controller.zoom.percent;
      final cached = controller.renderCaches.tiles.length;
      final requests = engine.requestLog.length;

      await tester.pumpWidget(const SizedBox.shrink());
      expect(controller.zoom.percent, closeTo(percent, 1e-6));

      await pumpView(
        tester,
        controller: controller,
        engine: engine,
        load: false,
      );
      await tester.pump();
      await tester.pump();
      final v = tester.widget<TileLayer>(find.byType(TileLayer)).viewport;
      expect(controller.currentPart, 4);
      expect(controller.zoom.percent, closeTo(percent, 1e-6));
      expect(v.viewPosition!.dx, closeTo(position.dx, 0.5));
      expect(v.viewPosition!.dy, closeTo(position.dy, 0.5));
      expect(
        controller.renderCaches.tiles.length,
        greaterThanOrEqualTo(cached),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        engine.requestLog
            .skip(requests)
            .where((r) => r.priority == TilePriority.visible),
        isEmpty,
        reason: 'the surviving caches already hold everything on screen',
      );
    });
  });

  group('cache eviction by PartsUpdate', () {
    testWidgets('changed parts are evicted from the caches', (tester) async {
      final handle = _UpdatingHandle();
      final controller = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [_UpdatingEngine(handle)]),
      );
      addTearDown(controller.dispose);
      await tester.runAsync(
        () => controller.load(const DocumentSource.file('a.pdf')),
      );
      final caches = controller.renderCaches;
      await tester.runAsync(() async {
        for (final part in [0, 1]) {
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder)
              .drawRect(const Rect.fromLTWH(0, 0, 4, 4), ui.Paint());
          final pic = recorder.endRecording();
          final image = await pic.toImage(4, 4);
          pic.dispose();
          caches.tiles.put(
            TileKey(
              docId: caches.docId,
              part: part,
              revision: 0,
              level: 0,
              col: 0,
              row: 0,
            ),
            caches.ledger.adopt(image),
          );
        }
      });
      expect(caches.tiles.length, 2);
      handle.emit(
        PartsUpdate(parts: handle.parts, isFinal: true, changed: {1}),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(caches.tiles.keys.map((k) => k.part), [0]);
      expect(caches.ledger.live, 1);
    });
  });

  group('semantics', () {
    testWidgets('the root node describes the document and offers actions', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final h = await pumpView(tester, engine: FakeOfficeEngine(partCount: 3));
      final root = find.semantics.byLabel('Document, page 1 of 3');
      expect(root, findsOneWidget);
      final data = root.evaluate().single.getSemanticsData();
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(
        data.hasAction(SemanticsAction.decrease),
        isFalse,
        reason: 'already at the minimum zoom',
      );
      expect(data.value, '47%');
      tester.semantics.performAction(root, SemanticsAction.increase);
      await tester.pumpAndSettle();
      expect(h.controller.zoom.percent, greaterThan(47.3));
      h.controller.goToPart(1);
      await tester.pumpAndSettle();
      expect(find.semantics.byLabel('Document, page 2 of 3'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a screen reader gets one node per visible part and '
        'debounced announcements', (tester) async {
      final semantics = tester.ensureSemantics();
      final announcements = <String>[];
      tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (
            message,
          ) async {
            final data = (message as Map)['data'] as Map?;
            if (message['type'] == 'announce' && data != null) {
              announcements.add(data['message'] as String);
            }
            return null;
          });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockDecodedMessageHandler<dynamic>(
              SystemChannels.accessibility,
              null,
            ),
      );
      tester.view.physicalSize = kViewport;
      final controller = OfficeDocumentController(
        registry: OfficeEngineRegistry(
          engines: [FakeOfficeEngine(partCount: 6)],
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: kViewport,
            accessibleNavigation: true,
          ),
          child: MaterialApp(home: OfficeDocumentView(controller: controller)),
        ),
      );
      await tester.runAsync(
        () => controller.load(const DocumentSource.file('a.docx')),
      );
      await tester.pump();
      await tester.pump();
      expect(find.semantics.byLabel('Page 1'), findsOneWidget);
      controller.goToPart(1);
      await tester.pump(const Duration(milliseconds: 100));
      controller.goToPart(2);
      await tester.pump(const Duration(seconds: 2));
      expect(announcements, [
        'Document, page 3 of 6',
      ], reason: 'one debounced announcement for the final part');
      semantics.dispose();
    });
  });
}

class _UpdatingEngine extends OfficeEngine {
  _UpdatingEngine(this.handle);
  final _UpdatingHandle handle;
  @override
  String get id => 'updating';
  @override
  Set<OfficeFormat> get formats => {OfficeFormat.pdf};
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async => handle;
}

class _UpdatingHandle extends OfficeDocumentHandle {
  final _updates = StreamController<PartsUpdate>.broadcast();
  void emit(PartsUpdate u) => _updates.add(u);

  @override
  OfficeFormat get format => OfficeFormat.pdf;
  @override
  List<PartInfo> get parts => const [
    PartInfo(index: 0, kind: PartKind.page, size: Size(100, 100)),
    PartInfo(index: 1, kind: PartKind.page, size: Size(100, 100)),
  ];
  @override
  Stream<PartsUpdate> get partsUpdates => _updates.stream;
  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) => Completer<RenderedTile>().future;
  @override
  bool get isClosed => false;
  @override
  Future<void> close() async {}
}
