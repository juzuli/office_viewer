// Golden render of the legacy sample workbook (test/fixtures/legacy/sample.xls)
// through the pure-Dart XLS reader and the XLSX tile painter.
//
// Tagged `golden`: macOS only (other hosts antialias text differently).
// Regenerate with:
//
//   flutter test --tags golden --update-goldens \
//     test/engines/office/legacy/xls_golden_test.dart
@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

// Goldens are rendered on macOS only (run with --tags golden there).
final bool _skip = !Platform.isMacOS;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (sheet, name) in [(0, 'first_sheet'), (1, 'second_sheet')]) {
    testWidgets('sample.xls sheet ${sheet + 1} renders as the golden', (
      tester,
    ) async {
      final handle = (await tester.runAsync(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(
            File('test/fixtures/legacy/sample.xls').readAsBytesSync(),
            fileName: 'sample.xls',
          ),
        ),
      ))!;
      addTearDown(() => handle.close());
      final part = handle.parts[sheet];
      final tile =
          (await tester.runAsync(
                () => handle.renderTile(
                  TileRequest(
                    partIndex: sheet,
                    region: Offset.zero & part.size,
                    scale: 2,
                  ),
                ),
              ))!
              as ImageTile;
      await expectLater(
        tile.image,
        matchesGoldenFile('goldens/sample_xls_$name.png'),
      );
    }, skip: _skip);
  }
}
