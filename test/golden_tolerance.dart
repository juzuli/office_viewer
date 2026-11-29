import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Allowed fraction of differing pixels in a golden comparison (0.5%).
///
/// Absorbs sub-pixel antialiasing differences between macOS versions and
/// GPUs, while still failing on any real layout change (a shifted tile grid
/// differs by far more than 0.5% of pixels).
const double goldenPixelTolerance = 0.005;

/// Goldens that need more room than [goldenPixelTolerance], by file name.
///
/// * `p9b_view_frozen_headers.png`: a small (420 x 300) view that is almost
///   all small text and grid lines, so glyph antialiasing alone differs by
///   about 0.6% between macOS 26 (CI) and macOS 27. A broken frozen pane
///   would move whole regions, well over this.
const Map<String, double> goldenToleranceOverrides = {
  'p9b_view_frozen_headers.png': 0.015,
};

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
    final allowed =
        goldenToleranceOverrides[golden.pathSegments.last] ?? tolerance;
    if (result.passed || result.diffPercent <= allowed) {
      if (!result.passed) {
        debugPrint(
          'Golden $golden differs by '
          '${(result.diffPercent * 100).toStringAsFixed(3)}% '
          '(tolerance ${(allowed * 100).toStringAsFixed(1)}%): accepted.',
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

/// Installs [TolerantGoldenFileComparator] next to the test's own comparator.
void installTolerantGoldenComparator() {
  final current = goldenFileComparator;
  if (current is LocalFileComparator) {
    goldenFileComparator = TolerantGoldenFileComparator(
      Uri.parse('${current.basedir}flutter_test_config.dart'),
      tolerance: goldenPixelTolerance,
    );
  }
}
