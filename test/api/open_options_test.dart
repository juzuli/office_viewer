import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

void main() {
  group('OpenOptions', () {
    test('defaults', () {
      const o = OpenOptions();
      expect(o.password, isNull);
      expect(o.maxBytes, 50 * 1024 * 1024);
      expect(o.maxBytes, OpenOptions.defaultMaxBytes);
      expect(o.cancel, same(CancellationToken.none));
      expect(o.onProgress, isNull);
    });

    test('toString redacts the password', () {
      const o = OpenOptions(password: 'hunter2');
      final text = o.toString();
      expect(text, isNot(contains('hunter2')));
      expect(text, contains('redacted'));
      expect(const OpenOptions().toString(), contains('password: null'));
      // Also through string interpolation and list/print paths.
      expect('$o', isNot(contains('hunter2')));
      expect([o].toString(), isNot(contains('hunter2')));
    });

    test('copyWith overrides, keeps and clears the password', () {
      final source = CancellationSource();
      void progress(double _) {}
      final o = OpenOptions(password: 'a', maxBytes: 10, onProgress: progress);
      expect(o.copyWith(maxBytes: 20).password, 'a');
      expect(o.copyWith(maxBytes: 20).maxBytes, 20);
      expect(o.copyWith(password: 'b').password, 'b');
      expect(o.copyWith(clearPassword: true).password, isNull);
      expect(o.copyWith(cancel: source.token).cancel, same(source.token));
      expect(o.copyWith().onProgress, same(progress));
    });
  });
}
