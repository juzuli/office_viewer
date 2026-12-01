import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

String _describe(OfficeError e) => switch (e) {
  IncorrectPasswordError() => 'incorrect-password',
  PasswordRequiredError() => 'password',
  EncryptionUnsupportedError() => 'encryption',
  FormatMismatchError() => 'mismatch',
  UnsupportedFormatError() => 'unsupported',
  CorruptDocumentError() => 'corrupt',
  ResourceLimitError() => 'limit',
  EngineUnavailableError() => 'unavailable',
  UnexpectedEngineError() => 'unexpected',
};

void main() {
  group('error hierarchy', () {
    test('IncorrectPasswordError extends PasswordRequiredError', () {
      const e = IncorrectPasswordError();
      expect(e, isA<PasswordRequiredError>());
      expect(e, isA<OfficeError>());
      expect(e.message, isNotEmpty);
    });

    test('Encryption and mismatch errors are unsupported-format errors', () {
      const enc = EncryptionUnsupportedError('IRM');
      const mismatch = FormatMismatchError('x', actual: OfficeFormat.pdf);
      expect(enc, isA<UnsupportedFormatError>());
      expect(mismatch, isA<UnsupportedFormatError>());
      expect(mismatch.actual, OfficeFormat.pdf);
    });

    test('a sealed switch over OfficeError is exhaustive and picks the most specific', () {
      final errors = <OfficeError, String>{
        const IncorrectPasswordError(): 'incorrect-password',
        const PasswordRequiredError(): 'password',
        const EncryptionUnsupportedError('e'): 'encryption',
        const FormatMismatchError('m', actual: OfficeFormat.doc): 'mismatch',
        const UnsupportedFormatError('u'): 'unsupported',
        const CorruptDocumentError('c'): 'corrupt',
        const ResourceLimitError('r'): 'limit',
        const EngineUnavailableError('n'): 'unavailable',
        UnexpectedEngineError(StateError('s'), StackTrace.current):
            'unexpected',
      };
      errors.forEach((e, expected) => expect(_describe(e), expected));
    });

    test('toString names the runtime type and message', () {
      expect(
        const CorruptDocumentError('bad').toString(),
        'CorruptDocumentError: bad',
      );
      expect(const PasswordRequiredError().message, contains('password'));
    });
  });

  group('cause and stackTrace', () {
    test('are kept and default to null', () {
      expect(const CorruptDocumentError('x').cause, isNull);
      expect(const CorruptDocumentError('x').stackTrace, isNull);
      final st = StackTrace.current;
      final e = CorruptDocumentError('x', cause: 'root', stackTrace: st);
      expect(e.cause, 'root');
      expect(e.stackTrace, same(st));
    });

    test('UnexpectedEngineError keeps the foreign cause and stack', () {
      final st = StackTrace.current;
      const cause = FormatException('weird');
      final e = UnexpectedEngineError(cause, st, engineId: 'pdf');
      expect(e.cause, same(cause));
      expect(e.stackTrace, same(st));
      expect(e.message, contains('FormatException'));
      expect(e.message, contains('weird'));
      expect(e.message, startsWith('[pdf]'));
    });

    test('ResourceLimitError carries limit, actual and max', () {
      const e = ResourceLimitError(
        'too big',
        limit: 'maxBytes',
        actual: 9,
        max: 5,
      );
      expect(e.limit, 'maxBytes');
      expect(e.actual, 9);
      expect(e.max, 5);
    });
  });
}
