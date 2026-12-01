// Regenerates test/fixtures/legacy/synthetic/*.xls from the test BIFF writer.
// Skipped unless GENERATE_XLS_FIXTURES=1:
//
//   GENERATE_XLS_FIXTURES=1 flutter test \
//     test/engines/office/legacy/generate_fixtures_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'synthetic_fixtures.dart';

void main() {
  final generate = Platform.environment['GENERATE_XLS_FIXTURES'] == '1';

  test('write the synthetic XLS fixtures', () {
    final dir = Directory('test/fixtures/legacy/synthetic')
      ..createSync(recursive: true);
    for (final e in syntheticXlsFixtures().entries) {
      File('${dir.path}/${e.key}').writeAsBytesSync(e.value);
    }
  }, skip: generate ? false : 'set GENERATE_XLS_FIXTURES=1 to regenerate');

  test('the committed fixtures match the writer output', () {
    for (final e in syntheticXlsFixtures().entries) {
      final f = File('test/fixtures/legacy/synthetic/${e.key}');
      expect(f.existsSync(), isTrue, reason: '${e.key} is committed');
      expect(f.readAsBytesSync(), e.value, reason: '${e.key} is current');
    }
  }, skip: generate ? 'regenerating' : false);
}
