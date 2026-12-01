// Deterministic mutation fuzzing: whatever the bytes, the pure-Dart layer
// raises only the typed OfficeErrors (or returns), and finishes quickly.
@Tags(['fuzz'])
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/filters/flate.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/lexer.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/parser.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/text/cmap.dart';
import 'package:office_viewer/src/errors.dart';

import 'support/corpus.dart';

/// Base inputs and their passwords: classic, xref stream + object stream,
/// incremental, RC4, AES-128, AES-256 (with an encrypted object stream),
/// text-heavy, links/outline, rotated pages.
const _bases = <String, String?>{
  'chrome_multipage.pdf': null,
  'chrome_links_tagged_outline.pdf': null,
  'chrome_cjk.pdf': null,
  'quartz_encrypted_rc4_128.pdf': 'user128',
  'pdfkit_rotated.pdf': null,
  'synth_nested_tree_objstm.pdf': null,
  'synth_xrefstream_predictor.pdf': null,
  'synth_incremental_chain3.pdf': null,
  'feat_text.pdf': null,
  'feat_dests.pdf': null,
  'enc_aesv2_objstm.pdf': 'aes-user',
  'enc_aesv3_r6_objstm.pdf': 'r6-user',
  'enc_aesv3_r6.pdf': 'r6-user',
};

Uint8List _mutate(Uint8List src, Random r) {
  final b = Uint8List.fromList(src);
  switch (r.nextInt(6)) {
    case 0: // truncate
      return Uint8List.sublistView(b, 0, r.nextInt(b.length));
    case 1: // flip bytes
      for (var i = 0; i < 1 + r.nextInt(12); i++) {
        b[r.nextInt(b.length)] ^= 1 << r.nextInt(8);
      }
      return b;
    case 2: // random bytes
      for (var i = 0; i < 1 + r.nextInt(8); i++) {
        b[r.nextInt(b.length)] = r.nextInt(256);
      }
      return b;
    case 3: // zero a range
      final s = r.nextInt(b.length);
      final e = min(b.length, s + 1 + r.nextInt(300));
      b.fillRange(s, e, 0);
      return b;
    case 4: // duplicate a chunk elsewhere
      final s = r.nextInt(b.length);
      final e = min(b.length, s + 1 + r.nextInt(200));
      final at = r.nextInt(b.length);
      final chunk = b.sublist(s, e);
      for (var i = 0; i < chunk.length && at + i < b.length; i++) {
        b[at + i] = chunk[i];
      }
      return b;
    default: // damage numbers in the structure: bump digits
      for (var i = 0; i < 40; i++) {
        final p = r.nextInt(b.length);
        if (b[p] >= 0x30 && b[p] <= 0x39) b[p] = 0x30 + r.nextInt(10);
      }
      return b;
  }
}

int _opened = 0, _typed = 0;

void _exercise(Uint8List bytes, String? pw) {
  try {
    final d = DartPdfDocument.open(bytes, password: pw);
    // Bound the work: huge fuzzed page counts must not make the test crawl.
    final n = min(d.pageCount, 4);
    d.labels;
    d.outline;
    for (var i = 0; i < n; i++) {
      d.links(i);
      d.text(i);
    }
    d.pageSizes;
    d.info;
    if (d.pageCount <= 50) d.decryptedBytes();
    _opened++;
  } on OfficeError {
    _typed++; // typed failure: fine
  }
}

void main() {
  tearDownAll(() {
    // ignore: avoid_print
    print(
      'fuzz total: ${_opened + _typed} mutated inputs, $_opened opened, '
      '$_typed typed OfficeError, 0 other exceptions',
    );
  });

  for (final e in _bases.entries) {
    test('mutations of ${e.key}', () {
      final src = readCorpus(e.key);
      // A stable seed per file keeps CI deterministic.
      final r = Random(e.key.hashCode & 0xFFFF);
      final sw = Stopwatch();
      var slowest = 0;
      for (var i = 0; i < 120; i++) {
        final m = _mutate(src, r);
        sw
          ..reset()
          ..start();
        try {
          _exercise(m, e.value);
        } catch (err, st) {
          fail('mutation #$i of ${e.key} threw ${err.runtimeType}: $err\n$st');
        }
        if (sw.elapsedMilliseconds > slowest) slowest = sw.elapsedMilliseconds;
        expect(
          sw.elapsedMilliseconds,
          lessThan(8000),
          reason: 'mutation #$i too slow',
        );
      }
      // ignore: avoid_print
      print('fuzz ${e.key}: 120 mutations, slowest $slowest ms');
    });
  }

  test('random garbage never escapes as a non-typed error', () {
    final r = Random(99);
    for (var i = 0; i < 300; i++) {
      final len = r.nextInt(3000);
      final b = Uint8List.fromList([
        for (var k = 0; k < len; k++) r.nextInt(256),
      ]);
      try {
        DartPdfDocument.open(b);
        fail('garbage opened');
      } on OfficeError {
        // expected
      }
      // With a header and structure keywords sprinkled in.
      final s = BytesBuilder()
        ..add(
          latin1.encode(
            '%PDF-1.7\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n',
          ),
        )
        ..add(b)
        ..add(
          latin1.encode('\ntrailer << /Root 1 0 R >>\nstartxref\n0\n%%EOF'),
        );
      try {
        DartPdfDocument.open(Uint8List.fromList(s.toBytes()));
      } on OfficeError {
        // fine
      }
    }
  });

  test('lexer, parser, CMap and inflate on random bytes', () {
    final r = Random(5);
    for (var i = 0; i < 2000; i++) {
      final b = Uint8List.fromList([
        for (var k = 0; k < r.nextInt(400); k++) r.nextInt(256),
      ]);
      final lex = Lexer(b);
      var guard = 0;
      while (lex.next() != Tok.eof && guard++ < 10000) {}
      expect(guard, lessThan(10000), reason: 'lexer must terminate');
      final p = PdfParser(Lexer(b));
      try {
        for (var k = 0; k < 50 && !p.atEnd; k++) {
          p.parseObject();
        }
      } on Object catch (err) {
        expect(err.runtimeType.toString(), contains('PdfParse'));
      }
      CMap.parse(b);
      inflate(b);
    }
  });
}
