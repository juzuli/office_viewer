// Golden renders of legacy Word documents through the pure-Dart DOC reader and
// the DOCX paginator: the first page of test/fixtures/legacy/sample.doc, and of
// the feature document (list, fields, table, picture, header and footer).
//
// Tagged `golden`: macOS only (other hosts antialias text differently).
// Regenerate with:
//
//   flutter test --tags golden --update-goldens \
//     test/engines/office/legacy/doc/doc_golden_test.dart
@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/handles/docx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

// Goldens are rendered on macOS only (run with --tags golden there).
final bool _skip = !Platform.isMacOS;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (file, name) in [
    ('sample.doc', 'sample_doc_first_page'),
    ('synthetic/doc_features.doc', 'doc_features_first_page'),
  ]) {
    testWidgets('$file first page renders as the golden', (tester) async {
      final handle = (await tester.runAsync(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(
            File('test/fixtures/legacy/$file').readAsBytesSync(),
            fileName: file,
          ),
        ),
      ))!;
      addTearDown(() => handle.close());
      await tester.runAsync(() => (handle as DocxHandle).whenFinal);
      final part = handle.parts.first;
      final tile =
          (await tester.runAsync(
                () => handle.renderTile(
                  TileRequest(
                    partIndex: 0,
                    region: Offset.zero & part.size,
                    scale: 1.5,
                  ),
                ),
              ))!
              as ImageTile;
      await expectLater(tile.image, matchesGoldenFile('goldens/$name.png'));
    }, skip: _skip);
  }
}
