// Security handler: known-answer vectors, independently produced fixtures
// (Quartz/PDFKit RC4, and AES-128 / AES-256 R5 / R6 files written by
// gen_encrypted.py and unlocked by PDFKit), password rules and errors.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/api/links.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/security/aes.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/security/rc4.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/security/sasl_prep.dart';
import 'package:office_viewer/src/errors.dart';

import 'support/corpus.dart';

Uint8List _hex(String h) => Uint8List.fromList([
  for (var i = 0; i < h.length; i += 2)
    int.parse(h.substring(i, i + 2), radix: 16),
]);

String _toHex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('known answers', () {
    test('RC4 (RFC 6229 style vectors)', () {
      expect(
        _toHex(
          rc4(
            Uint8List.fromList(utf8.encode('Key')),
            Uint8List.fromList(utf8.encode('Plaintext')),
          ),
        ),
        'bbf316e8d940af0ad3',
      );
      expect(
        _toHex(
          rc4(
            Uint8List.fromList(utf8.encode('Wiki')),
            Uint8List.fromList(utf8.encode('pedia')),
          ),
        ),
        '1021bf0420',
      );
      expect(
        _toHex(
          rc4(
            Uint8List.fromList(utf8.encode('Secret')),
            Uint8List.fromList(utf8.encode('Attack at dawn')),
          ),
        ),
        '45a01f645fc35b383552544b9bf5',
      );
    });

    test('AES-128-CBC (NIST SP 800-38A F.2.1/F.2.2)', () {
      final key = _hex('2b7e151628aed2a6abf7158809cf4f3c');
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      final pt = _hex(
        '6bc1bee22e409f96e93d7e117393172a'
        'ae2d8a571e03ac9c9eb76fac45af8e51',
      );
      final ct = _hex(
        '7649abac8119b246cee98e9b12e9197d'
        '5086cb9b507219ee95db113a917678b2',
      );
      expect(aesCbcNoPad(key, iv, pt, encrypt: true), ct);
      expect(aesCbcNoPad(key, iv, ct, encrypt: false), pt);
    });

    test('AES-256-CBC (NIST SP 800-38A F.2.5)', () {
      final key = _hex(
        '603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4',
      );
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      final pt = _hex('6bc1bee22e409f96e93d7e117393172a');
      final ct = _hex('f58c4c04d6e5f1ba779eabfb5f7bfbd6');
      expect(aesCbcNoPad(key, iv, pt, encrypt: true), ct);
    });

    test('PDF AES strips IV and PKCS#5 padding; tolerates garbage', () {
      final key = _hex('2b7e151628aed2a6abf7158809cf4f3c');
      final iv = _hex('000102030405060708090a0b0c0d0e0f');
      // "abc" + 13 bytes of 0x0d padding.
      final padded = Uint8List.fromList([
        ...utf8.encode('abc'),
        ...List.filled(13, 13),
      ]);
      final enc = aesCbcNoPad(key, iv, padded, encrypt: true);
      expect(
        utf8.decode(pdfAesDecrypt(key, Uint8List.fromList([...iv, ...enc]))),
        'abc',
      );
      expect(pdfAesDecrypt(key, Uint8List(5)), isEmpty);
    });

    test('SASLprep maps spaces and drops soft hyphens', () {
      expect(saslPrep('a b'), 'a b');
      expect(saslPrep('ab­c‍'), 'abc');
      expect(saslPrep('Ａﬁ'), 'Afi');
    });
  });

  final passwords = loadPasswords();
  final enc = (jsonDecode(
    File('$corpusDir/enc_passwords.json').readAsStringSync(),
  ) as Map).cast<String, dynamic>();

  group('RC4 fixtures from Quartz and PDFKit', () {
    final expected = loadExpected();
    for (final name in const [
      'quartz_encrypted_rc4_40.pdf',
      'quartz_encrypted_rc4_128.pdf',
      'pdfkit_encrypted_user.pdf',
      'pdfkit_encrypted_cjk.pdf',
    ]) {
      test('$name: right, wrong and missing password', () {
        final bytes = readCorpus(name);
        final d = DartPdfDocument.open(bytes, password: passwords[name]);
        expect(d.isEncrypted, isTrue);
        final ref = ((expected[name] as Map)['pages'] as List).first as Map;
        expect(d.text(0).text.replaceAll('\n', ''), isNotEmpty);
        expect(
          d.text(0).text.replaceAll(RegExp(r'\s'), '').length,
          greaterThan(
            (ref['text'] as String).replaceAll(RegExp(r'\s'), '').length * 0.9,
          ),
        );
        expect(
          () => DartPdfDocument.open(bytes, password: 'definitely-wrong'),
          throwsA(isA<IncorrectPasswordError>()),
        );
        expect(
          () => DartPdfDocument.open(bytes),
          throwsA(
            isA<PasswordRequiredError>().having(
              (e) => e is IncorrectPasswordError,
              'is the wrong-password subtype',
              isFalse,
            ),
          ),
        );
      });
    }

    test('owner-only PDF opens without a prompt', () {
      final d = DartPdfDocument.open(
        readCorpus('pdfkit_encrypted_owner_only.pdf'),
      );
      expect(d.pageCount, greaterThan(0));
      expect(d.text(0).text, isNotEmpty);
      expect(d.isEncrypted, isTrue);
      expect(d.permissions, isNotNull);
    });

    test('the owner password also opens a user-password file', () {
      final d = DartPdfDocument.open(
        readCorpus('pdfkit_encrypted_user.pdf'),
        password: 'owner-secret',
      );
      expect(d.text(0).text, startsWith('Images'));
    });
  });

  group('AES and RC4 revisions (gen_encrypted.py, unlocked by PDFKit)', () {
    final files =
        enc.keys
            .where((k) => !k.contains('pubsec') && !k.contains('unknown'))
            .toList()
          ..sort();
    for (final name in files) {
      final user = (enc[name] as Map)['user'] as String;
      final owner = (enc[name] as Map)['owner'] as String;
      test('$name: text, URI, Info', () {
        final bytes = readCorpus(name);
        final d = DartPdfDocument.open(
          bytes,
          password: user.isEmpty ? null : user,
        );
        expect(d.text(0).text, 'Secret page text');
        expect(d.info['Title'], 'Encrypted Title');
        expect(d.info['Producer'], 'gen_encrypted.py');
        final l = d.links(0).single;
        expect(
          (l.target as UriTarget).uri,
          Uri.parse('https://example.com/secret'),
        );
        // The owner password opens it too.
        final d2 = DartPdfDocument.open(bytes, password: owner);
        expect(d2.text(0).text, 'Secret page text');
        if (user.isNotEmpty) {
          expect(
            () => DartPdfDocument.open(bytes, password: 'nope'),
            throwsA(isA<IncorrectPasswordError>()),
          );
          expect(
            () => DartPdfDocument.open(bytes),
            throwsA(isA<PasswordRequiredError>()),
          );
        }
      });
    }
  });

  group('unsupported handlers', () {
    for (final name in const ['enc_pubsec.pdf', 'enc_unknown_handler.pdf']) {
      test('$name -> EncryptionUnsupportedError', () {
        expect(
          () => DartPdfDocument.open(readCorpus(name)),
          throwsA(isA<EncryptionUnsupportedError>()),
        );
      });
    }
  });

  test('copy permission bit is exposed', () {
    final d = DartPdfDocument.open(
      readCorpus('enc_aesv2_user.pdf'),
      password: 'aes-user',
    );
    // P = -44 has bit 5 (copy) set.
    expect(d.permissions, -44);
    expect(d.canCopyText, isTrue);
    final plain = DartPdfDocument.open(readCorpus('chrome_single_tiny.pdf'));
    expect(plain.isEncrypted, isFalse);
    expect(plain.permissions, isNull);
  });
}
