import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/ooxml/opc/cfb_directory.dart';
import 'package:office_viewer/src/engines/office/ooxml/opc/encrypted_detector.dart';

import 'helpers/cfb_writer.dart';

Uint8List _encryptedCfb() => buildCfb([
  ('EncryptionInfo', 2),
  ('EncryptedPackage', 2),
  ('\u0006DataSpaces', 1),
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CFB directory reader', () {
    test('lists stream names from a synthetic container', () {
      final entries = readCfbDirectory(_encryptedCfb())!;
      expect(
        entries.map((e) => e.name),
        containsAll(['Root Entry', 'EncryptionInfo', 'EncryptedPackage']),
      );
      expect(cfbHasEncryptedPackage(entries), isTrue);
    });

    test('follows a multi-sector directory chain', () {
      final bytes = buildCfb([
        for (var i = 0; i < 9; i++) ('Stream$i', 2),
        ('EncryptionInfo', 2),
        ('EncryptedPackage', 2),
      ]);
      expect(cfbHasEncryptedPackage(readCfbDirectory(bytes)!), isTrue);
    });

    test('reads a real legacy .doc directory', () {
      final bytes = File('test/fixtures/office/legacy_sample.doc')
          .readAsBytesSync();
      final entries = readCfbDirectory(bytes)!;
      expect(entries.map((e) => e.name), contains('WordDocument'));
      expect(cfbHasEncryptedPackage(entries), isFalse);
    });

    test('rejects truncated, looping and garbage input without hanging', () {
      final good = _encryptedCfb();
      expect(readCfbDirectory(Uint8List.sublistView(good, 0, 300)), isNull);
      expect(readCfbDirectory(Uint8List.sublistView(good, 0, 1100)), isNull);
      expect(
        readCfbDirectory(buildCfb([('A', 2)], loopDirectory: true)),
        isNull,
      );
      final badShift = Uint8List.fromList(good)..[30] = 20;
      expect(readCfbDirectory(badShift), isNull);
      final badFirstDir = Uint8List.fromList(good)
        ..buffer.asByteData().setUint32(48, 0x7FFFFFF, Endian.little);
      expect(readCfbDirectory(badFirstDir), isNull);
      expect(readCfbDirectory(Uint8List(2048)), isNull);
    });
  });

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

    test('legacy .doc → UnsupportedFormatError', () {
      final bytes = File('test/fixtures/office/legacy_sample.doc')
          .readAsBytesSync();
      expect(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(bytes, fileName: 'a.doc'),
        ),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });
  });
}
