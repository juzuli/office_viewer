// Viewer features on a device (P6): search a PDF and a DOCX, follow a contents
// link and the outline drawer, hand an external link to the host, copy text
// from a PowerPoint slide, and show thumbnails.
//
//   cd example_app
//   flutter test integration_test/viewer_features_test.dart -d <emulator-id|macos>

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/tiles/tile_layer.dart';
import 'package:office_viewer/src/view/viewport/viewport_controller.dart';
import 'package:office_viewer/src/view/widgets/office_thumbnail.dart';
import 'package:office_viewer_example/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  OfficeDocumentController controllerOf(WidgetTester tester) => tester
      .widget<OfficeDocumentView>(find.byType(OfficeDocumentView))
      .controller;

  ViewportController viewportOf(WidgetTester tester) =>
      tester.widget<TileLayer>(find.byType(TileLayer)).viewport;

  Future<bool> waitFor(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 40),
  }) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 200));
      if (condition()) return true;
    }
    return condition();
  }

  Future<void> startApp(WidgetTester tester) async {
    await tester.pumpWidget(const app.OfficeViewerExampleApp());
    await tester.pump();
  }

  Future<void> pickSegment(WidgetTester tester, String label) async {
    final segment = find.text(label);
    expect(segment, findsOneWidget);
    await tester.ensureVisible(segment);
    await tester.pumpAndSettle();
    await tester.tap(segment);
    await tester.pump();
  }

  Future<void> waitReady(WidgetTester tester, String what) async {
    final c = controllerOf(tester);
    final ok = await waitFor(tester, () {
      if (c.status is! LoadReady) return false;
      final f = find.byType(TileLayer);
      return f.evaluate().isNotEmpty && viewportOf(tester).isInitialized;
    });
    expect(ok, isTrue, reason: '$what did not become ready (${c.status})');
    // The DOCX paginates progressively: wait for the last page.
    await waitFor(tester, () => c.partsFinal);
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// Types into the search bar (the real macOS embedding does not route
  /// `enterText`, so the field's controller is set and its callback run).
  Future<void> typeQuery(WidgetTester tester, String text) async {
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('office-search-field')),
    );
    field.controller!.text = text;
    field.onChanged?.call(text);
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> openSearch(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('office-search-field')), findsOneWidget);
  }

  /// The screen position of [point] (part points) of [part].
  Offset screenOf(WidgetTester tester, int part, Offset point) {
    final vp = viewportOf(tester);
    final local = vp.geometry!.partToViewport(part, point);
    return tester.getTopLeft(find.byType(TileLayer)) + local;
  }

  testWidgets('search a PDF: hits stream in, next steps, reveal follows', (
    tester,
  ) async {
    await startApp(tester);
    await pickSegment(tester, 'PDF');
    await waitReady(tester, 'sample.pdf');
    final c = controllerOf(tester);
    await openSearch(tester);
    await typeQuery(tester, 'lorem');
    expect(
      await waitFor(
        tester,
        () => c.search.hitCount > 0 && !c.search.isSearching,
      ),
      isTrue,
      reason: 'no hits for "lorem" in sample.pdf',
    );
    expect(c.search.hits.first.partIndex, 1, reason: 'page two has the text');
    expect(c.currentPart, 1);
    expect(find.byKey(const ValueKey('office-search-status')), findsOneWidget);
    final count = c.search.hitCount;
    await tester.tap(find.byKey(const ValueKey('office-search-next')));
    await tester.pump();
    expect(c.search.currentIndex, count > 1 ? 1 : 0);
    await typeQuery(tester, 'zzzqqq');
    await waitFor(
      tester,
      () => c.search.hitCount == 0 && !c.search.isSearching,
    );
    expect(find.text('No results'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('office-search-close')));
    await tester.pumpAndSettle();
    expect(c.search.hasQuery, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search a DOCX across pages, then follow contents links', (
    tester,
  ) async {
    await startApp(tester);
    await pickSegment(tester, 'Features');
    await waitReady(tester, 'sample_features.docx');
    final c = controllerOf(tester);
    expect(c.parts.length, 4);

    // Search: five "needle"s over pages two to four.
    await openSearch(tester);
    await typeQuery(tester, 'needle');
    expect(
      await waitFor(
        tester,
        () => c.search.hitCount == 5 && !c.search.isSearching,
      ),
      isTrue,
      reason: 'expected five hits, got ${c.search.hitCount}',
    );
    expect(c.search.hits.map((h) => h.partIndex).toSet(), {1, 2, 3});
    await tester.tap(find.byKey(const ValueKey('office-search-close')));
    await tester.pumpAndSettle();

    // Outline: the drawer lists the headings; tapping one navigates.
    c.goToPart(0);
    await waitFor(tester, () => c.currentPart == 0);
    await tester.tap(find.byTooltip('Contents'));
    await tester.pumpAndSettle();
    final outline = await c.loadOutline();
    expect(outline.map((n) => n.title), contains('Introduction'));
    expect(find.text('Introduction'), findsWidgets);
    await tester.tap(find.text('Appendix').last);
    await tester.pumpAndSettle();
    expect(
      await waitFor(tester, () => c.currentPart == 3),
      isTrue,
      reason: 'outline entry did not navigate',
    );

    // A real tap on a contents link: page one, the "2. Details" line.
    c.goToPart(0);
    await waitFor(tester, () => c.currentPart == 0);
    await tester.pump(const Duration(milliseconds: 600));
    final links = await c.loadLinks(0);
    // Resolved to (page, y) once the document is paginated, a named bookmark
    // before; either way it leads to page three.
    final toDetails = links.firstWhere((l) {
      final t = l.target;
      return (t is PartTarget && t.part == 2) ||
          (t is NamedTarget && t.name == '_Toc2');
    });
    final at = screenOf(tester, 0, toDetails.rects.first.center);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      await waitFor(tester, () => c.currentPart == 2),
      isTrue,
      reason: 'tapping the contents link did not go to page three',
    );

    // An external link goes to the host (a snackbar here), nothing else.
    c.goToPart(1);
    await waitFor(tester, () => c.currentPart == 1);
    await tester.pump(const Duration(milliseconds: 600));
    final ext = (await c.loadLinks(1)).firstWhere(
      (l) =>
          l.target is UriTarget &&
          (l.target as UriTarget).uri.scheme == 'https',
    );
    await tester.tapAt(screenOf(tester, 1, ext.rects.first.center));
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      await waitFor(
        tester,
        () => find
            .textContaining('Would open https://example.com/office_viewer')
            .evaluate()
            .isNotEmpty,
      ),
      isTrue,
      reason: 'the external link did not reach onExternalLink',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('copy a word from a PowerPoint slide and show thumbnails', (
    tester,
  ) async {
    await startApp(tester);
    await pickSegment(tester, 'PowerPoint');
    await waitReady(tester, 'sample_deck.pptx');
    final c = controllerOf(tester);
    final text = (await c.loadPartText(0))!;
    expect(text.text, contains('Sample'));

    // Android lets only the focused window read the clipboard back (a headless
    // emulator has none), so there the platform call is recorded instead.
    List<String>? captured;
    if (defaultTargetPlatform == TargetPlatform.android) {
      final seen = captured = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            seen.add((call.arguments as Map)['text'] as String);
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
    }

    // Long-press the word "Sample" of the title.
    final i = text.text.indexOf('Sample');
    final box = text.rectsForRange(i, i + 6).first;
    await tester.longPressAt(screenOf(tester, 0, box.center));
    await tester.pump(const Duration(milliseconds: 800));
    expect(
      await waitFor(tester, () => c.selection != null),
      isTrue,
      reason: 'long press did not select a word',
    );
    expect(await c.selectedText(), 'Sample');
    expect(find.byKey(const ValueKey('office-handle-start')), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pump(const Duration(milliseconds: 600));
    if (captured == null) {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      expect(data?.text, 'Sample');
    } else {
      expect(captured, ['Sample']);
    }
    expect(find.textContaining('Copied 6 characters'), findsOneWidget);

    // Thumbnails: the strip renders every slide.
    await tester.tap(find.byTooltip('Thumbnails'));
    await tester.pumpAndSettle();
    expect(find.byType(OfficeThumbnail), findsWidgets);
    expect(
      await waitFor(
        tester,
        () => tester
            .widgetList<RawImage>(find.byType(RawImage))
            .any((r) => r.image != null),
      ),
      isTrue,
      reason:
          'no thumbnail image arrived (renders started '
          '${ThumbnailService.of(c).rendersStarted}, '
          '${find.byType(RawImage).evaluate().length} RawImages, '
          '${find.byType(OfficeThumbnail).evaluate().length} thumbnails)',
    );
    await tester.tap(find.byKey(const ValueKey('office-thumbnail-2')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      await waitFor(tester, () => c.currentPart == 2),
      isTrue,
      reason: 'tapping a thumbnail did not navigate',
    );
    expect(tester.takeException(), isNull);
  });
}
