import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/paint/ui_scheduler.dart';
import 'package:office_viewer/src/support/next_task.dart';

void main() {
  test('only the web hands over outside the scheduler', () async {
    final turn = nextTask();
    expect(turn != null, kIsWeb);
    await turn;
  });

  // The web path does not need frames to be pumped, so a plain test can await
  // it. Elsewhere the scheduler path is covered by the widget tests.
  test('web tasks run in order, later, and report their errors', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final ran = <int>[];
    final first = UiScheduler.run(() => ran.add(1));
    final second = UiScheduler.run<void>(() => throw StateError('boom'));
    final third = UiScheduler.run(() => ran.add(3));
    expect(ran, isEmpty);
    await expectLater(second, throwsStateError);
    await first;
    await third;
    expect(ran, [1, 3]);
  }, skip: kIsWeb ? false : 'web only');
}
