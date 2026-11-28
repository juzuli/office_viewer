// Decrypt-and-rewrite: every object decrypted, object streams expanded,
// /Encrypt dropped; re-parsing equals the decrypted object graph.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/file.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/objects.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/writer/pdf_writer.dart';

import 'support/corpus.dart';

bool _same(PdfFile a, PdfObject? x, PdfFile b, PdfObject? y, String path) {
  if (x is PdfStream && y is PdfStream) {
    final dx = Map.of(x.dict.map)..remove('Length');
    final dy = Map.of(y.dict.map)..remove('Length');
    // A Crypt filter entry disappears with the encryption.
    for (final m in [dx, dy]) {
      m.remove('Filter');
      m.remove('DecodeParms');
    }
    if (!_same(a, PdfDict(dx), b, PdfDict(dy), '$path.dict')) return false;
    final ax = a.decode(x), bx = b.decode(y);
    if (ax.pendingFilter != bx.pendingFilter) return false;
    if (ax.bytes.length != bx.bytes.length) return false;
    for (var i = 0; i < ax.bytes.length; i++) {
      if (ax.bytes[i] != bx.bytes[i]) return false;
    }
    return true;
  }
  if (x is PdfDict && y is PdfDict) {
    if (x.map.length != y.map.length) return false;
    for (final e in x.map.entries) {
      if (!_same(a, e.value, b, y.map[e.key], '$path/${e.key}')) return false;
    }
    return true;
  }
  if (x is PdfArray && y is PdfArray) {
    if (x.items.length != y.items.length) return false;
    for (var i = 0; i < x.items.length; i++) {
      if (!_same(a, x.items[i], b, y.items[i], '$path[$i]')) return false;
    }
    return true;
  }
  if (x is PdfString && y is PdfString) {
    if (x.bytes.length != y.bytes.length) return false;
    for (var i = 0; i < x.bytes.length; i++) {
      if (x.bytes[i] != y.bytes[i]) return false;
    }
    return true;
  }
  if (x is PdfNum && y is PdfNum) return (x.value - y.value).abs() < 1e-5;
  if (x is PdfName && y is PdfName) return x.value == y.value;
  if (x is PdfRef && y is PdfRef) return x.num == y.num && x.gen == y.gen;
  if (x is PdfBool && y is PdfBool) return x.value == y.value;
  if (x is PdfNull && y is PdfNull) return true;
  return false;
}

void main() {
  final passwords = <String, String>{...loadPasswords()};
  final enc = (jsonDecode(
    File('$corpusDir/enc_passwords.json').readAsStringSync(),
  ) as Map).cast<String, dynamic>();
  for (final e in enc.entries) {
    final u = (e.value as Map)['user'] as String;
    if (u.isNotEmpty) passwords[e.key] = u;
  }
  final names =
      Directory(corpusDir)
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.endsWith('.pdf'))
          .where((n) => !n.contains('pubsec') && !n.contains('unknown'))
          .toList()
        ..sort();

  for (final name in names) {
    test('round trip $name', () {
      final bytes = readCorpus(name);
      final pw = passwords[name];
      final original = PdfFile.open(bytes, password: pw);
      final doc = DartPdfDocument.open(bytes, password: pw);
      final out = doc.decryptedBytes();
      // The rewrite opens with no password and carries no /Encrypt.
      final again = PdfFile.open(out);
      expect(again.trailer['Encrypt'], isNull, reason: 'no /Encrypt');
      expect(
        latin1.decode(out, allowInvalid: true),
        isNot(contains('/Encrypt')),
      );
      for (final n in original.objectNumbers) {
        if (n == original.encryptObjNum) continue;
        final o = original.getObject(n);
        if (o == null) continue;
        if (o is PdfStream) {
          final t = o.dict['Type'];
          if (t is PdfName && (t.value == 'ObjStm' || t.value == 'XRef')) {
            continue;
          }
        }
        final r = again.getObject(n);
        expect(r, isNotNull, reason: 'object $n present');
        expect(
          _same(original, o, again, r, '$n'),
          isTrue,
          reason: 'object $n equal',
        );
      }
      // Compressed objects were expanded: no ObjStm left.
      for (final n in again.objectNumbers) {
        final o = again.getObject(n);
        if (o is PdfStream) {
          final t = o.dict['Type'];
          expect(t is PdfName && t.value == 'ObjStm', isFalse);
        }
      }
      // And the high-level view is unchanged.
      final doc2 = DartPdfDocument.open(out);
      expect(doc2.pageCount, doc.pageCount);
      expect(doc2.labels, doc.labels);
      for (var i = 0; i < doc.pageCount && i < 3; i++) {
        expect(doc2.text(i).text, doc.text(i).text, reason: 'text of page $i');
        expect(doc2.links(i).length, doc.links(i).length);
      }
      expect(doc2.info, doc.info);
    });
  }

  test('the rewrite is itself stable (write twice, same objects)', () {
    final doc = DartPdfDocument.open(
      readCorpus('enc_aesv3_r6_objstm.pdf'),
      password: 'r6-user',
    );
    final a = doc.decryptedBytes();
    final b = DartPdfDocument.open(a).decryptedBytes();
    final fa = PdfFile.open(a), fb = PdfFile.open(b);
    expect(
      fb.objectNumbers.toList()..sort(),
      fa.objectNumbers.toList()..sort(),
    );
  });

  test('serializer escapes names and strings', () {
    final o = PdfDict({
      'A B#': PdfString(Uint8List.fromList([0x28, 0x29, 0x5C, 0x41])),
      'Bin': PdfString(Uint8List.fromList([0, 255, 10])),
      'N': const PdfNum(1.5),
      'I': const PdfNum(7, isInt: true),
      'R': const PdfRef(3, 0),
    });
    final text = latin1.decode(serializeObject(o));
    expect(text, contains('/A#20B#23'));
    expect(text, contains(r'(\(\)\\A)'));
    expect(text, contains('<00FF0A>'));
    expect(text, contains('/N 1.5'));
    expect(text, contains('/I 7'));
    expect(text, contains('3 0 R'));
  });
}
