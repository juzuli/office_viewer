// Golden renders of the two metafiles in the legacy sample deck
// (test/fixtures/legacy/sample.ppt, Apache POI pictures.ppt): the slide 3
// WMF (clip art without a placeable header) and the slide 5 EMF
// (MM_ANISOTROPIC poly-polygons), each 400 px wide.
//
// Tagged `golden`: macOS only (other hosts antialias differently).
// Regenerate with:
//
//   flutter test --tags golden --update-goldens \
//     test/engines/office/metafile/metafile_golden_test.dart
@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/metafile/metafile.dart';
import 'package:office_viewer/src/engines/office/metafile/metafile_renderer.dart';

// Goldens are rendered on macOS only (run with --tags golden there).
final bool _skip = !Platform.isMacOS;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (pib, name) in [(3, 'sample_ppt_wmf'), (5, 'sample_ppt_emf')]) {
    testWidgets('sample.ppt picture $pib renders as the golden', (
      tester,
    ) async {
      final image = (await tester.runAsync(() async {
        await FontRegistry.instance.ensureRegistered();
        final ppt = PptReader().readFile(
          File('test/fixtures/legacy/sample.ppt').readAsBytesSync(),
        );
        final mf = readMetafile(ppt.blips[pib]!.data)!;
        return renderMetafile(mf, width: 400);
      }))!;
      addTearDown(image.dispose);
      await expectLater(image, matchesGoldenFile('goldens/$name.png'));
    }, skip: _skip);
  }
}
