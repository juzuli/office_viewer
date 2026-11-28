import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

void main() {
  group('CancellationSource / CancellationToken', () {
    test(
      'starts uncancelled; cancel flips the token and fires listeners once',
      () async {
        final source = CancellationSource();
        final token = source.token;
        var fired = 0;
        token.addListener(() => fired++);
        expect(token.isCancelled, isFalse);
        expect(source.isCancelled, isFalse);
        token.throwIfCancelled(); // no throw

        source.cancel('because');
        source.cancel(); // idempotent
        expect(token.isCancelled, isTrue);
        expect(fired, 1);
        await token.whenCancelled; // completes
        expect(
          token.throwIfCancelled,
          throwsA(
            isA<OperationCancelledException>().having(
              (e) => e.reason,
              'reason',
              'because',
            ),
          ),
        );
      },
    );

    test(
      'addListener on a cancelled token still fires; unregister works',
      () async {
        final source = CancellationSource();
        final unregistered = <int>[];
        final remove = source.token.addListener(() => unregistered.add(1));
        remove();
        source.cancel();
        expect(unregistered, isEmpty);

        var late = 0;
        source.token.addListener(() => late++);
        await Future<void>.delayed(Duration.zero);
        expect(late, 1);
      },
    );

    test('a throwing listener does not stop the others', () {
      final source = CancellationSource();
      var ran = false;
      source.token.addListener(() => throw StateError('bad listener'));
      source.token.addListener(() => ran = true);
      source.cancel();
      expect(ran, isTrue);
    });

    test('none never fires', () async {
      expect(CancellationToken.none.isCancelled, isFalse);
      CancellationToken.none.throwIfCancelled();
      var completed = false;
      unawaited(
        CancellationToken.none.whenCancelled.then((_) => completed = true),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(completed, isFalse);
      expect(CancellationToken.none.addListener(() {}), isA<void Function()>());
    });

    test('linked sources follow their parent and can cancel on their own', () {
      final parent = CancellationSource();
      final child = CancellationSource.linked(parent.token);
      final other = CancellationSource.linked(parent.token);
      other.cancel();
      expect(other.token.isCancelled, isTrue);
      expect(
        parent.token.isCancelled,
        isFalse,
        reason: 'child does not cancel parent',
      );
      expect(child.token.isCancelled, isFalse);
      parent.cancel('stop');
      expect(child.token.isCancelled, isTrue);

      final afterwards = CancellationSource.linked(parent.token);
      expect(afterwards.token.isCancelled, isTrue);
    });

    test('OperationCancelledException is not an OfficeError', () {
      const e = OperationCancelledException('x');
      expect(e, isNot(isA<OfficeError>()));
      expect(e.toString(), contains('x'));
      expect(
        const OperationCancelledException().toString(),
        'OperationCancelledException',
      );
    });
  });
}
