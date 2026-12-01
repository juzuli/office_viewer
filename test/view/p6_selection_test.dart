// P6: text selection (mouse and touch), the toolbar, handles, copy and the
// no-copy permission, over the fake engine's deterministic text layout
// (6 pt per character, 14 pt lines starting at (36, 36)).

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/overlays/selection_interaction.dart';
import 'package:office_viewer/src/view/overlays/selection_layer.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

List<String> _captureClipboard(WidgetTester tester) {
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
  return copied;
}

/// The viewport position of part point [p] of [part].
Offset _at(ViewHarness h, int part, Offset p) =>
    h.viewport.geometry!.partToViewport(part, p);

/// A point over the right half of character [i] of line [line]: a caret
/// there sits after the character.
Offset _char(ViewHarness h, int part, int i, {int line = 0}) =>
    _at(h, part, Offset(36 + i * 6 + 4.5, 36 + line * 14 + 7));

/// A point over the left half of character [i]: a caret there sits before it.
Offset _left(ViewHarness h, int part, int i, {int line = 0}) =>
    _at(h, part, Offset(36 + i * 6 + 1.5, 36 + line * 14 + 7));

Future<ViewHarness> _pump(
  WidgetTester tester, {
  List<String> texts = const ['hello world', 'second part'],
  bool canCopy = true,
  ValueChanged<String>? onCopied,
  bool settle = true,
}) async {
  tester.view.physicalSize = kViewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final engine = FakeOfficeEngine(
    partCount: texts.length,
    partTexts: texts,
    canCopyText: canCopy,
  );
  final controller = OfficeDocumentController(
    registry: OfficeEngineRegistry(engines: [engine]),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MediaQuery(
      data: const MediaQueryData(size: kViewport),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: OfficeDocumentView(
            controller: controller,
            onCopied: onCopied,
            autofocus: true,
          ),
        ),
      ),
    ),
  );
  await tester.runAsync(
    () => controller.load(const DocumentSource.file('a.docx')),
  );
  await tester.pump();
  await tester.pump();
  final h = ViewHarness(tester, engine, controller);
  if (settle) await h.settle();
  return h;
}

Future<void> _drag(
  WidgetTester tester,
  Offset from,
  Offset to, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
  int buttons = kPrimaryButton,
}) async {
  final g = await tester.startGesture(from, kind: kind, buttons: buttons);
  await tester.pump();
  await g.moveTo(Offset.lerp(from, to, 0.3)!);
  await g.moveTo(Offset.lerp(from, to, 0.7)!);
  await g.moveTo(to);
  await tester.pump();
  await g.up();
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _async(WidgetTester tester, [int ms = 20]) async {
  await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await tester.pump();
}

void main() {
  group('mouse selection', () {
    testWidgets('dragging over text selects it and does not pan', (
      tester,
    ) async {
      final h = await _pump(tester);
      final before = h.viewport.transform;
      // From the middle of "hello" (between h-e-l) to the end of "world".
      await _drag(tester, _left(h, 0, 1), _char(h, 0, 8));
      final sel = h.controller.selection!;
      expect(sel.start, const DocumentTextPosition(0, 1));
      expect(sel.end, const DocumentTextPosition(0, 9));
      expect(await h.controller.selectedText(), 'ello wor');
      expect(h.viewport.transform, before, reason: 'a text drag does not pan');
    });

    testWidgets('dragging backwards swaps base and extent', (tester) async {
      final h = await _pump(tester);
      await _drag(tester, _char(h, 0, 8), _left(h, 0, 1));
      final sel = h.controller.selection!;
      expect(sel.base, const DocumentTextPosition(0, 9));
      expect(sel.extent, const DocumentTextPosition(0, 1));
      expect(await h.controller.selectedText(), 'ello wor');
    });

    testWidgets('a drag that starts off the text pans the view', (
      tester,
    ) async {
      final h = await _pump(tester, texts: ['hello world', 'x', 'y', 'z']);
      final before = h.viewport.transform;
      // Start in the page margin, well off any text.
      final start = _at(h, 0, const Offset(300, 600));
      await _drag(tester, start, start.translate(0, -120));
      expect(h.controller.selection, isNull);
      expect(h.viewport.transform.origin, isNot(before.origin));
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('double click selects a word, triple click the paragraph', (
      tester,
    ) async {
      final h = await _pump(tester);
      final zoomBefore = h.controller.zoom.percent;
      final world = _char(h, 0, 8);
      Future<void> click(Offset p) async {
        final g = await tester.startGesture(
          p,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryButton,
        );
        await tester.pump(const Duration(milliseconds: 40));
        await g.up();
        await tester.pump(const Duration(milliseconds: 60));
      }

      await click(world);
      await click(world);
      expect(await h.controller.selectedText(), 'world');
      expect(
        h.controller.zoom.percent,
        zoomBefore,
        reason: 'a double click over text selects, it does not zoom',
      );
      await click(world);
      expect(await h.controller.selectedText(), 'hello world');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a click on blank space clears the selection', (tester) async {
      final h = await _pump(tester);
      await h.controller.selectAllInPart(0);
      expect(h.controller.selection, isNotNull);
      final blank = _at(h, 0, const Offset(300, 700));
      final g = await tester.startGesture(
        blank,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await g.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(h.controller.selection, isNull);
    });

    testWidgets('selection can span parts (cross-part drag)', (tester) async {
      // Two parts side by side in paged mode would not both be visible; a
      // continuous strip of small parts shows both.
      tester.view.physicalSize = kViewport;
      final engine = FakeOfficeEngine(
        partCount: 2,
        partSize: const Size(200, 120),
        partTexts: ['alpha beta', 'gamma delta'],
      );
      final controller = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [engine]),
        viewOptions: const OfficeViewOptions(
          pagesScrollMode: OfficeScrollMode.continuousVertical,
        ),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: kViewport),
          child: MaterialApp(
            home: Scaffold(body: OfficeDocumentView(controller: controller)),
          ),
        ),
      );
      await tester.runAsync(
        () => controller.load(const DocumentSource.file('a.docx')),
      );
      await tester.pump();
      await tester.pump();
      final h = ViewHarness(tester, engine, controller);
      await h.settle();
      expect(h.viewport.geometry!.visibleParts(), (0, 1));
      await _drag(tester, _left(h, 0, 6), _char(h, 1, 4));
      final sel = controller.selection!;
      expect(sel.start.part, 0);
      expect(sel.end.part, 1);
      expect(await controller.selectedText(), 'beta\ngamma');
    });
  });

  group('autoscroll', () {
    testWidgets(
      'holding a drag near the edge scrolls and extends the selection',
      (tester) async {
        final h = await _pump(
          tester,
          texts: ['hello world', 'second page text', 'third page text'],
        );
        final before = h.viewport.transform.origin;
        final from = _left(h, 0, 0);
        final g = await tester.startGesture(
          from,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryButton,
        );
        await tester.pump();
        await g.moveTo(from + const Offset(0, 40));
        await g.moveTo(const Offset(200, 596));
        // The pointer rests at the bottom edge: the view keeps scrolling.
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 400));
        expect(h.viewport.transform.origin.dy, greaterThan(before.dy + 20));
        final sel = h.controller.selection!;
        expect(
          sel.end.part,
          greaterThanOrEqualTo(1),
          reason: 'the selection followed the scroll into the next page',
        );
        await g.up();
        await tester.pump(const Duration(milliseconds: 500));
        final at = h.viewport.transform.origin;
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          h.viewport.transform.origin,
          at,
          reason: 'released: no more scrolling',
        );
      },
    );
  });

  group('keyboard and toolbar', () {
    testWidgets('Ctrl+C copies, Ctrl+A selects the part, onCopied fires', (
      tester,
    ) async {
      final copied = _captureClipboard(tester);
      final feedback = <String>[];
      final h = await _pump(tester, onCopied: feedback.add);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _async(tester);
      await _async(tester);
      expect(h.controller.selection, isNotNull);
      expect(copied, ['hello world']);
      expect(feedback, ['hello world']);
    });

    testWidgets('right click shows the toolbar; Copy copies and hides it', (
      tester,
    ) async {
      final copied = _captureClipboard(tester);
      final h = await _pump(tester);
      await _drag(tester, _left(h, 0, 0), _char(h, 0, 4));
      expect(await h.controller.selectedText(), 'hello');
      final g = await tester.startGesture(
        _char(h, 0, 2),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      await g.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byKey(const ValueKey('office-selection-toolbar')),
        findsOneWidget,
      );
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Select all'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await _async(tester);
      expect(copied, ['hello']);
      expect(
        find.byKey(const ValueKey('office-selection-toolbar')),
        findsNothing,
      );
    });

    testWidgets('toolbar Select all selects the current part', (tester) async {
      final h = await _pump(tester);
      await _drag(tester, _left(h, 0, 0), _char(h, 0, 2));
      final g = await tester.startGesture(
        _char(h, 0, 1),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Select all'));
      await _async(tester);
      expect(await h.controller.selectedText(), 'hello world');
    });
  });

  group('touch selection', () {
    testWidgets('long press selects a word and shows handles and the toolbar', (
      tester,
    ) async {
      final copied = _captureClipboard(tester);
      final h = await _pump(tester);
      final g = await tester.startGesture(_char(h, 0, 8));
      await tester.pump(const Duration(milliseconds: 700));
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(await h.controller.selectedText(), 'world');
      expect(find.byKey(const ValueKey('office-handle-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('office-handle-end')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('office-selection-toolbar')),
        findsOneWidget,
      );
      await tester.tap(find.text('Copy'));
      await _async(tester);
      expect(copied, ['world']);
    });

    testWidgets('dragging the end handle extends the selection', (
      tester,
    ) async {
      final h = await _pump(tester);
      final g = await tester.startGesture(_char(h, 0, 1));
      await tester.pump(const Duration(milliseconds: 700));
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(await h.controller.selectedText(), 'hello');
      final end = tester.getCenter(
        find.byKey(const ValueKey('office-handle-end')),
      );
      final drag = await tester.startGesture(end);
      await tester.pump();
      // Move right by 6 characters: "hello world"'s end is char 11 (x=36+66).
      await drag.moveTo(end + const Offset(20, 0));
      await drag.moveTo(_char(h, 0, 10).translate(0, 6));
      await drag.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(await h.controller.selectedText(), startsWith('hello w'));
      expect((await h.controller.selectedText()).length, greaterThan(7));
    });

    testWidgets('tapping elsewhere dismisses the selection and handles', (
      tester,
    ) async {
      final h = await _pump(tester);
      final g = await tester.startGesture(_char(h, 0, 1));
      await tester.pump(const Duration(milliseconds: 700));
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(h.controller.selection, isNotNull);
      await tester.tapAt(_at(h, 0, const Offset(300, 700)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(h.controller.selection, isNull);
      expect(find.byKey(const ValueKey('office-handle-start')), findsNothing);
    });

    testWidgets('a custom handle builder is used', (tester) async {
      tester.view.physicalSize = kViewport;
      final engine = FakeOfficeEngine(partCount: 1, partTexts: ['hello world']);
      final controller = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [engine]),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: kViewport),
          child: MaterialApp(
            home: Scaffold(
              body: OfficeDocumentView(
                controller: controller,
                selectionHandleBuilder: (context, type, h) => Container(
                  key: ValueKey('custom-$type'),
                  width: 20,
                  height: 20,
                  color: Colors.red,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => controller.load(const DocumentSource.file('a.docx')),
      );
      await tester.pump();
      await tester.pump();
      final h = ViewHarness(tester, engine, controller);
      await h.settle();
      final g = await tester.startGesture(_char(h, 0, 1));
      await tester.pump(const Duration(milliseconds: 700));
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byKey(const ValueKey('custom-TextSelectionHandleType.left')),
        findsOneWidget,
      );
    });
  });

  group('no-copy documents', () {
    testWidgets('selection and highlight stay, copy is disabled', (
      tester,
    ) async {
      final copied = _captureClipboard(tester);
      final feedback = <String>[];
      final h = await _pump(tester, canCopy: false, onCopied: feedback.add);
      expect(h.controller.canCopy, isFalse);
      await _drag(tester, _left(h, 0, 0), _char(h, 0, 4));
      expect(h.controller.selection, isNotNull, reason: 'the highlight stays');
      expect(await h.controller.selectedText(), '');
      expect(await h.controller.copySelection(), isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _async(tester);
      expect(copied, isEmpty);
      expect(feedback, isEmpty);
      // The context menu offers Select all but not Copy.
      final g = await tester.startGesture(
        _char(h, 0, 2),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Select all'), findsOneWidget);
      expect(find.text('Copy'), findsNothing);
    });
  });

  group('interaction model', () {
    testWidgets('caret positions round to the nearer side of a character', (
      tester,
    ) async {
      final h = await _pump(tester, texts: ['abcdef']);
      final it = DocumentSelectionInteraction(h.viewport);
      addTearDown(it.dispose);
      await tester.runAsync(() => h.controller.loadPartText(0));
      await h.settle();
      // The test's own interaction has not loaded texts: use the view's.
      expect(it.positionAt(_char(h, 0, 2)), isNull);
      final view = tester.widget<SelectionOverlayLayer>(
        find.byType(SelectionOverlayLayer),
      );
      final live = view.interaction;
      // Left half of 'c' (index 2) -> caret 2; right half -> caret 3.
      final cLeft = _at(h, 0, const Offset(36 + 2 * 6 + 1, 43));
      final cRight = _at(h, 0, const Offset(36 + 2 * 6 + 5, 43));
      expect(live.positionAt(cLeft), const DocumentTextPosition(0, 2));
      expect(live.positionAt(cRight), const DocumentTextPosition(0, 3));
      // Off the text, a strict lookup finds nothing, a loose one the nearest.
      final off = _at(h, 0, const Offset(300, 300));
      expect(live.positionAt(off, strict: true), isNull);
      expect(live.positionAt(off), const DocumentTextPosition(0, 6));
      expect(live.isOverText(_char(h, 0, 1)), isTrue);
      expect(live.isOverText(off), isFalse);
    });

    testWidgets('selectAll spans every part; text of other parts is joined', (
      tester,
    ) async {
      final h = await _pump(tester, texts: ['one', 'two', 'three']);
      await h.controller.selectAll();
      expect(h.controller.selection!.start, const DocumentTextPosition(0, 0));
      expect(h.controller.selection!.end, const DocumentTextPosition(2, 5));
      expect(await h.controller.selectedText(), 'one\ntwo\nthree');
    });
  });
}
