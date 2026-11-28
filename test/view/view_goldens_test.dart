// Golden smoke tests for the CURRENT `OfficeDocumentView` rendering a
// FakeOfficeEngine document (one paged, one sheet). They exist so the P2b
// viewport rewrite can be compared visually against today's output.
//
// Tagged `golden`: CI runs them with `flutter test --tags golden` on macOS and
// they self-skip elsewhere. Regenerate with:
//
//   flutter test --tags golden --update-goldens test/view_goldens_test.dart
//
// The comparator (0.5% pixel tolerance) is installed by
// test/flutter_test_config.dart.
@Tags(['golden'])
library;

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

final Object _skip = Platform.isMacOS
    ? false
    : 'Goldens are rendered on macOS only (run with --tags golden there).';

/// Lets fake-engine tiles decode (needs real async) and paints the frames.
Future<void> _settleTiles(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump();
  }
}

Future<void> _pump(
  WidgetTester tester,
  FakeOfficeEngine engine,
  String fileName, {
  OfficeViewOptions options = const OfficeViewOptions(),
}) async {
  tester.view.physicalSize = const Size(400, 600);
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
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blueGrey),
      home: Scaffold(
        backgroundColor: const Color(0xFFCFD8DC),
        body: OfficeDocumentView(controller: controller),
      ),
    ),
  );
  await tester.runAsync(() => controller.load(DocumentSource.file(fileName)));
  await tester.pump();
  await _settleTiles(tester);
}

void main() {
  testWidgets(
    'GOLDEN paged document (3 pages, fit-width)',
    (tester) async {
      await _pump(
        tester,
        FakeOfficeEngine(partCount: 3, kind: PartKind.page),
        'report.docx',
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/view_paged.png'),
      );
    },
    skip: _skip != false,
    tags: ['golden'],
  );

  testWidgets(
    'GOLDEN sheet document (2 sheets, labels on)',
    (tester) async {
      await _pump(
        tester,
        FakeOfficeEngine(
          partCount: 2,
          kind: PartKind.sheet,
          partSize: const Size(900, 700),
        ),
        'book.xlsx',
        options: const OfficeViewOptions(showPartLabels: true),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/view_sheet.png'),
      );
    },
    skip: _skip != false,
    tags: ['golden'],
  );
}
