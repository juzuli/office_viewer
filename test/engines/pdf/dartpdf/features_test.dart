// Hand-written ground truth for the feat_*.pdf fixtures
// (tool/oracle/pdf/src/gen_features.py): page labels, named destinations,
// outline actions, link kinds, UserUnit / inherited attributes and the text
// operators and font kinds.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/api/links.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';

import 'support/corpus.dart';

DartPdfDocument _open(String n) => DartPdfDocument.open(readCorpus(n));

void main() {
  final expected = jsonDecode(
    File('$corpusDir/feat_expected.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  test('page labels: roman, prefixed decimal, alpha, prefix only', () {
    final d = _open('feat_labels.pdf');
    expect(d.labels, expected['feat_labels.pdf']['labels']);
    expect(d.pages.first.label, 'i');
  });

  group('destinations', () {
    final d = _open('feat_dests.pdf');

    test('outline resolves /Dest strings, /A GoTo, names and /URI', () {
      final o = d.outline;
      expect(o.map((n) => n.title), ['Intro', 'Chapter 2', 'Web']);
      final intro = o[0].target as PartTarget;
      expect(intro.part, 1);
      expect(intro.position, const Offset(50, 792 - 700));
      expect(o[0].children.single.title, 'Detail');
      final detail = o[0].children.single.target as PartTarget;
      // Page 3 is rotated 90: (x, y) -> (y, x).
      expect(detail.part, 2);
      expect(detail.position, const Offset(600, 72));
      final ch2 = o[1].target as PartTarget;
      expect(ch2.part, 2);
      expect(ch2.position, isNull); // /Fit
      expect(
        (o[2].target as UriTarget).uri,
        Uri.parse('https://example.org/x?y=1'),
      );
    });

    test(
      'links: URI, named /Dest, GoTo name-tree, QuadPoints, direct dest',
      () {
        final l = d.links(0);
        expect(l.length, expected['feat_dests.pdf']['linkCount'][0]);
        expect(
          (l[0].target as UriTarget).uri,
          Uri.parse('https://example.com/a'),
        );
        expect(
          l[0].rects.single,
          const Rect.fromLTRB(72, 792 - 670, 200, 792 - 650),
        );
        expect((l[1].target as PartTarget).part, 2); // /chap2 -> /Fit on page 3
        final sec = l[2].target as PartTarget; // (sec) -> [page1 /FitH 400]
        expect(sec.part, 0);
        expect(sec.position!.dy, 792 - 400);
        // QuadPoints produce one rect per quad.
        expect(l[3].rects.length, 2);
        expect(
          l[3].rects[0],
          const Rect.fromLTRB(72, 792 - 520, 190, 792 - 500),
        );
        expect(
          l[3].rects[1],
          const Rect.fromLTRB(190, 792 - 500, 300, 792 - 480),
        );
        final direct = l[4].target as PartTarget;
        expect(direct.part, 2);
        expect(direct.position, const Offset(20, 10));
        expect(d.links(1), isEmpty);
      },
    );
  });

  test('UserUnit, inherited MediaBox / CropBox / Rotate', () {
    final d = _open('feat_inherit.pdf');
    final sizes = expected['feat_inherit.pdf']['sizes'] as List;
    expect(d.pageCount, sizes.length);
    for (var i = 0; i < sizes.length; i++) {
      final s = sizes[i] as List;
      expect(d.pages[i].width, closeTo((s[0] as num).toDouble(), 1e-6));
      expect(d.pages[i].height, closeTo((s[1] as num).toDouble(), 1e-6));
      expect(d.pages[i].rotation, s[2]);
    }
    expect(d.pages[0].userUnit, 2);
    // UserUnit is reported but does not scale the part size.
    // Text is mapped into the rotated page.
    final t = d.text(0);
    expect(t.text, 'Inherited');
    final b = t.fragments.single.bounds;
    expect(b.right, lessThanOrEqualTo(d.pages[0].width));
    expect(b.bottom, lessThanOrEqualTo(d.pages[0].height));
  });

  group('text', () {
    final d = _open('feat_text.pdf');
    final t = d.text(0);
    final lines = t.text.split('\n');

    test('all lines in content-stream order', () {
      expect(lines, expected['feat_text.pdf']['lines']);
    });

    test('char boxes: one box per UTF-16 unit, inside the fragment', () {
      for (final f in t.fragments) {
        expect(f.charBoxes!.length, f.length * 4);
        for (var o = f.start; o < f.end; o++) {
          final b = f.boxAt(o);
          expect(b.left, greaterThanOrEqualTo(f.bounds.left - 0.01));
          expect(b.right, lessThanOrEqualTo(f.bounds.right + 0.01));
        }
      }
    });

    test('std14 widths without /Widths place glyphs', () {
      // "Hello, World!" in Helvetica 18pt: H=722, e=556 (1/1000 em).
      final f = t.fragments.first;
      final h = f.boxAt(0), e = f.boxAt(1);
      expect(h.left, closeTo(72, 2.5));
      expect(e.left - h.left, closeTo(0.722 * 18, 1.0));
    });

    test('rotated text runs upwards and is one fragment', () {
      final i = t.text.indexOf('Rotated');
      final f = t.fragments.firstWhere((f) => f.start <= i && f.end > i);
      expect(f.bounds.height, greaterThan(f.bounds.width));
    });

    test('invisible text is extracted, off-page text is dropped', () {
      expect(t.text, contains('Invisible OCR'));
      expect(t.text, isNot(contains('Offpage')));
    });

    test('Type3 glyph names and ToUnicode ligature strings', () {
      expect(t.text, contains('aba'));
      expect(t.text, contains('Xfiabc'));
    });

    test('surrogate pairs from ToUnicode keep two code units with boxes', () {
      final i = t.text.indexOf('\u{1F600}');
      expect(i, greaterThan(0));
      final f = t.fragments.firstWhere((f) => f.start <= i && f.end > i);
      expect(f.boxAt(i).width, closeTo(f.boxAt(i + 1).width, 1e-3));
    });

    test('gap between words becomes a space, kerning does not', () {
      expect(t.text, contains('AV after'));
    });
  });
}
