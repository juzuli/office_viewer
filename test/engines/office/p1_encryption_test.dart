import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/ooxml/opc/encrypted_detector.dart';

import 'helpers/cfb_writer.dart';

Uint8List _encryptedCfb() => buildCfb([
  ('EncryptionInfo', 2),
  ('EncryptedPackage', 2),
  ('\u0006DataSpaces', 1),
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('detectEncryption', () {
    test('CFB with EncryptionInfo + EncryptedPackage is encrypted OOXML', () {
      final d = detectEncryption(_encryptedCfb());
      expect(d.encrypted, isTrue);
      expect(d.legacyOle, isFalse);
    });

    test('plain legacy CFB stays legacy', () {
      final bytes = File('test/fixtures/office/legacy_sample.doc')
          .readAsBytesSync();
      final d = detectEncryption(bytes);
      expect(d.encrypted, isFalse);
      expect(d.legacyOle, isTrue);
    });

    test('only one of the two streams is not encrypted OOXML', () {
      final d = detectEncryption(buildCfb([('EncryptionInfo', 2)]));
      expect(d.encrypted, isFalse);
      expect(d.legacyOle, isTrue);
    });
  });

  group('OfficeSuiteEngine encrypted / legacy', () {
    test('password-protected OOXML → PasswordRequiredError', () {
      expect(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(_encryptedCfb(), fileName: 'secret.docx'),
        ),
        throwsA(isA<PasswordRequiredError>()),
      );
    });

    test('legacy .ppt → UnsupportedFormatError (its reader comes later)', () {
      final bytes = File('test/fixtures/legacy/sample.ppt').readAsBytesSync();
      expect(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(bytes, fileName: 'a.ppt'),
        ),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('legacy .doc opens (pure-Dart DOC reader)', () async {
      final bytes = File('test/fixtures/office/legacy_sample.doc')
          .readAsBytesSync();
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(bytes, fileName: 'a.doc'),
      );
      expect(h.format, OfficeFormat.doc);
      await h.close();
    });
  });
}
