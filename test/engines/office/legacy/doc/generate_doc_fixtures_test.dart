// Regenerates test/fixtures/legacy/synthetic/*.doc from the test DOC writer.
// Skipped unless GENERATE_DOC_FIXTURES=1:
//
//   GENERATE_DOC_FIXTURES=1 flutter test \
//     test/engines/office/legacy/doc/generate_doc_fixtures_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'synthetic_doc_fixtures.dart';

void main() {
  final generate = Platform.environment['GENERATE_DOC_FIXTURES'] == '1';

  test('write the synthetic DOC fixtures', () {
    final dir = Directory('test/fixtures/legacy/synthetic')
      ..createSync(recursive: true);
    for (final e in syntheticDocFixtures().entries) {
      File('${dir.path}/${e.key}').writeAsBytesSync(e.value);
    }
  }, skip: generate ? false : 'set GENERATE_DOC_FIXTURES=1 to regenerate');

  test('the committed fixtures match the writer output', () {
    for (final e in syntheticDocFixtures().entries) {
      final f = File('test/fixtures/legacy/synthetic/${e.key}');
      expect(f.existsSync(), isTrue, reason: '${e.key} is committed');
      expect(f.readAsBytesSync(), e.value, reason: '${e.key} is current');
    }
  }, skip: generate ? 'regenerating' : false);
}
