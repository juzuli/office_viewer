import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

const _src = DocumentSource.file('report.docx');

OfficeDocumentController _controller(FakeOfficeEngine engine) =>
    OfficeDocumentController(registry: OfficeEngineRegistry(engines: [engine]));

/// Records every status the controller publishes.
List<OfficeLoadStatus> _record(OfficeDocumentController c) {
  final seen = <OfficeLoadStatus>[c.status];
  c.statusListenable.addListener(() => seen.add(c.status));
  return seen;
}

void main() {
  group('status transitions', () {
    test('idle -> loading -> ready', () async {
      final c = _controller(
        FakeOfficeEngine(
          partCount: 2,
          openDelay: const Duration(milliseconds: 5),
        ),
      );
      addTearDown(c.dispose);
      final seen = _record(c);
      expect(c.status, isA<LoadIdle>());
      expect(c.state, OfficeLoadState.idle);
      final load = c.load(_src);
      expect(c.status, isA<LoadLoading>());
      expect(c.state, OfficeLoadState.loading);
      await load;
      expect(seen.map((s) => s.runtimeType), [
        LoadIdle,
        LoadLoading,
        LoadReady,
      ]);
      final ready = c.status as LoadReady;
      expect(ready.handle, same(c.handle));
      expect(c.state, OfficeLoadState.ready);
      expect(c.parts, hasLength(2));
    });

    test('failure -> LoadFailed carrying the typed error', () async {
      final c = _controller(
        FakeOfficeEngine(openError: const CorruptDocumentError('bad')),
      );
      addTearDown(c.dispose);
      await c.load(_src);
      final failed = c.status as LoadFailed;
      expect(failed.error, isA<CorruptDocumentError>());
      expect(c.error, same(failed.error));
      expect(c.state, OfficeLoadState.failed);
      expect(c.handle, isNull);
      expect(c.parts, isEmpty);
    });

    test('progress from the engine shows up as LoadLoading.progress', () async {
      final c = _controller(_ProgressEngine());
      addTearDown(c.dispose);
      final fractions = <double?>[];
      c.statusListenable.addListener(() {
        final s = c.status;
        if (s is LoadLoading) fractions.add(s.progress);
      });
      final hostSaw = <double>[];
      await c.load(_src, options: OpenOptions(onProgress: hostSaw.add));
      expect(fractions, containsAllInOrder([null, 0.25, 0.75]));
      expect(hostSaw, [0.25, 0.75], reason: 'the host callback still fires');
    });

    test('a new load while ready detaches the old handle first', () async {
      final engine = FakeOfficeEngine();
      final c = _controller(engine);
      addTearDown(c.dispose);
      await c.load(_src);
      final first = engine.handles.single;
      final seen = _record(c);
      final second = c.load(const DocumentSource.file('b.docx'));
      expect(c.status, isA<LoadLoading>());
      expect(c.handle, isNull);
      expect(c.parts, isEmpty);
      await second;
      expect(seen.map((s) => s.runtimeType), [
        LoadReady,
        LoadLoading,
        LoadReady,
      ]);
      expect(first.isClosed, isTrue);
    });

    test('unload returns to idle and closes the handle', () async {
      final engine = FakeOfficeEngine();
      final c = _controller(engine);
      addTearDown(c.dispose);
      await c.load(_src, initialPart: 1);
      c.unload();
      expect(c.status, isA<LoadIdle>());
      expect(c.currentPart, 0);
      expect(c.parts, isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(engine.handles.single.isClosed, isTrue);
      await c.reload(); // nothing to reload
      expect(c.status, isA<LoadIdle>());
    });

    test('unload cancels a load in flight', () async {
      final engine = FakeOfficeEngine(
        openDelay: const Duration(milliseconds: 50),
      );
      final c = _controller(engine);
      addTearDown(c.dispose);
      final load = c.load(_src);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      c.unload();
      await load;
      expect(c.status, isA<LoadIdle>());
    });

    test('a host cancellation token ends in idle, not an error', () async {
      final c = _controller(
        FakeOfficeEngine(openDelay: const Duration(milliseconds: 50)),
      );
      addTearDown(c.dispose);
      final source = CancellationSource();
      final load = c.load(_src, options: OpenOptions(cancel: source.token));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      source.cancel();
      await load;
      expect(c.status, isA<LoadIdle>());
    });

    test('reload reopens the source and keeps the reading position', () async {
      final engine = FakeOfficeEngine(partCount: 5);
      final c = _controller(engine);
      addTearDown(c.dispose);
      await c.load(_src);
      c.goToPart(3);
      c.setZoom(const ZoomLevel.percent(200));
      await c.reload();
      expect(engine.openCount, 2);
      expect(c.currentPart, 3);
      expect(c.zoom.level, isA<ZoomPercent>());
      expect(c.zoom.percent, closeTo(200, 1));
    });

    test('reload after a failure retries', () async {
      var fail = true;
      final engine = _FlipEngine(() => fail);
      final c = _controller(engine);
      addTearDown(c.dispose);
      await c.load(_src);
      expect(c.status, isA<LoadFailed>());
      fail = false;
      await c.reload();
      expect(c.status, isA<LoadReady>());
    });

    test(
      'initialPart, initialZoom and restore are applied once ready',
      () async {
        final c = _controller(FakeOfficeEngine(partCount: 6));
        addTearDown(c.dispose);
        await c.load(
          _src,
          initialPart: 4,
          initialZoom: const ZoomLevel.percent(150),
        );
        expect(c.currentPart, 4);
        expect(c.zoom.percent, closeTo(150, 1));

        await c.load(
          _src,
          restore: const OfficeViewState(part: 2, zoom: ZoomLevel.percent(125)),
        );
        expect(c.currentPart, 2);
        expect(c.zoom.percent, closeTo(125, 1));
        // An explicit argument beats restore.
        await c.load(
          _src,
          initialPart: 5,
          restore: const OfficeViewState(part: 2),
        );
        expect(c.currentPart, 5);
      },
    );

    test('an initialPart past the end clamps to the last part', () async {
      final c = _controller(FakeOfficeEngine(partCount: 3));
      addTearDown(c.dispose);
      await c.load(_src, initialPart: 99);
      expect(c.currentPart, 2);
    });

    test('the aggregate ChangeNotifier also fires', () async {
      final c = _controller(FakeOfficeEngine());
      addTearDown(c.dispose);
      var notified = 0;
      c.addListener(() => notified++);
      await c.load(_src);
      expect(notified, greaterThanOrEqualTo(2));
    });
  });

  group('password flow', () {
    late FakeOfficeEngine engine;
    late OfficeDocumentController c;

    setUp(() {
      engine = FakeOfficeEngine(requiredPassword: 'sesame', partCount: 2);
      c = _controller(engine);
    });
    tearDown(() => c.dispose());

    test('a protected document asks for a password', () async {
      await c.load(_src);
      final needed = c.status as LoadPasswordNeeded;
      expect(needed.attempts, 0);
      expect(needed.previousAttemptFailed, isFalse);
      expect(needed.error, isA<PasswordRequiredError>());
      expect(c.state, OfficeLoadState.passwordNeeded);
      expect(c.error, same(needed.error));
      expect(c.handle, isNull);
    });

    test('a wrong password keeps asking, counting attempts', () async {
      await c.load(_src);
      await c.unlock('wrong');
      var needed = c.status as LoadPasswordNeeded;
      expect(needed.previousAttemptFailed, isTrue);
      expect(needed.attempts, 1);
      expect(needed.error, isA<IncorrectPasswordError>());
      await c.unlock('still wrong');
      needed = c.status as LoadPasswordNeeded;
      expect(needed.attempts, 2);
    });

    test('the right password opens the document', () async {
      await c.load(_src, initialPart: 1);
      await c.unlock('wrong');
      await c.unlock('sesame');
      expect(c.status, isA<LoadReady>());
      expect(c.parts, hasLength(2));
      expect(
        c.currentPart,
        1,
        reason: 'the requested position survives the prompt',
      );
      expect(engine.passwordAttempts, [null, 'wrong', 'sesame']);
    });

    test('a password passed to load counts as an attempt', () async {
      await c.load(_src, options: const OpenOptions(password: 'nope'));
      final needed = c.status as LoadPasswordNeeded;
      expect(needed.attempts, 1);
      expect(needed.previousAttemptFailed, isTrue);
      await c.load(_src, options: const OpenOptions(password: 'sesame'));
      expect(c.status, isA<LoadReady>());
    });

    test('the password is not remembered: reload asks again', () async {
      await c.load(_src);
      await c.unlock('sesame');
      expect(c.status, isA<LoadReady>());
      await c.reload();
      expect(c.status, isA<LoadPasswordNeeded>());
      expect(engine.passwordAttempts.last, isNull);
    });

    test('cancelUnlock fails with a retryable PasswordRequiredError', () async {
      await c.load(_src);
      c.cancelUnlock();
      final failed = c.status as LoadFailed;
      expect(failed.error, isA<PasswordRequiredError>());
      await c.reload();
      expect(c.status, isA<LoadPasswordNeeded>());
      c.cancelUnlock();
      c.cancelUnlock(); // no-op outside the prompt
      expect(c.status, isA<LoadFailed>());
    });

    test('an empty password is an attempt like any other', () async {
      await c.load(_src);
      await c.unlock('');
      final needed = c.status as LoadPasswordNeeded;
      expect(needed.attempts, 1);
      expect(needed.previousAttemptFailed, isTrue);
      expect(engine.passwordAttempts.last, '');
    });

    test('unlock outside the prompt does nothing', () async {
      await c.unlock('x');
      expect(c.status, isA<LoadIdle>());
      expect(engine.openCount, 0);
      await c.load(_src);
      await c.unlock('sesame');
      await c.unlock('again');
      expect(engine.openCount, 2);
    });

    test('a password in OpenOptions never appears in the logged options', () {
      expect(
        const OpenOptions(password: 'sesame').toString(),
        isNot(contains('sesame')),
      );
    });
  });
}

class _ProgressEngine extends FakeOfficeEngine {
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    options.onProgress?.call(0.25);
    await Future<void>.delayed(Duration.zero);
    options.onProgress?.call(0.75);
    return super.open(source, options: options);
  }
}

class _FlipEngine extends FakeOfficeEngine {
  _FlipEngine(this.failing);
  final bool Function() failing;
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    if (failing()) throw const CorruptDocumentError('flaky');
    return super.open(source, options: options);
  }
}
