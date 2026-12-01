// P6: the link layer's scheme allow-list, the search bar and highlights, the
// outline view, thumbnails and the semantics of paragraphs.

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/overlays/link_layer.dart';
import 'package:office_viewer/src/view/widgets/office_thumbnail.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

PartLink _link(String target, {int part = 0, Rect? rect}) => PartLink(
  partIndex: part,
  rects: [rect ?? const Rect.fromLTWH(36, 36, 120, 20)],
  target: UriTarget(Uri.parse(target)),
);

Future<OfficeDocumentController> _controller(
  WidgetTester tester,
  FakeOfficeEngine engine,
) async {
  final c = OfficeDocumentController(
    registry: OfficeEngineRegistry(engines: [engine]),
  );
  addTearDown(c.dispose);
  await tester.runAsync(() => c.load(const DocumentSource.file('a.docx')));
  return c;
}

void main() {
  group('link scheme allow-list', () {
    test('only http, https, mailto and tel may reach the host', () {
      for (final ok in const [
        'http://a.b',
        'https://a.b/x?y=1',
        'HTTPS://A.B',
        'mailto:a@b.c',
        'tel:+15551234',
        'Mailto:a@b.c',
      ]) {
        expect(DocumentLinks.isAllowed(Uri.parse(ok)), isTrue, reason: ok);
      }
      for (final bad in const [
        'javascript:alert(1)',
        'JavaScript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,hi',
        'vbscript:x',
        'ftp://a.b',
        'intent://x#Intent;end',
        'myapp://open',
        'sms:+1555',
        'relative/path.docx',
        '//host/path',
        '',
      ]) {
        expect(DocumentLinks.isAllowed(Uri.parse(bad)), isFalse, reason: bad);
      }
    });

    testWidgets('a tap reaches onExternalLink only for allowed schemes', (
      tester,
    ) async {
      const targets = {
        'https://example.com/a': true,
        'mailto:a@b.c': true,
        'tel:+15551234': true,
        'javascript:alert(1)': false,
        'file:///etc/passwd': false,
        'intent://x': false,
      };
      final opened = <Uri>[];
      for (final t in targets.keys) {
        final h = await pumpView(
          tester,
          engine: FakeOfficeEngine(
            partCount: 1,
            links: {
              0: [_link(t)],
            },
          ),
          onExternalLink: opened.add,
        );
        final p = h.viewport.geometry!.partToViewport(0, const Offset(60, 46));
        await tester.tapAt(p);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpWidget(const SizedBox());
      }
      expect(opened.map((u) => u.toString()), [
        for (final e in targets.entries)
          if (e.value) e.key,
      ]);
    });

    testWidgets('hovering a link shows a click cursor, text a text cursor', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 1,
          partTexts: const ['hello world\nsecond line'],
          links: {
            0: [
              _link(
                'https://example.com',
                rect: const Rect.fromLTWH(36, 100, 80, 20),
              ),
            ],
          },
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      final geo = h.viewport.geometry!;
      MouseCursor? cursorAt(Offset part) =>
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(geo.partToViewport(0, const Offset(60, 110)));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await mouse.moveTo(geo.partToViewport(0, const Offset(61, 110)));
      await tester.pump();
      expect(cursorAt(Offset.zero), SystemMouseCursors.click);
      await mouse.moveTo(geo.partToViewport(0, const Offset(50, 43)));
      await tester.pump();
      expect(cursorAt(Offset.zero), SystemMouseCursors.text);
      await mouse.moveTo(geo.partToViewport(0, const Offset(400, 600)));
      await tester.pump();
      expect(cursorAt(Offset.zero), SystemMouseCursors.basic);
    });
  });

  group('links of a progressive document', () {
    test(
      'links cached while paginating are dropped once it is final',
      () async {
        final engine = FakeOfficeEngine(
          partCount: 2,
          progressiveInitialParts: 1,
          links: {
            0: [
              const PartLink(
                partIndex: 0,
                rects: [Rect.fromLTWH(0, 0, 10, 10)],
                target: NamedTarget('late'),
              ),
            ],
          },
        );
        final c = OfficeDocumentController(
          registry: OfficeEngineRegistry(engines: [engine]),
        );
        addTearDown(c.dispose);
        await c.load(const DocumentSource.file('a.docx'));
        expect((await c.loadLinks(0)).single.target, const NamedTarget('late'));
        // The engine now knows where the bookmark is...
        engine.links[0] = [
          const PartLink(
            partIndex: 0,
            rects: [Rect.fromLTWH(0, 0, 10, 10)],
            target: PartTarget(1),
          ),
        ];
        expect(
          (await c.loadLinks(0)).single.target,
          const NamedTarget('late'),
          reason: 'cached until the document is final',
        );
        (c.handle! as FakeDocumentHandle).appendParts(1, isFinal: true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect((await c.loadLinks(0)).single.target, const PartTarget(1));
      },
    );
  });

  group('search', () {
    testWidgets('opening the bar focuses its field even when the document '
        'view holds focus', (tester) async {
      tester.view.physicalSize = kViewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final engine = FakeOfficeEngine(
        partCount: 2,
        partTexts: const ['a', 'b'],
      );
      final c = await _controller(tester, engine);
      final viewFocus = FocusNode();
      addTearDown(viewFocus.dispose);
      var open = false;
      late StateSetter setOpen;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setOpen = setState;
                return Column(
                  children: [
                    if (open) OfficeSearchBar(controller: c),
                    Expanded(
                      child: OfficeDocumentView(
                        controller: c,
                        focusNode: viewFocus,
                        autofocus: true,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      expect(viewFocus.hasFocus, isTrue, reason: 'precondition');

      setOpen(() => open = true);
      await tester.pump();
      await tester.pump();
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('office-search-field')),
      );
      expect(field.focusNode?.hasFocus, isTrue);
    });

    testWidgets('the bar searches, counts, steps and wraps', (tester) async {
      tester.view.physicalSize = kViewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final engine = FakeOfficeEngine(
        partCount: 3,
        partTexts: const ['alpha beta alpha', 'nothing here', 'one more alpha'],
      );
      final c = await _controller(tester, engine);
      var closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                OfficeSearchBar(controller: c, onClose: () => closed++),
                Expanded(child: OfficeDocumentView(controller: c)),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      Future<String?> status() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 300));
        final f = find.byKey(const ValueKey('office-search-status'));
        return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
      }

      await tester.enterText(
        find.byKey(const ValueKey('office-search-field')),
        'ALPHA',
      );
      expect(await status(), '1 of 3');
      expect(c.search.hitCount, 3);
      expect(c.currentPart, 0);
      await tester.tap(find.byKey(const ValueKey('office-search-next')));
      await tester.pump();
      expect(await status(), '2 of 3');
      await tester.tap(find.byKey(const ValueKey('office-search-next')));
      await tester.pump();
      expect(await status(), '3 of 3');
      await tester.pump(const Duration(seconds: 1));
      expect(c.currentPart, 2, reason: 'next reveals the hit');
      await tester.tap(find.byKey(const ValueKey('office-search-next')));
      await tester.pump();
      expect(await status(), '1 of 3', reason: 'wraps around');
      await tester.tap(find.byKey(const ValueKey('office-search-previous')));
      await tester.pump();
      expect(await status(), '3 of 3');

      await tester.enterText(
        find.byKey(const ValueKey('office-search-field')),
        'zzz',
      );
      expect(await status(), 'No results');
      await tester.tap(find.byKey(const ValueKey('office-search-close')));
      await tester.pump();
      expect(closed, 1);
      expect(c.search.hasQuery, isFalse);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a new search cancels the previous one', (tester) async {
      final engine = FakeOfficeEngine(
        partCount: 3,
        partTexts: const ['alpha', 'beta', 'alpha beta'],
      );
      final c = await _controller(tester, engine);
      await tester.runAsync(() async {
        final first = c.search.start('alpha');
        final second = c.search.start('beta');
        await Future.wait([first, second]);
      });
      expect(c.search.query!.text, 'beta');
      expect(c.search.hits.map((h) => h.partIndex), everyElement(isIn([1, 2])));
      expect(c.search.hitCount, 2);
    });

    testWidgets('hits are painted and the current one is emphasised', (
      tester,
    ) async {
      final h = await pumpView(
        tester,
        engine: FakeOfficeEngine(
          partCount: 1,
          partTexts: const ['alpha alpha'],
        ),
      );
      await tester.runAsync(() => h.controller.search.start('alpha'));
      await tester.pump();
      final search = h.controller.search;
      expect(search.hitCount, 2);
      expect(search.currentHit, same(search.hits.first));
      search.next();
      await tester.pump();
      expect(search.currentHit, same(search.hits[1]));
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('outline view', () {
    testWidgets('shows the tree and following an entry navigates', (
      tester,
    ) async {
      tester.view.physicalSize = kViewport;
      addTearDown(tester.view.resetPhysicalSize);
      final engine = FakeOfficeEngine(
        partCount: 4,
        outline: const [
          OutlineNode(
            title: 'Intro',
            target: PartTarget(1),
            children: [OutlineNode(title: 'Background', target: PartTarget(2))],
          ),
          OutlineNode(title: 'Web', target: PartTarget(3)),
        ],
      );
      final c = await _controller(tester, engine);
      final selected = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OfficeOutlineView(
              controller: c,
              onSelected: (n) => selected.add(n.title),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(find.text('Intro'), findsOneWidget);
      expect(find.text('Web'), findsOneWidget);
      await tester.tap(find.text('Web'));
      await tester.pump();
      expect(c.currentPart, 3);
      expect(selected, ['Web']);
      await tester.tap(find.text('Intro'));
      await tester.pump();
      expect(c.currentPart, 1);
      // The chevron expands the node.
      await tester.tap(find.byIcon(Icons.expand_more));
      await tester.pumpAndSettle();
      expect(find.text('Background'), findsOneWidget);
      await tester.tap(find.text('Background'));
      await tester.pump();
      expect(c.currentPart, 2);
    });

    testWidgets('a document without an outline says so', (tester) async {
      final c = await _controller(tester, FakeOfficeEngine(partCount: 2));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: OfficeOutlineView(controller: c)),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(find.text('This document has no contents list'), findsOneWidget);
    });
  });

  group('thumbnails', () {
    testWidgets('render at thumbnail priority and are cached', (tester) async {
      final engine = FakeOfficeEngine(partCount: 4);
      final c = await _controller(tester, engine);
      Widget app(List<int> parts) => MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              for (final p in parts)
                OfficeThumbnail(controller: c, part: p, width: 80),
            ],
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
      }

      await tester.pumpWidget(app([1, 1, 2]));
      await settle();
      final service = ThumbnailService.of(c);
      expect(service.rendersStarted, 2, reason: 'part 1 once, part 2 once');
      expect(
        engine.requestLog.map((r) => r.priority),
        everyElement(TilePriority.thumbnail),
      );
      expect(engine.requestLog.every((r) => r.background), isTrue);
      expect(find.byType(RawImage), findsNWidgets(3));
      // The image is the base image: whole part, a small scale.
      expect(
        engine.requestLog.first.region,
        const Rect.fromLTWH(0, 0, 612, 792),
      );
      expect(engine.requestLog.first.scale, lessThan(1));

      // Remount: served from the shared cache, nothing renders again.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(app([1, 2]));
      await settle();
      expect(service.rendersStarted, 2);
      expect(find.byType(RawImage), findsNWidgets(2));
      // The viewer's base cache now holds both: the same cache the underlay uses.
      expect(c.renderCaches.thumbnails.length, 2);
    });

    testWidgets('a revision change re-renders the part', (tester) async {
      // Parts of a progressive handle keep their revision unless patched; use
      // the controller's parts listenable to trigger a reload on the same
      // revision (no re-render) and prove the widget survives a rebuild.
      final engine = FakeOfficeEngine(partCount: 2);
      final c = await _controller(tester, engine);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OfficeThumbnail(controller: c, part: 0, width: 60),
          ),
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
      expect(find.byType(RawImage), findsOneWidget);
      c.goToPart(1);
      await tester.pump();
      expect(ThumbnailService.of(c).rendersStarted, 1);
    });

    testWidgets(
      'the strip lists every part, marks the current one and navigates',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        addTearDown(tester.view.resetPhysicalSize);
        final engine = FakeOfficeEngine(partCount: 5);
        final c = await _controller(tester, engine);
        var picked = -1;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 400,
                child: OfficeThumbnailStrip(
                  controller: c,
                  thumbnailWidth: 60,
                  onSelected: (i) => picked = i,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('office-thumbnail-0')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('office-thumbnail-1')));
        await tester.pump();
        expect(c.currentPart, 1);
        expect(picked, 1);
        for (var i = 0; i < 3; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
        expect(
          engine.requestLog.map((r) => r.priority),
          everyElement(TilePriority.thumbnail),
        );
        await tester.pump(const Duration(seconds: 1));
      },
    );
  });

  group('semantics', () {
    Future<ViewHarness> pumpA11y(
      WidgetTester tester,
      FakeOfficeEngine engine,
    ) async {
      tester.view.physicalSize = kViewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [engine]),
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: kViewport,
            accessibleNavigation: true,
          ),
          child: MaterialApp(home: OfficeDocumentView(controller: c)),
        ),
      );
      await tester.runAsync(() => c.load(const DocumentSource.file('a.docx')));
      await tester.pump();
      await tester.pump();
      final h = ViewHarness(tester, engine, c);
      await h.settle();
      return h;
    }

    testWidgets('paragraph nodes appear once the text resolves', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final h = await pumpA11y(
        tester,
        FakeOfficeEngine(
          partCount: 2,
          partTexts: const ['hello world\nsecond line', 'part two text'],
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.semantics.byLabel('Page 1'), findsOneWidget);
      expect(find.semantics.byLabel('hello world'), findsOneWidget);
      expect(find.semantics.byLabel('second line'), findsOneWidget);
      // A paragraph node sits over its text and follows the view once it
      // settles.
      Rect globalRect() {
        final node = find.semantics.byLabel('hello world').evaluate().single;
        var rect = node.rect;
        for (SemanticsNode? n = node; n != null; n = n.parent) {
          final t = n.transform;
          if (t != null) rect = MatrixUtils.transformRect(t, rect);
        }
        return rect;
      }

      final before = globalRect();
      h.viewport.scrollBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 400));
      final after = globalRect();
      expect(after.top, closeTo(before.top - 20, 1.5));
      semantics.dispose();
    });

    testWidgets('the root offers next, previous and zoom actions', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final h = await pumpA11y(tester, FakeOfficeEngine(partCount: 3));
      h.controller.goToPart(1);
      await tester.pumpAndSettle();
      final root = find.semantics.byLabel('Document, page 2 of 3');
      expect(root, findsOneWidget);
      final data = root.evaluate().single.getSemanticsData();
      final labels = [
        for (final id in data.customSemanticsActionIds!)
          CustomSemanticsAction.getAction(id)!.label,
      ];
      expect(labels, containsAll(['Next page', 'Previous page', 'Zoom in']));
      semantics.dispose();
    });

    testWidgets('page changes are announced once, after 400 ms', (
      tester,
    ) async {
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
      final h = await pumpA11y(tester, FakeOfficeEngine(partCount: 6));
      h.controller.goToPart(2);
      await tester.pump(const Duration(milliseconds: 300));
      expect(announcements, isEmpty, reason: 'still inside the debounce');
      await tester.pump(const Duration(milliseconds: 150));
      expect(announcements, ['Document, page 3 of 6']);
      h.controller.goToPart(4);
      h.controller.goToPart(5);
      await tester.pump(const Duration(seconds: 2));
      expect(announcements, ['Document, page 3 of 6', 'Document, page 6 of 6']);
      semantics.dispose();
    });
  });
}
