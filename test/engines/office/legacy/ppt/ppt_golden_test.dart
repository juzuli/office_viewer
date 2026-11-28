// Golden render of the first slide of the legacy sample deck
// (test/fixtures/legacy/sample.ppt, Apache POI pictures.ppt) through the
// pure-Dart PPT reader and the PPTX slide painter: master background, one
// JPEG picture.
//
// Tagged `golden`: macOS only (other hosts antialias differently).
// Regenerate with:
//
//   flutter test --tags golden --update-goldens \
//     test/engines/office/legacy/ppt/ppt_golden_test.dart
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

  testWidgets('sample.ppt slide 1 renders as the golden', (tester) async {
    final handle = (await tester.runAsync(
      () => OfficeSuiteEngine().open(
        DocumentSource.bytes(
          File('test/fixtures/legacy/sample.ppt').readAsBytesSync(),
          fileName: 'sample.ppt',
        ),
      ),
    ))!;
    addTearDown(() => handle.close());
    final part = handle.parts.first;
    final tile =
        (await tester.runAsync(
              () => handle.renderTile(
                TileRequest(
                  partIndex: 0,
                  region: Offset.zero & part.size,
                  scale: 1,
                ),
              ),
            ))!
            as ImageTile;
    await expectLater(
      tile.image,
      matchesGoldenFile('goldens/sample_ppt_slide1.png'),
    );
  }, skip: _skip);
}
