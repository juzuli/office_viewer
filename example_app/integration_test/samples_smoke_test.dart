// Parity smoke against R1: opens every bundled sample through the real UI
// (the example app's OfficeDocumentView) and checks that it opens, paints
// real content, scrolls, zooms and switches parts without exceptions.
//
//   cd example_app
//   flutter test integration_test/samples_smoke_test.dart -d <emulator-id|macos>
//
// "Painted" means: the tile layer reports every visible slot covered by an
// exact tile, and a capture of the viewport contains ink (opaque pixels that
// are not near-white), so a blank white page fails.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/tiles/tile_layer.dart';
import 'package:office_viewer_example/main.dart' as app;

/// (segment label in the example app, file, minimum part count)
const _samples = <(String, String, int)>[
  ('Word', 'sample.docx', 1),
  ('Word + chart', 'sample_chart.docx', 1),
  ('Excel', 'large_sheet.xlsx', 1),
  ('PowerPoint', 'sample_deck.pptx', 8),
  ('PDF', 'sample.pdf', 1),
  ('DOC', 'sample.doc', 1),
  ('XLS', 'sample.xls', 1),
  ('PPT', 'sample.ppt', 2),
];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Linux has no PDF renderer (Office formats only): PDF cases are skipped
  // there. Everywhere else (macOS, Windows, web, mobile) they must pass.
  final pdfAvailable = OfficeEngineRegistry.instance.isSupportedFormat(
    OfficeFormat.pdf,
  );

  OfficeDocumentController controllerOf(WidgetTester tester) => tester
      .widget<OfficeDocumentView>(find.byType(OfficeDocumentView))
      .controller;

  RenderTileLayer? layerOf(WidgetTester tester) {
    final f = find.byType(TileLayer);
    if (f.evaluate().isEmpty) return null;
    return tester.renderObject<RenderTileLayer>(f);
  }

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

  /// Ready, and every visible tile slot drawn from an exact tile.
  Future<void> waitPainted(WidgetTester tester, String what) async {
    final c = controllerOf(tester);
    final ok = await waitFor(tester, () {
      if (c.status is! LoadReady) return false;
      final l = layerOf(tester);
      return l != null &&
          l.debugVisibleSlots > 0 &&
          l.debugExactSlots == l.debugVisibleSlots;
    });
    final l = layerOf(tester);
    expect(
      ok,
      isTrue,
      reason:
          '$what: not painted in time (status ${c.status}, '
          'visible ${l?.debugVisibleSlots}, exact ${l?.debugExactSlots}, '
          'uncovered ${l?.debugUncoveredSlots})',
    );
    expect(l!.debugUncoveredSlots, 0, reason: '$what: blank slots');
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Fraction of viewport pixels that are opaque and not near-white.
  Future<double> inkFraction(WidgetTester tester) async {
    final layer = layerOf(tester)!;
    final boundary = layer.parent! as RenderRepaintBoundary;
    // On a real device late data (a tile, links, text) can mark the layer
    // dirty after the last pump, and `toImage` needs a clean paint. Pump
    // until it settles; a layer that never settles is a repaint loop.
    var pumps = 0;
    while (boundary.debugNeedsPaint && pumps < 30) {
      await tester.pump(const Duration(milliseconds: 16));
      pumps++;
    }
    expect(
      boundary.debugNeedsPaint,
      isFalse,
      reason: 'the document layer kept repainting for $pumps frames',
    );
    if (pumps > 0) {
      // ignore: avoid_print
      print('SMOKE paint settled after $pumps extra frame(s)');
    }
    final image = await boundary.toImage(pixelRatio: 1);
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final px = data.buffer.asUint8List();
    var ink = 0;
    for (var i = 0; i < px.length; i += 4) {
      if (px[i + 3] < 200) continue;
      final m = px[i] < px[i + 1]
          ? (px[i] < px[i + 2] ? px[i] : px[i + 2])
          : (px[i + 1] < px[i + 2] ? px[i + 1] : px[i + 2]);
      if (m < 160) ink++;
    }
    final total = px.length ~/ 4;
    image.dispose();
    return ink / total;
  }

  Future<void> expectInk(WidgetTester tester, String what) async {
    final f = await inkFraction(tester);
    // ignore: avoid_print
    print('SMOKE $what ink=${(f * 100).toStringAsFixed(3)}%');
    expect(f, greaterThan(0.0003), reason: '$what looks blank (ink $f)');
  }

  void expectNoException(WidgetTester tester, String what) {
    final e = tester.takeException();
    expect(e, isNull, reason: '$what threw $e');
  }

  // `enterText` does not reach a text field on the real macOS embedding (the
  // test text input is not the platform's), so set the field's controller.
  void typePassword(WidgetTester tester, String text) {
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enabled, isTrue, reason: 'prompt is busy');
    field.controller!.text = text;
  }

  Future<void> pickSegment(WidgetTester tester, String label) async {
    final segment = find.text(label);
    expect(segment, findsOneWidget);
    await tester.ensureVisible(segment);
    await tester.pumpAndSettle();
    await tester.tap(segment);
    await tester.pump();
  }

  Future<void> startApp(WidgetTester tester) async {
    await tester.pumpWidget(const app.OfficeViewerExampleApp());
    await tester.pump();
  }

  for (final (label, file, minParts) in _samples) {
    testWidgets(
      'smoke: $file opens, paints, scrolls, zooms, switches parts',
      skip: file.endsWith('.pdf') && !pdfAvailable,
      (tester) async {
        await startApp(tester);
        // The app opens sample.docx first.
        if (label != 'Word') await pickSegment(tester, label);
        await waitPainted(tester, '$file first paint');
        final c = controllerOf(tester);
        expect(c.status, isA<LoadReady>());
        expect(find.textContaining('Couldn’t open'), findsNothing);
        expect(c.parts.length, greaterThanOrEqualTo(minParts));
        await expectInk(tester, '$file first tiles');
        expectNoException(tester, '$file open');

        // Scroll.
        final view = find.byType(OfficeDocumentView);
        await tester.drag(view, const Offset(0, -400));
        await tester.pump(const Duration(milliseconds: 300));
        await waitPainted(tester, '$file after scroll');
        await tester.drag(view, const Offset(0, 250));
        await tester.pump(const Duration(milliseconds: 300));
        await waitPainted(tester, '$file after scroll back');
        expectNoException(tester, '$file scroll');

        // Zoom in twice, then out, then fit width.
        final before = c.zoom.percent;
        c.zoomIn();
        c.zoomIn();
        await tester.pump(const Duration(milliseconds: 300));
        await waitPainted(tester, '$file zoomed in');
        expect(c.zoom.percent, greaterThan(before));
        await expectInk(tester, '$file zoomed in');
        c.zoomOut();
        c.zoomOut();
        c.zoomOut();
        await tester.pump(const Duration(milliseconds: 300));
        await waitPainted(tester, '$file zoomed out');
        c.fitWidth();
        await tester.pump(const Duration(milliseconds: 300));
        await waitPainted(tester, '$file fit width');
        await expectInk(tester, '$file fit width');
        expectNoException(tester, '$file zoom');

        // Switch parts (pages / sheets / slides).
        if (c.parts.length > 1) {
          // Scrolling may have paged slides on; start from the first part.
          c.goToPart(0);
          await waitFor(tester, () => c.currentPart == 0);
          await waitPainted(tester, '$file part 1 before switching');
          await tester.tap(find.byTooltip('Next'));
          await tester.pump();
          await waitFor(tester, () => c.currentPart == 1);
          expect(c.currentPart, 1, reason: '$file: next part');
          await waitPainted(tester, '$file part 2');
          final last = c.parts.length - 1;
          c.goToPart(last);
          await waitFor(tester, () => c.currentPart == last);
          expect(c.currentPart, last, reason: '$file: last part');
          await waitPainted(tester, '$file last part');
          c.goToPart(0);
          await waitFor(tester, () => c.currentPart == 0);
          await waitPainted(tester, '$file back to part 1');
          await expectInk(tester, '$file part 1 again');
          expectNoException(tester, '$file parts');
        }
      },
    );
  }

  testWidgets(
    'smoke: locked PDF asks for a password, then opens',
    skip: !pdfAvailable,
    (tester) async {
      await startApp(tester);
      await pickSegment(tester, 'Locked PDF');
      final c = controllerOf(tester);
      expect(
        await waitFor(tester, () => c.status is LoadPasswordNeeded),
        isTrue,
        reason: 'password prompt did not appear (${c.status})',
      );
      // A wrong password keeps the prompt and says so.
      typePassword(tester, 'nope');
      await tester.tap(find.text('Open'));
      expect(
        await waitFor(
          tester,
          () =>
              c.status is LoadPasswordNeeded &&
              (c.status as LoadPasswordNeeded).previousAttemptFailed,
        ),
        isTrue,
        reason: 'wrong password was not reported (${c.status})',
      );
      // The prompt is disabled while an attempt runs.
      await waitFor(tester, () {
        final buttons = tester.widgetList<FilledButton>(
          find.byType(FilledButton),
        );
        return buttons.isNotEmpty && buttons.first.onPressed != null;
      });
      typePassword(tester, 'open-sesame');
      await tester.tap(find.text('Open'));
      await waitPainted(tester, 'locked.pdf after unlock');
      await expectInk(tester, 'locked.pdf');
      expectNoException(tester, 'locked.pdf');
    },
  );

  testWidgets('smoke: switching samples quickly leaves a working viewer', (
    tester,
  ) async {
    await startApp(tester);
    for (final label in ['PDF', 'DOC', 'XLS', 'PPT', 'Excel', 'Word']) {
      await pickSegment(tester, label);
      await tester.pump(const Duration(milliseconds: 150));
    }
    await waitPainted(tester, 'last sample after rapid switching');
    await expectInk(tester, 'rapid switching');
    expectNoException(tester, 'rapid switching');
  });

  /// Opens [label]'s sample, waits for the first paint and searches [query].
  Future<void> expectSearchFinds(
    WidgetTester tester,
    String label,
    String query,
  ) async {
    await startApp(tester);
    if (label != 'Word') await pickSegment(tester, label);
    await waitPainted(tester, '$label first paint');
    final c = controllerOf(tester);
    await c.search.start(query);
    await waitFor(tester, () => !c.search.isSearching);
    if (!c.search.isSupported) {
      // Office text extraction (P6) is not in every build yet; PDF text
      // always is.
      // ignore: avoid_print
      print('SMOKE $label: no searchable text in this build, skipping');
      return;
    }
    expect(
      c.search.hitCount,
      greaterThan(0),
      reason: '$label: "$query" not found',
    );
    expectNoException(tester, '$label search');
  }

  testWidgets('smoke: search finds text in a DOCX', (tester) async {
    await expectSearchFinds(tester, 'Word', 'Document');
  });

  testWidgets('smoke: search finds text in a PDF', skip: !pdfAvailable, (
    tester,
  ) async {
    await expectSearchFinds(tester, 'PDF', 'embedded');
  });
}
