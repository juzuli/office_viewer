// Golden tests of the P6 overlays: search highlights (the current hit
// emphasised), a mouse text selection, and a touch selection with handles and
// the toolbar.
//
// Tagged `golden`: macOS only. Regenerate with:
//
//   flutter test --tags golden --update-goldens test/view/p6_goldens_test.dart
@Tags(['golden'])
library;

import 'dart:io' show Platform;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

final Object _skip = Platform.isMacOS
    ? false
    : 'Goldens are rendered on macOS only (run with --tags golden there).';

Future<ViewHarness> _pump(WidgetTester tester) => pumpView(
  tester,
  engine: FakeOfficeEngine(
    partCount: 2,
    partTexts: const [
      'alpha beta alpha\nsecond line with alpha',
      'one more alpha here',
    ],
  ),
  size: const Size(360, 480),
);

Future<void> _golden(WidgetTester tester, String name) => expectLater(
  find.byType(MaterialApp),
  matchesGoldenFile('goldens/$name.png'),
);

Offset _at(ViewHarness h, double x, double y) =>
    h.viewport.geometry!.partToViewport(0, Offset(x, y));

void main() {
  testWidgets(
    'GOLDEN search hits with the current one emphasised',
    (tester) async {
      final h = await _pump(tester);
      await tester.runAsync(() => h.controller.search.start('alpha'));
      await tester.pump();
      h.controller.search.next();
      await tester.pump(const Duration(seconds: 1));
      await h.settle();
      await _golden(tester, 'p6_search_hits');
    },
    skip: _skip != false,
    tags: 'golden',
  );

  testWidgets(
    'GOLDEN mouse selection',
    (tester) async {
      final h = await _pump(tester);
      final from = _at(h, 37.5, 43);
      final to = _at(h, 36 + 13 * 6 + 4.5, 57);
      final g = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await g.moveTo(Offset.lerp(from, to, 0.5)!);
      await g.moveTo(to);
      await g.up();
      await tester.pump(const Duration(milliseconds: 500));
      expect(await h.controller.selectedText(), isNotEmpty);
      await _golden(tester, 'p6_mouse_selection');
    },
    skip: _skip != false,
    tags: 'golden',
  );

  testWidgets(
    'GOLDEN touch selection with handles and toolbar',
    (tester) async {
      final h = await _pump(tester);
      final g = await tester.startGesture(_at(h, 36 + 8 * 6 + 3, 43));
      await tester.pump(const Duration(milliseconds: 700));
      await g.up();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('office-handle-start')), findsOneWidget);
      await _golden(tester, 'p6_touch_selection');
    },
    skip: _skip != false,
    tags: 'golden',
  );
}
