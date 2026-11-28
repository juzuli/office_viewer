import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/crypto/agile.dart';
import 'package:office_viewer/src/engines/office/crypto/encryption_info.dart';
import 'package:office_viewer/src/engines/office/crypto/key_derivation.dart';
import 'package:office_viewer/src/engines/office/crypto/ooxml_decrypt.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';

import '../helpers/cfb_writer.dart';
import '../helpers/office_encryptors.dart';
import '../helpers/ooxml_zip.dart';

Uint8List _docx([String text = 'Secret text']) =>
    docxOf(body: '<w:p><w:r><w:t>$text</w:t></w:r></w:p>');

Uint8List _xlsx() => xlsxOf(
  sheetXml: xlsxSheet(
    '<row r="1"><c r="A1" t="inlineStr"><is><t>Quarterly</t></is></c>'
    '<c r="B1"><v>42</v></c></row>',
  ),
);

Future<OpenOutcome> _run(Uint8List bytes, String name, {String? password}) =>
    runOpenPipeline(
      OpenJob(
        source: DocumentSource.bytes(bytes, fileName: name),
        limits: ResourceLimits.defaults,
        maxBytes: OpenOptions.defaultMaxBytes,
        password: password,
      ),
    );

String _firstText(OpenSuccess s) {
  final p = s.docx!.body.first as DocParagraph;
  return p.runs.map((r) => r.text).join();
}

/// [enc] with the `spinCount` in its descriptor replaced (the key is then not
/// the right one, which is fine for limit and cancellation tests).
void _claimSpinCount(AgileEncrypted enc, int spin) {
  final xml = utf8
      .decode(enc.info.sublist(8))
      .replaceAll(RegExp(r'spinCount="\d+"'), 'spinCount="$spin"');
  enc.info = Uint8List.fromList([
    ...enc.info.sublist(0, 8),
    ...utf8.encode(xml),
  ]);
}

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('primitives', () {
    test('RC4 known answer (Key / Plaintext)', () {
      final out = Rc4.process(
        utf8.encode('Key'),
        Uint8List.fromList(utf8.encode('Plaintext')),
      );
      expect(_hex(out), 'bbf316e8d940af0ad3');
    });

    test('AES-ECB and AES-CBC known answers (FIPS-197 / SP 800-38A)', () {
      final key = Uint8List.fromList([for (var i = 0; i < 16; i++) i]);
      final plain = Uint8List.fromList([for (var i = 0; i < 16; i++) i * 0x11]);
      expect(
        _hex(aesEcb(key, plain, encrypt: true)),
        '69c4e0d86a7b0430d8cdb78070b4c55a',
      );
      final key2 = Uint8List.fromList([
        0x2b, 0x7e, 0x15, 0x16, 0x28, 0xae, 0xd2, 0xa6, //
        0xab, 0xf7, 0x15, 0x88, 0x09, 0xcf, 0x4f, 0x3c,
      ]);
      final iv = Uint8List.fromList([for (var i = 0; i < 16; i++) i]);
      final pt = Uint8List.fromList([
        0x6b, 0xc1, 0xbe, 0xe2, 0x2e, 0x40, 0x9f, 0x96, //
        0xe9, 0x3d, 0x7e, 0x11, 0x73, 0x93, 0x17, 0x2a,
      ]);
      expect(
        _hex(aesCbc(key2, iv, pt, encrypt: true)),
        '7649abac8119b246cee98e9b12e9197d',
      );
    });

    test('block stream equals per-block RC4 at any offset', () {
      Uint8List key(int block) => Uint8List.fromList([1, 2, 3, block & 255]);
      final data = Uint8List.fromList([for (var i = 0; i < 700; i++) i & 255]);
      final expected = Uint8List.fromList(data);
      for (var b = 0; b * 64 < 700; b++) {
        final from = b * 64;
        final to = (from + 64 < 700) ? from + 64 : 700;
        final ks = Rc4.process(key(b), Uint8List(to - from));
        for (var i = from; i < to; i++) {
          expected[i] ^= ks[i - from];
        }
      }
      final s = Rc4BlockStream(blockSize: 64, keyForBlock: key);
      final got = Uint8List.fromList(data);
      // Odd-sized slices.
      s.xorAt(got, 0, 100, 0);
      s.xorAt(got, 100, 300, 100);
      s.xorAt(got, 400, 300, 400);
      expect(got, expected);
      final again = Uint8List.fromList(data);
      s.xorAt(again, 0, 700, 0); // a backwards jump re-keys
      expect(again, expected);
    });

    test('iterated hash can be cancelled every 10 000 rounds', () {
      var polls = 0;
      expect(
        () => iteratedPasswordHash(
          OfficeHash.sha1,
          Uint8List(16),
          'pw',
          1000000,
          shouldCancel: () => ++polls == 3,
        ),
        throwsA(isA<KeyDerivationCancelled>()),
      );
      expect(polls, 3);
    });
  });

  group('Standard encryption', () {
    for (final bits in [128, 192, 256]) {
      test('AES-$bits: right password opens the DOCX', () async {
        final enc = encryptStandard(_docx(), 'S3cret!', keyBits: bits);
        final out = await _run(enc.cfb, 'a.docx', password: 'S3cret!');
        expect(out, isA<OpenSuccess>());
        final ok = out as OpenSuccess;
        expect(ok.format, OfficeFormat.docx);
        expect(_firstText(ok), 'Secret text');
      });
    }

    test('wrong password is IncorrectPasswordError', () async {
      final enc = encryptStandard(_docx(), 'right');
      final out = await _run(enc.cfb, 'a.docx', password: 'wrong');
      expect(out, isA<OpenFailure>());
      expect((out as OpenFailure).toError(), isA<IncorrectPasswordError>());
    });

    test('empty password counts as an attempt', () async {
      final enc = encryptStandard(_docx(), 'right');
      final out = await _run(enc.cfb, 'a.docx', password: '');
      expect((out as OpenFailure).toError(), isA<IncorrectPasswordError>());
    });

    test('no password: PasswordRequiredError for a docx', () async {
      final enc = encryptStandard(_docx(), 'right');
      final out = await _run(enc.cfb, 'a.docx');
      final err = (out as OpenFailure).toError();
      expect(err, isA<PasswordRequiredError>());
      expect(err, isNot(isA<IncorrectPasswordError>()));
    });

    test('a package that is not a zip after decryption is corrupt', () async {
      final enc = encryptStandard(
        Uint8List.fromList(utf8.encode('not a zip file at all')),
        'pw',
      );
      final out = await _run(enc.cfb, 'a.xlsx', password: 'pw');
      expect((out as OpenFailure).toError(), isA<CorruptDocumentError>());
    });

    test('version 3.2 header and an XLSX', () async {
      final enc = encryptStandard(_xlsx(), 'pw', versionMajor: 3);
      final out = await _run(enc.cfb, 'a.xlsx', password: 'pw');
      final ok = out as OpenSuccess;
      expect(ok.format, OfficeFormat.xlsx);
      expect(ok.sheets!.single.sheet.name, 'Sheet1');
    });

    test('declared size beyond the stream is rejected', () {
      final enc = encryptStandard(_docx(), 'pw');
      final bad = Uint8List.fromList(enc.package);
      bad.buffer.asByteData().setUint32(0, 1 << 20, Endian.little);
      expect(
        () => decryptOoxmlStreams(enc.info, bad, 'pw'),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('declared size beyond maxUncompressedBytes is a limit error', () {
      final enc = encryptStandard(_docx(), 'pw');
      final bad = Uint8List.fromList(enc.package);
      bad.buffer.asByteData().setUint32(0, 0x7FFFFFFF, Endian.little);
      expect(
        () => decryptOoxmlStreams(
          enc.info,
          bad,
          'pw',
          limits: const ResourceLimits(maxUncompressedBytes: 1 << 20),
        ),
        throwsA(isA<ResourceLimitError>()),
      );
    });

    test('RC4 Standard encryption is reported as unsupported', () async {
      final enc = encryptStandard(_docx(), 'pw', algIdOverride: 0x6801);
      final out = await _run(enc.cfb, 'a.docx', password: 'pw');
      expect((out as OpenFailure).toError(), isA<EncryptionUnsupportedError>());
    });
  });

  group('Agile encryption', () {
    for (final (hash, bits) in [
      ('SHA512', 256),
      ('SHA256', 256),
      ('SHA384', 192),
      ('SHA1', 128),
    ]) {
      test('$hash / AES-$bits opens', () async {
        final enc = encryptAgile(
          _docx('Agile $hash'),
          'pässword',
          hash: hash,
          keyBits: bits,
        );
        final out = await _run(enc.cfb, 'a.docx', password: 'pässword');
        expect(_firstText(out as OpenSuccess), 'Agile $hash');
      });
    }

    test('Office default spinCount (100000) works', () async {
      final enc = encryptAgile(_docx(), 'pw', spinCount: 100000);
      final out = await _run(enc.cfb, 'a.docx', password: 'pw');
      expect(out, isA<OpenSuccess>());
    });

    test('a package larger than one segment (multi-segment IVs)', () async {
      // Incompressible filler so the zip spans several 4096-byte segments.
      final blob = Uint8List.fromList([
        for (var i = 0; i < 30000; i++) (i * 2654435761 >> 7) & 255,
      ]);
      final docx = docxOf(
        body: '<w:p><w:r><w:t>Big</w:t></w:r></w:p>',
        extra: {'word/media/filler.bin': blob},
      );
      expect(docx.length, greaterThan(3 * 4096));
      final enc = encryptAgile(docx, 'pw', spinCount: 100);
      final out = await _run(enc.cfb, 'a.docx', password: 'pw');
      expect(_firstText(out as OpenSuccess), 'Big');
    });

    test('wrong password is IncorrectPasswordError, not integrity', () async {
      final enc = encryptAgile(_docx(), 'right');
      final out = await _run(enc.cfb, 'a.docx', password: 'wrong');
      expect((out as OpenFailure).toError(), isA<IncorrectPasswordError>());
    });

    test('a flipped ciphertext byte: integrity check failed', () async {
      final enc = encryptAgile(_docx(), 'pw');
      enc.package[enc.package.length - 20] ^= 0x01;
      final out = await _run(enc.cfb, 'a.docx', password: 'pw');
      final err = (out as OpenFailure).toError();
      expect(err, isA<CorruptDocumentError>());
      expect(err.message, 'integrity check failed');
    });

    test('with a wrong password the verifier fails first', () async {
      final enc = encryptAgile(_docx(), 'pw');
      enc.package[10] ^= 0x01;
      final bad = await _run(enc.cfb, 'a.docx', password: 'nope');
      expect((bad as OpenFailure).toError(), isA<IncorrectPasswordError>());
    });

    test('a descriptor without dataIntegrity still opens', () async {
      final enc = encryptAgile(_docx(), 'pw', integrity: false);
      final out = await _run(enc.cfb, 'a.docx', password: 'pw');
      expect(out, isA<OpenSuccess>());
    });

    test('spinCount above 10 000 000 is a resource limit error', () async {
      final enc = encryptAgile(_docx(), 'pw', spinCount: 10);
      _claimSpinCount(enc, 10000001);
      final out = await _run(enc.cfb, 'a.docx', password: 'pw');
      final err = (out as OpenFailure).toError();
      expect(err, isA<ResourceLimitError>());
      expect((err as ResourceLimitError).limit, 'spinCount');
    });

    test('extensible encryption (4.3) is unsupported', () async {
      final enc = encryptAgile(_docx(), 'pw', versionMinor: 3);
      final out = await _run(enc.cfb, 'a.docx', password: 'pw');
      expect((out as OpenFailure).toError(), isA<EncryptionUnsupportedError>());
    });

    test('a certificate key encryptor is unsupported', () {
      final enc = encryptAgile(_docx(), 'pw');
      final xml = utf8
          .decode(enc.info.sublist(8))
          .replaceAll('keyEncryptors/password', 'keyEncryptors/certificate');
      final info = Uint8List.fromList([
        ...enc.info.sublist(0, 8),
        ...utf8.encode(xml),
      ]);
      expect(
        () => parseEncryptionInfo(info),
        throwsA(isA<EncryptionUnsupportedError>()),
      );
    });

    test('damaged descriptors are typed errors', () {
      final enc = encryptAgile(_docx(), 'pw');
      final xml = utf8.decode(enc.info.sublist(8));
      Uint8List withXml(String x) =>
          Uint8List.fromList([...enc.info.sublist(0, 8), ...utf8.encode(x)]);
      var i = 0;
      for (final broken in [
        xml.replaceAll('saltSize="16"', 'saltSize="2"'),
        xml.replaceAll('keyBits="256"', 'keyBits="100"'),
        xml.replaceAll('blockSize="16"', 'blockSize="8"'),
        xml.replaceAll('hashAlgorithm="SHA512"', 'hashAlgorithm="MD2"'),
        xml.replaceAll('cipherAlgorithm="AES"', 'cipherAlgorithm="DES"'),
        xml.replaceAll('ChainingModeCBC', 'ChainingModeCFB'),
        xml.replaceAll('hashSize="64"', 'hashSize="20"'),
        xml.substring(0, xml.length ~/ 2),
        '<encryption/>',
      ]) {
        expect(
          () => parseEncryptionInfo(withXml(broken)),
          throwsA(isA<OfficeError>()),
          reason: 'variant ${i++}',
        );
      }
    });
  });

  group('VelvetSweatshop', () {
    test('an Agile XLSX encrypted with it opens without a password', () async {
      final enc = encryptAgile(_xlsx(), velvetSweatshop);
      final out = await _run(enc.cfb, 'book.xlsx');
      expect((out as OpenSuccess).format, OfficeFormat.xlsx);
    });

    test('also for a Standard package and an unnamed file', () async {
      final enc = encryptStandard(_xlsx(), velvetSweatshop);
      final out = await _run(enc.cfb, 'book');
      expect(out, isA<OpenSuccess>());
    });

    test('not tried for a .docx or .pptx name', () async {
      final enc = encryptAgile(_docx(), velvetSweatshop);
      final out = await _run(enc.cfb, 'a.docx');
      expect((out as OpenFailure).toError(), isA<PasswordRequiredError>());
    });

    test('another password still asks for one', () async {
      final enc = encryptAgile(_xlsx(), 'something else');
      final out = await _run(enc.cfb, 'book.xlsx');
      final err = (out as OpenFailure).toError();
      expect(err, isA<PasswordRequiredError>());
      expect(err, isNot(isA<IncorrectPasswordError>()));
    });
  });

  group('IRM / DRM', () {
    test('a rights-managed container is EncryptionUnsupportedError', () async {
      final bytes = buildCfbFile({
        '\u0006DataSpaces/DataSpaceMap': Uint8List(16),
        '\u0006DataSpaces/TransformInfo/DRMEncryptedTransform/\u0006Primary':
            Uint8List(16),
        'EncryptedPackage': Uint8List(16),
      });
      expect(sniffCfb(bytes), CfbKind.rightsManaged);
      final out = await _run(bytes, 'a.docx', password: 'x');
      expect((out as OpenFailure).toError(), isA<EncryptionUnsupportedError>());
    });
  });

  group('through the engine', () {
    test('open with the password; wrong and missing passwords throw', () async {
      final enc = encryptAgile(_docx(), 'pw');
      final engine = OfficeSuiteEngine();
      final h = await engine.open(
        DocumentSource.bytes(enc.cfb, fileName: 'a.docx'),
        options: const OpenOptions(password: 'pw'),
      );
      expect(h.format, OfficeFormat.docx);
      await h.close();
      await expectLater(
        engine.open(
          DocumentSource.bytes(enc.cfb, fileName: 'a.docx'),
          options: const OpenOptions(password: 'bad'),
        ),
        throwsA(isA<IncorrectPasswordError>()),
      );
      await expectLater(
        engine.open(DocumentSource.bytes(enc.cfb, fileName: 'a.docx')),
        throwsA(
          isA<PasswordRequiredError>().having(
            (e) => e is IncorrectPasswordError,
            'incorrect',
            false,
          ),
        ),
      );
    });

    test('cancelling an open kills the worker mid-derivation', () async {
      // spinCount 10 000 000 would take far longer than the test.
      final enc = encryptAgile(_docx(), 'pw', spinCount: 10);
      _claimSpinCount(enc, 10000000);
      final source = CancellationSource();
      final sw = Stopwatch()..start();
      final future = OfficeSuiteEngine().open(
        DocumentSource.bytes(enc.cfb, fileName: 'a.docx'),
        options: OpenOptions(password: 'pw', cancel: source.token),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      source.cancel();
      await expectLater(future, throwsA(isA<OperationCancelledException>()));
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
    });
  });

  group('EncryptionInfo parsing', () {
    test('truncated and unknown versions', () {
      expect(
        () => parseEncryptionInfo(Uint8List(3)),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(
        () => parseEncryptionInfo(
          Uint8List.fromList([9, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ),
        throwsA(isA<EncryptionUnsupportedError>()),
      );
      expect(
        () => parseEncryptionInfo(
          Uint8List.fromList([4, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ),
        throwsA(isA<EncryptionUnsupportedError>()),
      );
    });

    test('Standard header: bad header size and truncation', () {
      final enc = encryptStandard(_docx(), 'pw');
      final good = enc.info;
      expect(parseEncryptionInfo(good), isA<StandardEncryptionInfo>());
      final big = Uint8List.fromList(good);
      big.buffer.asByteData().setUint32(8, 0xFFFFFF, Endian.little);
      expect(
        () => parseEncryptionInfo(big),
        throwsA(isA<CorruptDocumentError>()),
      );
      for (var cut = 12; cut < good.length; cut += 7) {
        expect(
          () => parseEncryptionInfo(Uint8List.sublistView(good, 0, cut)),
          throwsA(isA<CorruptDocumentError>()),
          reason: 'cut at $cut',
        );
      }
    });

    test('Agile parse gives the descriptor values', () {
      final enc = encryptAgile(_docx(), 'pw', spinCount: 1234, hash: 'SHA256');
      final info = parseEncryptionInfo(enc.info) as AgileEncryptionInfo;
      expect(info.spinCount, 1234);
      expect(info.keyData.hash, OfficeHash.sha256);
      expect(info.keyData.keyBits, 256);
      expect(info.encryptedHmacKey, isNotNull);
      final key = AgileDecryptor.secretKey(info, 'pw');
      expect(key.length, 32);
    });
  });
}
