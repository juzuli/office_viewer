import 'dart:async';

import '../api/cancellation.dart';

/// Web has no isolates: runs [task] inline. See the native implementation.
Future<T> runOffUiIsolate<T>(
  FutureOr<T> Function() task, {
  CancellationToken? cancel,
}) async {
  cancel?.throwIfCancelled();
  // Yield once so pending frames can paint before heavy synchronous work.
  await Future<void>.delayed(Duration.zero);
  final result = await task();
  cancel?.throwIfCancelled();
  return result;
}
