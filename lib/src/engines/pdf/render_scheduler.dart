import 'dart:async';

import '../../api/cancellation.dart';
import '../../api/tiles.dart';

/// Runs tile renders for one document, at most [maxConcurrent] at a time, the
/// most urgent first.
///
/// The viewer's own scheduler also limits in-flight requests to
/// `maxConcurrentRenders`, but engines see requests from several callers
/// (thumbnails, prefetch) and priorities change while a request waits, so the
/// order is decided here as well, in Dart, before anything reaches the native
/// side. That keeps the native queue shallow and makes cancelling a waiting
/// request free.
final class RenderScheduler {
  RenderScheduler({required this.maxConcurrent}) : assert(maxConcurrent > 0);

  final int maxConcurrent;

  final List<_Entry> _queue = [];
  int _running = 0;
  int _seq = 0;

  /// Requests waiting for a slot.
  int get queued => _queue.length;

  /// Requests holding a slot.
  int get running => _running;

  /// Lower is more urgent.
  static int rankOf(TilePriority priority, {bool background = false}) {
    final rank = switch (priority) {
      TilePriority.visible => 0,
      TilePriority.nearby => 1,
      TilePriority.prefetch => 2,
      TilePriority.thumbnail => 3,
    };
    // Speculative work never outranks what the user is looking at.
    return background && rank < 2 ? 2 : rank;
  }

  /// Queues [task]. It starts when a slot is free and no more urgent request
  /// waits (ties: first come, first served).
  ///
  /// When [cancel] fires while the request waits it is dropped; when it fires
  /// while [task] runs, [abortRunning] is called (to ask the native side to
  /// stop) and the returned future completes with
  /// [OperationCancelledException] at once. The slot is released when [task]
  /// itself finishes, so native concurrency stays bounded.
  Future<T> submit<T>({
    required int rank,
    required Future<T> Function() task,
    CancellationToken? cancel,
    void Function()? abortRunning,
  }) {
    cancel?.throwIfCancelled();
    final completer = Completer<T>();
    final entry = _Entry(rank, _seq++);
    void Function()? removeListener;

    entry.start = () async {
      try {
        final value = await task();
        if (!completer.isCompleted) completer.complete(value);
      } catch (error, stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      }
    };
    entry.abandon = (error) {
      if (!completer.isCompleted) completer.completeError(error);
    };

    removeListener = cancel?.addListener(() {
      if (completer.isCompleted) return;
      if (entry.started) {
        try {
          abortRunning?.call();
        } catch (_) {
          // Aborting is best effort.
        }
      } else {
        _queue.remove(entry);
      }
      completer.completeError(const OperationCancelledException());
    });

    _queue.add(entry);
    _pump();
    return completer.future.whenComplete(() => removeListener?.call());
  }

  /// Fails every waiting request with [error]. Running requests are left to
  /// finish.
  void drain(Object error) {
    final waiting = List<_Entry>.of(_queue);
    _queue.clear();
    for (final e in waiting) {
      e.abandon(error);
    }
  }

  void _pump() {
    while (_running < maxConcurrent && _queue.isNotEmpty) {
      var best = 0;
      for (var i = 1; i < _queue.length; i++) {
        if (_queue[i].before(_queue[best])) best = i;
      }
      final entry = _queue.removeAt(best);
      entry.started = true;
      _running++;
      entry.start().whenComplete(() {
        _running--;
        _pump();
      });
    }
  }
}

final class _Entry {
  _Entry(this.rank, this.seq);

  final int rank;
  final int seq;
  bool started = false;
  late Future<void> Function() start;
  late void Function(Object error) abandon;

  bool before(_Entry other) =>
      rank != other.rank ? rank < other.rank : seq < other.seq;
}
