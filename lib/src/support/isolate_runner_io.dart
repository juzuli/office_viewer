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
/// If [cancel] fires before the task starts, or while it runs, the worker is
/// **killed** (a long password key derivation stops at once) and
/// [OperationCancelledException] is thrown. Without a cancellable [cancel]
/// the task runs to completion in `Isolate.run`.
Future<T> runOffUiIsolate<T>(
  FutureOr<T> Function() task, {
  CancellationToken? cancel,
}) async {
  cancel?.throwIfCancelled();
  if (cancel == null || cancel == CancellationToken.none) {
    return Isolate.run<T>(task);
  }

  final result = ReceivePort();
  final exit = ReceivePort();
  final errors = ReceivePort();
  final done = Completer<T>();
  // A cancellation before anyone awaits `done` must not be reported as an
  // unhandled error.
  done.future.ignore();
  Isolate? isolate;

  void finish(void Function() complete) {
    if (!done.isCompleted) complete();
  }

  result.listen((Object? message) {
    final m = message! as List<Object?>;
    if (m[0] == true) {
      finish(() => done.complete(m[1] as T));
    } else {
      finish(
        () => done.completeError(RemoteError(m[1]! as String, m[2]! as String)),
      );
    }
  });
  exit.listen((_) {
    finish(
      () => done.completeError(
        StateError('The worker isolate exited without a result.'),
      ),
    );
  });
  errors.listen((Object? message) {
    final m = message! as List<Object?>;
    finish(
      () => done.completeError(RemoteError(m[0].toString(), m[1].toString())),
    );
  });
  final remove = cancel.addListener(() {
    isolate?.kill(priority: Isolate.immediate);
    finish(() => done.completeError(const OperationCancelledException()));
  });

  try {
    isolate = await Isolate.spawn<_Job<T>>(
      _entry<T>,
      _Job<T>(task, result.sendPort),
      onExit: exit.sendPort,
      onError: errors.sendPort,
      errorsAreFatal: true,
    );
    if (cancel.isCancelled) {
      isolate.kill(priority: Isolate.immediate);
      finish(() => done.completeError(const OperationCancelledException()));
    }
    return await done.future;
  } finally {
    remove();
    result.close();
    exit.close();
    errors.close();
  }
}

class _Job<T> {
  _Job(this.task, this.reply);

  final FutureOr<T> Function() task;
  final SendPort reply;
}

Future<void> _entry<T>(_Job<T> job) async {
  // `Isolate.exit` hands the result over without copying it (the same way
  // `Isolate.run` does), which matters for a large parsed document.
  try {
    final value = await job.task();
    Isolate.exit(job.reply, <Object?>[true, value]);
  } catch (e, st) {
    Isolate.exit(job.reply, <Object?>[false, e.toString(), st.toString()]);
  }
}
