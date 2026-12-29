import 'dart:async';

import 'package:flutter/scheduler.dart';

import '../../../support/next_task.dart';

/// Runs UI-isolate work in small slices, one per event-loop task, so a burst
/// of tiles or a long pagination never blocks a frame.
abstract final class UiScheduler {
  /// Called with the duration of every slice run through [run] (tests use it
  /// to assert that no UI-isolate task exceeds the frame budget).
  static void Function(String label, Duration duration)? debugObserver;

  /// The time one slice may keep the UI isolate busy.
  static const Duration sliceBudget = Duration(milliseconds: 4);

  /// Runs [task] as a scheduled task.
  ///
  /// `Priority.animation` keeps tiles flowing during scroll animations (lower
  /// priorities are held back while an animation runs). On the web such tasks
  /// skip the scheduler: see below. Without a Flutter binding the task runs on
  /// the event loop.
  static Future<T> run<T>(
    T Function() task, {
    String label = 'office',
    Priority priority = Priority.animation,
  }) {
    T timed() {
      final observer = debugObserver;
      if (observer == null) return task();
      final sw = Stopwatch()..start();
      try {
        return task();
      } finally {
        observer(label, sw.elapsed);
      }
    }

    SchedulerBinding? binding;
    try {
      binding = SchedulerBinding.instance;
    } catch (_) {
      binding = null;
    }
    if (binding == null) return Future<T>(timed);
    // Every tile costs one of these hand-overs, so on the web their delay sets
    // how fast a fast scroll fills in. `scheduleTask` gave about 110 tiles a
    // second in Chrome, a message hop about 190.
    if (priority == Priority.animation) {
      final turn = nextTask();
      if (turn != null) return turn.then((_) => timed());
    }
    return binding.scheduleTask<T>(timed, priority, debugLabel: label);
  }

  /// Yields to the event loop (so frames and input run) when the time since
  /// [started] exceeds [sliceBudget]. Returns the new stopwatch epoch.
  static Future<void> yieldIfNeeded(Stopwatch started) async {
    if (started.elapsed < sliceBudget) return;
    await Future<void>.delayed(Duration.zero);
    started
      ..reset()
      ..start();
  }
}
