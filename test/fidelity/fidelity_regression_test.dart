// The fidelity scoreboard as a regression gate. Skipped by default; CI runs it
// on macOS:
//
//   flutter test --tags fidelity --run-skipped
//
// Fails when a corpus file loses more than 0.02 SSIM against
// tool/fidelity/baseline.json. Update the baseline deliberately with
// `tool/fidelity/fidelity.sh update` (see docs/fidelity.md).
@Tags(['fidelity'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/fidelity/fidelity.dart';

const double _tolerance = 0.02;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final baseline = loadBaseline();
  final corpus = loadCorpus();
  for (final entry in corpus) {
    test('${entry.name} does not regress', () async {
      final expected = baseline[entry.name];
      expect(
        expected,
        isNotNull,
        reason: '${entry.name} is not in baseline.json: run fidelity.sh update',
      );
      final result = await scoreEntry(entry);
      expect(
        result.similarity.ssim,
        greaterThanOrEqualTo(expected! - _tolerance),
        reason:
            '${entry.path}: SSIM ${result.similarity.ssim.toStringAsFixed(3)} '
            'vs baseline ${expected.toStringAsFixed(3)}',
      );
    }, skip: Platform.isMacOS ? false : 'Text renders differently off macOS');
  }
}
