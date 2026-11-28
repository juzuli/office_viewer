// Mutated encrypted packages must fail with typed errors only (never a raw
// RangeError / StateError / FormatException), and never hang.
@Tags(['fuzz'])
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/crypto/ooxml_decrypt.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/doc_to_ir.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/xls/xls_to_ir.dart';

import '../helpers/biff_writer.dart';
import '../helpers/cfb_writer.dart';
import '../helpers/office_encryptors.dart';
import '../helpers/ooxml_zip.dart';
import '../legacy/doc/doc_writer.dart';
import '../legacy/ppt/ppt_writer.dart';

/// Runs [body]; an [OfficeError] is fine, anything else fails the test.
void _typedOnly(void Function() body, String what) {
  try {
    body();
  } on OfficeError {
    // typed
  } catch (e, st) {
    fail('$what threw an untyped ${e.runtimeType}: $e\n$st');
  }
}

Uint8List _mutate(Uint8List src, Random rnd) {
  final out = Uint8List.fromList(src);
  switch (rnd.nextInt(4)) {
    case 0: // flip a few bytes
      for (var i = 0; i < 1 + rnd.nextInt(4); i++) {
        out[rnd.nextInt(out.length)] ^= 1 + rnd.nextInt(255);
      }
    case 1: // zero a run
      final at = rnd.nextInt(out.length);
      final n = 1 + rnd.nextInt(24);
      for (var i = at; i < at + n && i < out.length; i++) {
        out[i] = 0;
      }
    case 2: // 0xFF a run (huge counts and lengths)
      final at = rnd.nextInt(out.length);
      final n = 1 + rnd.nextInt(8);
      for (var i = at; i < at + n && i < out.length; i++) {
        out[i] = 0xFF;
      }
    default: // truncate
      return Uint8List.sublistView(out, 0, rnd.nextInt(out.length));
  }
  return out;
}

Uint8List _docx() => docxOf(body: '<w:p><w:r><w:t>fuzz</w:t></w:r></w:p>');

void main() {
  final rnd = Random(7);

  group('encrypted OOXML', () {
    test('Agile info and package mutations', () {
      final enc = encryptAgile(_docx(), 'pw', spinCount: 50);
      for (var i = 0; i < 300; i++) {
        final info = i.isEven ? _mutate(enc.info, rnd) : enc.info;
        final pkg = i.isEven ? enc.package : _mutate(enc.package, rnd);
        _typedOnly(
          () => decryptOoxmlStreams(info, pkg, 'pw'),
          'agile mutation $i',
        );
      }
    });

    test('Standard info and package mutations', () {
      final enc = encryptStandard(_docx(), 'pw');
      for (var i = 0; i < 40; i++) {
        final info = i.isEven ? _mutate(enc.info, rnd) : enc.info;
        final pkg = i.isEven ? enc.package : _mutate(enc.package, rnd);
        _typedOnly(
          () => decryptOoxmlStreams(info, pkg, 'pw'),
          'standard mutation $i',
        );
      }
    });

    test('whole compound file mutations', () {
      final bytes = encryptAgile(_docx(), 'pw', spinCount: 50).cfb;
      for (var i = 0; i < 200; i++) {
        final m = _mutate(bytes, rnd);
        _typedOnly(() {
          final cfb = CfbReader.parse(m);
          if (cfb.kind == CfbKind.encryptedOoxml) {
            decryptOoxmlPackage(cfb, 'pw');
          }
        }, 'cfb mutation $i');
      }
    });
  });

  group('legacy encryption', () {
    test('XLS', () {
      final plain = buildWorkbookStream(
        sst: ['a', 'b'],
        styles: defaultStyles(),
        sheets: [
          SheetSpec('S', [
            Biff.labelSst(0, 0, 1, 0),
            for (var r = 1; r < 60; r++) Biff.number(r, 0, 1, r.toDouble()),
          ]),
        ],
      );
      final enc = encryptXlsStream(
        plain,
        'pw',
        scheme: const LegacyScheme.cryptoApi(),
      );
      for (var i = 0; i < 300; i++) {
        final m = _mutate(enc, rnd);
        _typedOnly(
          () => XlsReader(password: 'pw').readStream(m),
          'xls mutation $i',
        );
      }
    });

    test('DOC', () {
      final w = DocWriter();
      w.main
        ..para('one')
        ..para('two');
      final e = encryptDocStreams(
        w.buildStreams(),
        'pw',
        scheme: const LegacyScheme.cryptoApi(),
      );
      for (var i = 0; i < 200; i++) {
        final which = rnd.nextInt(3);
        final word = which == 0 ? _mutate(e.word, rnd) : e.word;
        final table = which == 1 ? _mutate(e.table, rnd) : e.table;
        final data = which == 2 && e.data.isNotEmpty
            ? _mutate(e.data, rnd)
            : e.data;
        final file = buildCfbFile({
          'WordDocument': word,
          '1Table': table,
          if (data.isNotEmpty) 'Data': data,
        });
        _typedOnly(
          () => DocReader(password: 'pw').readFile(file),
          'doc mutation $i',
        );
      }
    });

    test('PPT', () {
      final plain = buildPpt(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.textBox((
                  576,
                  576,
                  5184,
                  1152,
                ), const TextSpec('fuzz')),
              ],
            ),
          ],
        ),
      );
      final cfb = CfbReader.parse(plain);
      final enc = encryptPptStreams(
        document: cfb.readStream('PowerPoint Document')!,
        currentUser: cfb.readStream('Current User')!,
        password: 'pw',
      );
      for (var i = 0; i < 200; i++) {
        final m = _mutate(enc, rnd);
        _typedOnly(
          () => PptReader(password: 'pw').readFile(m),
          'ppt mutation $i',
        );
      }
    });
  });
}
