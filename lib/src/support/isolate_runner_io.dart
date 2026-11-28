import 'dart:async';
import 'dart:isolate';

import '../api/cancellation.dart';

/// Runs [task] on a short-lived worker isolate and returns its result, so
/// parsing never blocks the UI isolate.
///
/// [task] must be sendable: a top-level function or a closure that captures
/// only sendable values (bytes, strings, numbers, simple records). It cannot
/// touch `dart:ui` or Flutter bindings. On the web there are no isolates and
/// the task runs inline.
///
/// If [cancel] fires before the task starts, or while it runs, the result is
/// discarded and [OperationCancelledException] is thrown. (A running isolate
/// task is not interrupted.)
Future<T> runOffUiIsolate<T>(
  FutureOr<T> Function() task, {
  CancellationToken? cancel,
}) async {
  cancel?.throwIfCancelled();
  final result = await Isolate.run<T>(task);
  cancel?.throwIfCancelled();
  return result;
}
