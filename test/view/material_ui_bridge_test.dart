// The built-in widgets use package:flutter/material.dart. An app that has
// moved to the material_ui package hosts them through material_ui's
// MaterialUiCompatibilityBridge (README, "Material apps"): this checks that
// the password prompt, search bar and outline list work there and take the
// app's theme.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

const _seed = Color(0xFFE91E63);

Future<OfficeDocumentController> _open(
  WidgetTester tester,
  FakeOfficeEngine engine,
  Widget Function(OfficeDocumentController c) body,
) async {
  tester.view.physicalSize = const Size(400, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final c = OfficeDocumentController(
    registry: OfficeEngineRegistry(engines: [engine]),
  );
  addTearDown(c.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(colorSchemeSeed: _seed),
      // The bridge is deprecated as temporary, which is the case it is for.
      // ignore: deprecated_member_use
      builder: (context, child) => MaterialUiCompatibilityBridge(child: child!),
      home: Scaffold(body: body(c)),
    ),
  );
  await tester.runAsync(() => c.load(const DocumentSource.file('a.docx')));
  await tester.pump();
  await tester.pump();
  return c;
}

void main() {
  testWidgets('the password prompt works and opens the document', (
    tester,
  ) async {
    final c = await _open(
      tester,
      FakeOfficeEngine(requiredPassword: 'pw', partCount: 1),
      (c) => OfficeDocumentView(controller: c),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(OfficePasswordPrompt), findsOneWidget);
    // The prompt's icon takes the app's primary colour through the bridge.
    final icon = tester.widget<Icon>(
      find.descendant(
        of: find.byType(OfficePasswordPrompt),
        matching: find.byType(Icon),
      ),
    );
    expect(icon.color, ThemeData(colorSchemeSeed: _seed).colorScheme.primary);

    await tester.enterText(find.byType(EditableText), 'pw');
    await tester.tap(find.text('Open'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump();
    expect(c.status, isA<LoadReady>());
    expect(tester.takeException(), isNull);
  });

  testWidgets('the search bar takes text', (tester) async {
    await _open(
      tester,
      FakeOfficeEngine(partCount: 2),
      (c) => Column(
        children: [
          OfficeSearchBar(controller: c),
          Expanded(child: OfficeDocumentView(controller: c)),
        ],
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byType(EditableText), 'invoice');
    await tester.pump();
    expect(find.text('invoice'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the outline list shows and follows its entries', (tester) async {
    final c = await _open(
      tester,
      FakeOfficeEngine(
        partCount: 3,
        outline: const [
          OutlineNode(title: 'Intro', target: PartTarget(1)),
          OutlineNode(title: 'End', target: PartTarget(2)),
        ],
      ),
      (c) => OfficeOutlineView(controller: c),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Intro'), findsOneWidget);
    await tester.tap(find.text('End'));
    await tester.pump();
    expect(c.currentPart, 2);
  });
}
