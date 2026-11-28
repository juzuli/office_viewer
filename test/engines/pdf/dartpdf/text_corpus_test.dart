// Measures the pure-Dart text extraction against the PDFKit reference dump
// (tool/oracle/pdf/dump_pdfkit.swift): character recall on every page and
// glyph-box IoU on the pages whose boxes were dumped.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';

import 'support/corpus.dart';

/// Files whose text is the subject of the gate: everything that PDFKit
/// extracted text from. Scanned or empty-text files simply contribute nothing.
void main() {
  final expected = loadExpected();
  final passwords = loadPasswords();

  var debugShown = 0;
  var totalRef = 0;
  var totalHit = 0;
  var totalSeqHit = 0;
  var totalMatched = 0;
  var totalIouOk = 0;
  final perFile = <String>[];

  for (final name in expectedFiles(expected)) {
    final e = expected[name] as Map<String, dynamic>;
    final pages = (e['pages'] as List).cast<Map<String, dynamic>>();
    if (!pages.any((p) => (p['text'] as String).trim().isNotEmpty)) continue;
    test('text $name', () {
      final doc = DartPdfDocument.open(
        readCorpus(name),
        password: passwords[name],
      );
      var fRef = 0, fHit = 0, fSeq = 0, fMatched = 0, fIouOk = 0;
      for (var i = 0; i < pages.length; i++) {
        final ref = pages[i]['text'] as String;
        final ours = doc.text(i);
        final r = significant(ref);
        final o = significant(ours.text);
        fRef += r.units.length;
        fHit += (multisetRecall(r.units, o.units) * r.units.length).round();
        final pairs = align(r.units, o.units);
        fSeq += pairs.length;
        final chars = pages[i]['chars'] as List?;
        if (chars == null) continue;
        // PDFKit's per-character boxes skip line-break characters.
        final nlBefore = List<int>.filled(ref.length + 1, 0);
        for (var k = 0; k < ref.length; k++) {
          final c = ref.codeUnitAt(k);
          nlBefore[k + 1] = nlBefore[k] + ((c == 10 || c == 13) ? 1 : 0);
        }
        final m = doc.pages[i].partMatrix;
        for (final (ri, oi) in pairs) {
          final ro = r.offsets[ri] - nlBefore[r.offsets[ri]];
          if (ro * 4 + 3 >= chars.length) continue;
          final l = (chars[ro * 4] as num) / 10;
          final b = (chars[ro * 4 + 1] as num) / 10;
          final rr = (chars[ro * 4 + 2] as num) / 10;
          final t = (chars[ro * 4 + 3] as num) / 10;
          // PDFKit page space -> part points.
          final xs = [l, rr, l, rr];
          final ys = [b, b, t, t];
          var minX = 1e9, minY = 1e9, maxX = -1e9, maxY = -1e9;
          for (var k = 0; k < 4; k++) {
            final px = m[0] * xs[k] + m[2] * ys[k] + m[4];
            final py = m[1] * xs[k] + m[3] * ys[k] + m[5];
            if (px < minX) minX = px;
            if (px > maxX) maxX = px;
            if (py < minY) minY = py;
            if (py > maxY) maxY = py;
          }
          final oOff = o.offsets[oi];
          Rect4? ob;
          for (final f in ours.fragments) {
            if (oOff >= f.start && oOff < f.end) {
              final bx = f.boxAt(oOff);
              ob = Rect4(bx.left, bx.top, bx.right, bx.bottom);
              break;
            }
          }
          fMatched++;
          final v = ob == null
              ? 0.0
              : iou(minX, minY, maxX, maxY, ob.l, ob.t, ob.r, ob.b);
          if (v >= 0.8) {
            fIouOk++;
          } else if (Platform.environment['DEBUG_IOU'] == name &&
              debugShown++ < 25) {
            // ignore: avoid_print
            print(
              'LOW ${v.toStringAsFixed(2)} p$i "${String.fromCharCode(r.units[ri])}" '
              'ref ${minX.toStringAsFixed(1)},${minY.toStringAsFixed(1)},${maxX.toStringAsFixed(1)},${maxY.toStringAsFixed(1)} '
              'ours ${ob?.l.toStringAsFixed(1)},${ob?.t.toStringAsFixed(1)},${ob?.r.toStringAsFixed(1)},${ob?.b.toStringAsFixed(1)}',
            );
          }
        }
      }
      totalRef += fRef;
      totalHit += fHit;
      totalSeqHit += fSeq;
      totalMatched += fMatched;
      totalIouOk += fIouOk;
      perFile.add(
        '${name.padRight(36)} recall ${(100 * fHit / (fRef == 0 ? 1 : fRef)).toStringAsFixed(2)}% '
        'seq ${(100 * fSeq / (fRef == 0 ? 1 : fRef)).toStringAsFixed(2)}% '
        'iou ${fMatched == 0 ? '-' : (100 * fIouOk / fMatched).toStringAsFixed(2)}% ($fMatched glyphs)',
      );
    });
  }

  tearDownAll(() {
    // ignore: avoid_print
    print(perFile.join('\n'));
    // ignore: avoid_print
    print(
      'TOTAL recall ${(100 * totalHit / totalRef).toStringAsFixed(2)}% '
      'seq ${(100 * totalSeqHit / totalRef).toStringAsFixed(2)}% '
      'iou>=0.8 ${(100 * totalIouOk / totalMatched).toStringAsFixed(2)}% of $totalMatched glyphs',
    );
  });
}

class Rect4 {
  Rect4(this.l, this.t, this.r, this.b);
  final double l, t, r, b;
}
