/// A hand-over to the next event-loop task that does not wait on a timer.
///
/// `nextTask()` returns null where there is nothing to gain over the Flutter
/// scheduler.
library;

export 'next_task_io.dart' if (dart.library.js_interop) 'next_task_web.dart';
