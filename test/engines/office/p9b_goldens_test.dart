// Golden renders of the P9b fixtures: a sheet with cell features, conditional
// formats, a picture and a shape; a sheet with seven charts; and the viewer
// with frozen panes and row/column headers pinned while the sheet is scrolled.
//
// Tagged `golden`: macOS only. Regenerate with:
//
//   flutter test --tags golden --update-goldens \
//     test/engines/office/p9b_goldens_test.dart
@Tags(['golden'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../../view/view_harness.dart';

final Object _skip = Platform.isMacOS
    ? false
    : 'Goldens are rendered on macOS only (run with --tags golden there).';

Future<void> _tileGolden(
  WidgetTester tester,
  String file,
  ui.Rect region,
  double scale,
  String golden,
) async {
  final handle = (await tester.runAsync(
    () => OfficeSuiteEngine().open(
      DocumentSource.bytes(
        File(file).readAsBytesSync(),
        fileName: file.split('/').last,
      ),
    ),
  ))!;
  addTearDown(handle.close);
  final tile =
      (await tester.runAsync(
            () => handle.renderTile(
              TileRequest(partIndex: 0, region: region, scale: scale),
            ),
          ))!
          as ImageTile;
  await expectLater(tile.image, matchesGoldenFile('goldens/$golden.png'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'GOLDEN cells: styles, conditional formats, picture, shape',
    (tester) => _tileGolden(
      tester,
      'test/fixtures/office/p9b/p9b_cells.xlsx',
      const ui.Rect.fromLTWH(0, 0, 760, 330),
      1.5,
      'p9b_cells',
    ),
    skip: _skip != false,
    tags: 'golden',
  );

  testWidgets(
    'GOLDEN charts: bars, stacked, area, scatter, doughnut, combo, lines',
    (tester) => _tileGolden(
      tester,
      'test/fixtures/office/p9b/p9b_charts.xlsx',
      const ui.Rect.fromLTWH(0, 0, 940, 880),
      1,
      'p9b_charts',
    ),
    skip: _skip != false,
    tags: 'golden',
  );

  testWidgets(
    'GOLDEN view: frozen panes and headers stay while the sheet scrolls',
    (tester) async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [OfficeSuiteEngine()]),
        viewOptions: const OfficeViewOptions(sheetHeaders: true),
      );
      addTearDown(c.dispose);
      final h = await pumpView(
        tester,
        controller: c,
        load: false,
        size: const Size(420, 300),
      );
      await tester.runAsync(
        () => c.load(
          DocumentSource.bytes(
            File('test/fixtures/office/p9b/p9b_cells.xlsx').readAsBytesSync(),
            fileName: 'p9b_cells.xlsx',
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await h.settle();
      h.viewport.scrollBy(const Offset(260, 120));
      await h.settle(rounds: 10);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/p9b_view_frozen_headers.png'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(seconds: 1));
    },
    skip: _skip != false,
    tags: 'golden',
  );
}
