// RC4 and RC4 CryptoAPI for XLS, DOC and PPT. The fixtures are produced by the
// test encryptors in ../helpers/office_encryptors.dart (written from the
// spec, independently of the library); no Office-encrypted file was
// available, so these prove the decryptors agree with the spec as read, not
// that they match every Office writer byte for byte.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/crypto/rc4_cryptoapi.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/doc_to_ir.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/xls/xls_to_ir.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';

import '../helpers/biff_writer.dart';
import '../helpers/cfb_writer.dart';
import '../helpers/office_encryptors.dart';
import '../helpers/png.dart';
import '../legacy/doc/doc_test_util.dart';
import '../legacy/doc/doc_writer.dart';
import '../legacy/ppt/ppt_writer.dart';

const _schemes = <String, LegacyScheme>{
  'RC4': LegacyScheme.rc4(),
  'CryptoAPI 128': LegacyScheme.cryptoApi(),
  'CryptoAPI 40': LegacyScheme.cryptoApi(keyBits: 40),
};

Uint8List _plainXlsStream() => buildWorkbookStream(
  sst: ['Name', 'Secret value', 'second sheet'],
  styles: defaultStyles(),
  sheets: [
    SheetSpec('Data', [
      Biff.labelSst(0, 0, 1, 0),
      Biff.labelSst(0, 1, 1, 1),
      // Enough numbers to cross several 1024-byte key blocks.
      for (var r = 1; r < 400; r++) Biff.number(r, 0, 1, r * 1.5),
    ]),
    SheetSpec('Two', [Biff.labelSst(0, 0, 1, 2)]),
  ],
);

Uint8List _xlsFile(String password, LegacyScheme scheme, {bool bad = false}) =>
    buildCfbFile({
      'Workbook': encryptXlsStream(
        _plainXlsStream(),
        password,
        scheme: scheme,
        badVerifier: bad,
      ),
    });

DocWriter _docWriter() {
  final w = DocWriter();
  w.main
    ..para('Confidential memo')
    ..para('Second paragraph with more words in it')
    ..para('Third');
  return w;
}

Uint8List _docFile(String password, LegacyScheme scheme, {bool bad = false}) {
  final plain = _docWriter().buildStreams();
  final e = encryptDocStreams(
    plain,
    password,
    scheme: scheme,
    badVerifier: bad,
  );
  return buildCfbFile({
    'WordDocument': e.word,
    '1Table': e.table,
    if (e.data.isNotEmpty) 'Data': e.data,
  });
}

Uint8List _pptPlain() => buildPpt(
  PptDoc(
    blips: [BlipSpec.png(solidPng(10, 200, 30, w: 4, h: 4))],
    slides: [
      SlideSpec(
        shapes: [
          ShapeSpec.textBox((
            576,
            576,
            5184,
            1152,
          ), const TextSpec('Secret slide text')),
          ShapeSpec.picture((576, 1440, 2000, 2800), 1),
        ],
      ),
      SlideSpec(
        shapes: [
          ShapeSpec.textBox((
            576,
            576,
            5184,
            1152,
          ), const TextSpec('Second secret slide')),
        ],
      ),
    ],
  ),
);

Uint8List _pptFile(String password, LegacyScheme scheme, {bool bad = false}) {
  final cfb = CfbReader.parse(_pptPlain());
  return encryptPptStreams(
    document: cfb.readStream('PowerPoint Document')!,
    currentUser: cfb.readStream('Current User')!,
    pictures: cfb.readStream('Pictures'),
    password: password,
    scheme: scheme,
    badVerifier: bad,
  );
}

Future<OpenOutcome> _run(Uint8List bytes, String name, {String? password}) =>
    runOpenPipeline(
      OpenJob(
        source: DocumentSource.bytes(bytes, fileName: name),
        limits: ResourceLimits.defaults,
        maxBytes: OpenOptions.defaultMaxBytes,
        password: password,
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LegacyEncryptionInfo', () {
    test('known RC4 key derivation steps (MD5 construction)', () {
      // H0 = MD5(UTF-16LE("password")); the 5-byte truncation feeds the
      // 16-fold repetition; both checked against independent code.
      final salt = Uint8List.fromList([for (var i = 0; i < 16; i++) i]);
      final keys = LegacyKeys(const LegacyScheme.rc4(), 'password', salt);
      final info = LegacyEncryptionInfo.parse(keys.headerBytes());
      final cipher = LegacyCipher(info, 'password');
      expect(cipher.keyForBlock(0), keys.key(0));
      expect(cipher.keyForBlock(7), keys.key(7));
      expect(cipher.verify(), isTrue);
      expect(LegacyCipher(info, 'passwor').verify(), isFalse);
    });

    test('CryptoAPI 40-bit keys are padded to 128 bits', () {
      final keys = LegacyKeys(
        const LegacyScheme.cryptoApi(keyBits: 40),
        'x',
        Uint8List(16),
      );
      final info = LegacyEncryptionInfo.parse(keys.headerBytes());
      expect(info.keyBits, 40);
      final k = LegacyCipher(info, 'x').keyForBlock(3);
      expect(k.length, 16);
      expect(k.sublist(5), everyElement(0));
      expect(k, keys.key(3));
    });

    test('damaged and unsupported headers are typed', () {
      expect(
        () => LegacyEncryptionInfo.parse(Uint8List(3)),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(
        () => LegacyEncryptionInfo.parse(Uint8List.fromList([1, 0, 1, 0, 0])),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(
        () => LegacyEncryptionInfo.parse(
          Uint8List.fromList([9, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ),
        throwsA(isA<EncryptionUnsupportedError>()),
      );
    });
  });

  group('XLS FILEPASS', () {
    for (final e in _schemes.entries) {
      test('${e.key}: right password reads every cell', () {
        final wb = XlsReader(password: 'p@ss')
            .readFile(_xlsFile('p@ss', e.value));
        expect(wb.sheets.map((s) => s.name), ['Data', 'Two']);
        final first = wb.sheets.first;
        expect(wb.sharedStrings, ['Name', 'Secret value', 'second sheet']);
        expect(first.cells['A400']!.rawValue, '598.5');
        expect(first.cells['A2']!.rawValue, '1.5');
        expect(wb.sheets[1].cells['A1'], isNotNull);
      });

      test('${e.key}: wrong password is IncorrectPasswordError', () {
        expect(
          () => XlsReader(password: 'nope').readFile(_xlsFile('p@ss', e.value)),
          throwsA(isA<IncorrectPasswordError>()),
        );
      });

      test('${e.key}: a corrupted verifier is a wrong password', () {
        expect(
          () =>
              XlsReader(password: 'p@ss')
                  .readFile(_xlsFile('p@ss', e.value, bad: true)),
          throwsA(isA<IncorrectPasswordError>()),
        );
      });

      test('${e.key}: no password asks for one', () {
        expect(
          () => XlsReader().readFile(_xlsFile('p@ss', e.value)),
          throwsA(
            isA<PasswordRequiredError>().having(
              (x) => x is IncorrectPasswordError,
              'incorrect',
              false,
            ),
          ),
        );
      });
    }

    test('VelvetSweatshop opens without a password', () {
      final wb = XlsReader().readFile(
        _xlsFile('VelvetSweatshop', const LegacyScheme.cryptoApi()),
      );
      expect(wb.sheets, hasLength(2));
      expect(wb.sheets.first.cells['A1'], isNotNull);
    });

    test('XOR obfuscation stays unsupported', () {
      final bytes = buildCfbFile({
        'Workbook': encryptXlsStream(_plainXlsStream(), 'x', type: 0),
      });
      expect(
        () => XlsReader(password: 'x').readFile(bytes),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('through the pipeline', () async {
      final file = _xlsFile('pw', const LegacyScheme.rc4());
      final ok = await _run(file, 'a.xls', password: 'pw');
      expect((ok as OpenSuccess).format, OfficeFormat.xls);
      expect(ok.sheets, hasLength(2));
      final bad = await _run(file, 'a.xls', password: 'x');
      expect((bad as OpenFailure).toError(), isA<IncorrectPasswordError>());
      final none = await _run(file, 'a.xls');
      expect((none as OpenFailure).toError(), isA<PasswordRequiredError>());
    });
  });

  group('DOC fEncrypted', () {
    for (final e in _schemes.entries) {
      test('${e.key}: right password reads the text', () {
        final r = DocReader(password: 'doc!')
            .readFile(_docFile('doc!', e.value));
        expect(texts(r.document.body), [
          'Confidential memo',
          'Second paragraph with more words in it',
          'Third',
        ]);
      });

      test('${e.key}: wrong password / no password', () {
        final f = _docFile('doc!', e.value);
        expect(
          () => DocReader(password: 'x').readFile(f),
          throwsA(isA<IncorrectPasswordError>()),
        );
        expect(
          () => DocReader().readFile(f),
          throwsA(
            isA<PasswordRequiredError>().having(
              (x) => x is IncorrectPasswordError,
              'incorrect',
              false,
            ),
          ),
        );
      });
    }

    test('a corrupted verifier is a wrong password', () {
      expect(
        () => DocReader(password: 'doc!')
            .readFile(_docFile('doc!', const LegacyScheme.rc4(), bad: true)),
        throwsA(isA<IncorrectPasswordError>()),
      );
    });

    test('through the pipeline', () async {
      final f = _docFile('pw', const LegacyScheme.cryptoApi());
      final ok = await _run(f, 'a.doc', password: 'pw');
      expect((ok as OpenSuccess).format, OfficeFormat.doc);
      expect(ok.docx!.body, isNotEmpty);
      final bad = await _run(f, 'a.doc', password: 'zz');
      expect((bad as OpenFailure).toError(), isA<IncorrectPasswordError>());
    });
  });

  group('PPT CryptSession10Container', () {
    for (final e in _schemes.entries) {
      test('${e.key}: right password reads slides and pictures', () {
        final ppt = PptReader(password: 'ppt')
            .readFile(_pptFile('ppt', e.value));
        expect(ppt.slides, hasLength(2));
        expect(ppt.slides[0].shapes.first.text!.text, 'Secret slide text');
        expect(ppt.slides[1].shapes.single.text!.text, 'Second secret slide');
        expect(ppt.blips[1], isNotNull);
        expect(ppt.blips[1]!.data.length, greaterThan(20));
      });

      test('${e.key}: wrong password / no password', () {
        final f = _pptFile('ppt', e.value);
        expect(
          () => PptReader(password: 'x').readFile(f),
          throwsA(isA<IncorrectPasswordError>()),
        );
        expect(
          () => PptReader().readFile(f),
          throwsA(
            isA<PasswordRequiredError>().having(
              (x) => x is IncorrectPasswordError,
              'incorrect',
              false,
            ),
          ),
        );
      });
    }

    test('a corrupted verifier is a wrong password', () {
      expect(
        () => PptReader(
          password: 'ppt',
        ).readFile(_pptFile('ppt', const LegacyScheme.cryptoApi(), bad: true)),
        throwsA(isA<IncorrectPasswordError>()),
      );
    });

    test('through the pipeline', () async {
      final f = _pptFile('pw', const LegacyScheme.cryptoApi());
      final ok = await _run(f, 'a.ppt', password: 'pw');
      expect((ok as OpenSuccess).format, OfficeFormat.ppt);
      expect(ok.slides, hasLength(2));
      final bad = await _run(f, 'a.ppt', password: 'zz');
      expect((bad as OpenFailure).toError(), isA<IncorrectPasswordError>());
    });
  });

  group('engine', () {
    test('an encrypted XLS opens with the password', () async {
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          _xlsFile('pw', const LegacyScheme.cryptoApi()),
          fileName: 'x.xls',
        ),
        options: const OpenOptions(password: 'pw'),
      );
      expect(h.format, OfficeFormat.xls);
      expect(h.parts, hasLength(2));
      await h.close();
    });
  });
}
