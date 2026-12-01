// Structure of the pure-Dart PDF layer against the PDFKit reference dump:
// page count, sizes, rotation, labels, outline and links must match.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/api/links.dart';
import 'package:office_viewer/src/api/outline.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';

import 'support/corpus.dart';

Rect _toPart(List<double> m, List<dynamic> r) {
  final l = (r[0] as num).toDouble(), b = (r[1] as num).toDouble();
  final rr = (r[2] as num).toDouble(), t = (r[3] as num).toDouble();
  final xs = <double>[], ys = <double>[];
  for (final (x, y) in [(l, b), (rr, b), (l, t), (rr, t)]) {
    xs.add(m[0] * x + m[2] * y + m[4]);
    ys.add(m[1] * x + m[3] * y + m[5]);
  }
  xs.sort();
  ys.sort();
  return Rect.fromLTRB(xs.first, ys.first, xs.last, ys.last);
}

void main() {
  final expected = loadExpected();
  final passwords = loadPasswords();

  for (final name in expectedFiles(expected)) {
    final e = expected[name] as Map<String, dynamic>;
    final pages = (e['pages'] as List).cast<Map<String, dynamic>>();

    group(name, () {
      late DartPdfDocument doc;
      setUpAll(() {
        doc = DartPdfDocument.open(readCorpus(name), password: passwords[name]);
      });

      test('page count, boxes, rotation and size', () {
        expect(doc.pageCount, pages.length);
        for (var i = 0; i < pages.length; i++) {
          final p = pages[i];
          final info = doc.pages[i];
          expect(info.rotation, p['rotation'], reason: 'page $i rotation');
          final media = (p['mediaBox'] as List).cast<num>();
          for (var k = 0; k < 4; k++) {
            expect(
              info.mediaBox[k],
              closeTo(media[k].toDouble(), 0.01),
              reason: 'page $i mediaBox[$k]',
            );
          }
          final crop = (p['cropBox'] as List).cast<num>();
          for (var k = 0; k < 4; k++) {
            expect(
              info.visibleBox[k],
              closeTo(crop[k].toDouble(), 0.01),
              reason: 'page $i cropBox[$k]',
            );
          }
          final w = (crop[2] - crop[0]).toDouble();
          final h = (crop[3] - crop[1]).toDouble();
          final swap = info.rotation % 180 != 0;
          expect(info.width, closeTo(swap ? h : w, 0.01), reason: 'page $i w');
          expect(info.height, closeTo(swap ? w : h, 0.01), reason: 'page $i h');
        }
      });

      test('page labels', () {
        for (var i = 0; i < pages.length; i++) {
          final label = pages[i]['label'] as String;
          if (label.isNotEmpty) {
            expect(doc.pages[i].label, label, reason: 'page $i');
          }
        }
      });

      test('links', () {
        if (name.startsWith('feat_')) return; // hand-written: features_test
        for (var i = 0; i < pages.length; i++) {
          final ref = (pages[i]['links'] as List).cast<Map<String, dynamic>>();
          final ours = doc.links(i);
          final m = doc.pages[i].partMatrix;
          for (final r in ref) {
            final rect = _toPart(m, r['rect'] as List);
            final hit = ours.where((l) {
              return l.rects.any(
                (x) =>
                    (x.left - rect.left).abs() < 1.5 &&
                    (x.top - rect.top).abs() < 1.5 &&
                    (x.right - rect.right).abs() < 1.5 &&
                    (x.bottom - rect.bottom).abs() < 1.5,
              );
            }).toList();
            expect(hit, isNotEmpty, reason: 'page $i link $rect missing');
            final t = hit.first.target;
            if (r['url'] != null) {
              expect(t, isA<UriTarget>(), reason: 'page $i link $rect');
              expect(
                (t as UriTarget).uri.toString(),
                Uri.parse(r['url'] as String).toString(),
              );
            } else if (r['dest'] != null) {
              expect(t, isA<PartTarget>(), reason: 'page $i link $rect');
              expect((t as PartTarget).part, (r['dest'] as Map)['page']);
            }
          }
          // No extra links beyond the reference (same count).
          expect(ours.length, ref.length, reason: 'page $i link count');
        }
      });

      test('outline', () {
        if (name.startsWith('feat_')) return; // hand-written: features_test
        final ref = (e['outline'] as List?)?.cast<Map<String, dynamic>>();
        final ours = doc.outline;
        if (ref == null) {
          expect(ours, isEmpty);
          return;
        }
        void compare(
          List<Map<String, dynamic>> r,
          List<OutlineNode> o,
          String path,
        ) {
          expect(o.length, r.length, reason: '$path child count');
          for (var i = 0; i < r.length; i++) {
            expect(o[i].title, r[i]['title'], reason: '$path/$i title');
            final d = r[i]['dest'] as Map<String, dynamic>?;
            final t = o[i].target;
            if (d != null) {
              expect(t, isA<PartTarget>(), reason: '$path/$i target');
              expect(
                (t as PartTarget).part,
                d['page'],
                reason: '$path/$i page',
              );
              final p = d['point'] as List?;
              if (p != null && t.position != null) {
                final m = doc.pages[d['page'] as int].partMatrix;
                final x = (p[0] as num).toDouble(),
                    y = (p[1] as num).toDouble();
                final px = m[0] * x + m[2] * y + m[4];
                final py = m[1] * x + m[3] * y + m[5];
                expect(t.position!.dy, closeTo(py, 1.0), reason: '$path/$i y');
                expect(t.position!.dx, closeTo(px, 1.0), reason: '$path/$i x');
              }
            } else if (r[i]['url'] != null) {
              expect(t, isA<UriTarget>());
            }
            compare(
              ((r[i]['children'] as List?) ?? const []).cast(),
              o[i].children,
              '$path/$i',
            );
          }
        }

        compare(ref, ours, 'outline');
      });
    });
  }
}
