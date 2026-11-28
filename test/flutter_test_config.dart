import 'dart:async';

import 'golden_tolerance.dart'
    if (dart.library.js_interop) 'golden_tolerance_web.dart';

/// Directory-level test configuration: install the tolerant golden comparator
/// for every test file under test/ that uses `matchesGoldenFile` (a no-op when
/// the tests run in Chrome, where there are no golden files).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  installTolerantGoldenComparator();
  await testMain();
}
