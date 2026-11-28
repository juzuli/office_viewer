import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Allowed fraction of differing pixels in a golden comparison (0.5%).
///
/// Absorbs sub-pixel antialiasing differences between macOS versions and
/// GPUs, while still failing on any real layout change (a shifted tile grid
/// differs by far more than 0.5% of pixels).
const double goldenPixelTolerance = 0.005;

/// A [LocalFileComparator] that tolerates up to [tolerance] differing pixels.
class TolerantGoldenFileComparator extends LocalFileComparator {
  TolerantGoldenFileComparator(super.testFile, {required this.tolerance})
    : assert(0 <= tolerance && tolerance <= 1);

  /// Fraction (0..1) of pixels allowed to differ.
  final double tolerance;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    if (result.passed || result.diffPercent <= tolerance) {
      if (!result.passed) {
        debugPrint(
          'Golden $golden differs by '
          '${(result.diffPercent * 100).toStringAsFixed(3)}% '
          '(tolerance ${(tolerance * 100).toStringAsFixed(1)}%): accepted.',
        );
      }
      result.dispose();
      return true;
    }
    final error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}

/// Directory-level test configuration: install the tolerant comparator for
/// every test file under test/ that uses `matchesGoldenFile`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final current = goldenFileComparator;
  if (current is LocalFileComparator) {
    goldenFileComparator = TolerantGoldenFileComparator(
      Uri.parse('${current.basedir}flutter_test_config.dart'),
      tolerance: goldenPixelTolerance,
    );
  }
  await testMain();
}
