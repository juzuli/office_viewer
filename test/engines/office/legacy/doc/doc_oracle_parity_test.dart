// Parity of the pure-Dart DOC reader against the dev-only Office Oxide oracle.
//
// The oracle (tool/oracle/office_oxide) converts each fixture to DOCX; its
// JSON dump (body paragraphs with style, tables, title) is committed under
// test/fixtures/legacy/expected/, so this test needs no native library.
// Regenerate with tool/oracle/office_oxide/regenerate_doc_expected.sh.
//
// Office Oxide is itself incomplete. Its known quirks are normalised here (and
// counted in the oracle-only differences reported by [_Oracle.quirks]):
//   * it adds the document title (from the summary information) as a first
//     `Heading1` paragraph, so the title appears twice;
//   * it writes the text of field instructions into the paragraph
//     (`HYPERLINK "url"`, `PAGE`, ...) instead of only the field result;
//   * it keeps the footnote reference character (U+0002) in the text;
//   * it flattens tables: cell text and the paragraph after the table end up
//     in one paragraph separated by tabs, so table *shape* cannot be compared
//     with it (the shapes are checked against the known content of the
//     fixtures instead);
//   * it drops list labels, headers, footers, footnote text and pictures, and
//     writes no section properties.
// Text is therefore compared as one whitespace-free string per document.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';

import 'doc_test_util.dart';

/// The text of a paragraph with fields shown as their results.
String _plain(DocParagraph p) =>
    p.runs.map((r) => r.tab ? '\t' : (r.field?.fallback ?? r.text)).join();

/// Body text of [blocks] in order, table cells included, one string per
/// paragraph.
List<String> _ourParagraphs(List<DocBodyBlock> blocks) {
  final out = <String>[];
  for (final b in blocks) {
    if (b is DocParagraph) {
      out.add(_plain(b));
    } else if (b is DocTable) {
      for (final r in b.rows) {
        for (final c in r.cells) {
          out.addAll(_ourParagraphs(c.blocks));
        }
      }
    }
  }
  return out;
}

class _Oracle {
  _Oracle(Map<String, Object?> json) {
    final title = json['title'] as String?;
    final blocks = (json['blocks']! as List).cast<Map<String, Object?>>();
    final paras = <String>[];
    for (final b in blocks) {
      if (b['kind'] == 'p') {
        paras.add(b['text']! as String);
      } else {
        for (final row in (b['rows']! as List)) {
          for (final cell in (row as List)) {
            paras.add((cell as Map)['text']! as String);
          }
        }
      }
    }
    // Quirk 1: the synthesized title paragraph.
    if (title != null &&
        paras.length > 1 &&
        paras[0] == title &&
        paras[1] == title) {
      paras.removeAt(0);
      quirks.add('title paragraph');
    }
    paragraphs = paras;
    tableCount = blocks.where((b) => b['kind'] == 'table').length;
  }

  late final List<String> paragraphs;
  late final int tableCount;
  final List<String> quirks = [];

  /// Text with the oracle's field-instruction and footnote-mark quirks removed.
  String get normalised {
    var s = paragraphs.join('\n');
    final fieldCode = RegExp(
      r'(?:^|\s)(?:HYPERLINK\s+"[^"]*"|PAGEREF\s+\S+|NUMPAGES|PAGE)(?=\s|$)',
    );
    if (fieldCode.hasMatch(s)) quirks.add('field instruction text');
    s = s.replaceAll(fieldCode, ' ');
    if (s.contains('\u0002')) quirks.add('footnote mark');
    s = s.replaceAll('\u0002', '');
    return _squash(s);
  }
}

String _squash(String s) => s.replaceAll(RegExp(r'\s+'), '');

/// 1 - Levenshtein distance / the longer length.
double matchRatio(String a, String b) {
  if (a.isEmpty && b.isEmpty) return 1;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      cur[j] = [
        prev[j] + 1,
        cur[j - 1] + 1,
        prev[j - 1] + cost,
      ].reduce((x, y) => x < y ? x : y);
    }
    prev = cur;
  }
  final longer = a.length > b.length ? a.length : b.length;
  return 1 - prev[b.length] / longer;
}

Map<String, Object?> _expected(String name) =>
    jsonDecode(File('test/fixtures/legacy/expected/$name').readAsStringSync())
        as Map<String, Object?>;

void main() {
  const cases = [
    ('sample.doc', 'sample.doc.json'),
    ('synthetic/rich_textutil.doc', 'synthetic_rich_textutil.doc.json'),
    ('synthetic/doc_features.doc', 'synthetic_doc_features.doc.json'),
    ('synthetic/doc_fastsaved.doc', 'synthetic_doc_fastsaved.doc.json'),
    ('synthetic/doc_sections.doc', 'synthetic_doc_sections.doc.json'),
  ];

  for (final (fixture, expectedName) in cases) {
    test('$fixture: text matches the oracle (>= 99% of characters)', () {
      final ours = readBytes(
        File('test/fixtures/legacy/$fixture').readAsBytesSync(),
      );
      final oracle = _Oracle(_expected(expectedName));
      final ourText = _squash(_ourParagraphs(ours.document.body).join('\n'));
      final ratio = matchRatio(ourText, oracle.normalised);
      expect(
        ratio,
        greaterThanOrEqualTo(0.99),
        reason:
            'ours: $ourText\noracle: ${oracle.normalised}\n'
            'quirks: ${oracle.quirks}',
      );
    });
  }

  test('paragraph structure matches where the oracle keeps paragraphs', () {
    // No tables, no fields, no notes: after dropping the title quirk and our
    // empty paragraphs, paragraph texts are identical one by one.
    for (final (fixture, expectedName) in [cases[0], cases[3], cases[4]]) {
      final ours = readBytes(
        File('test/fixtures/legacy/$fixture').readAsBytesSync(),
      );
      final oracle = _Oracle(_expected(expectedName));
      final ourParas = [
        for (final p in _ourParagraphs(ours.document.body))
          if (p.trim().isNotEmpty) p,
      ];
      expect(oracle.tableCount, 0, reason: fixture);
      expect(ourParas, [
        for (final p in oracle.paragraphs)
          if (p.trim().isNotEmpty) p,
      ], reason: fixture);
    }
  });

  test('table structure matches the known content (the oracle flattens)', () {
    // rich_textutil.html: header row + two body rows, the last with a
    // two-column span.
    final rich = readBytes(
      File('test/fixtures/legacy/synthetic/rich_textutil.doc')
          .readAsBytesSync(),
    ).document;
    final t = tables(rich.body).single;
    expect(
      [for (final r in t.rows) r.cells.map((c) => c.gridSpan).toList()],
      [
        [1, 1, 1],
        [1, 1, 1],
        [2, 1],
      ],
    );
    expect(
      [
        for (final r in t.rows)
          [for (final c in r.cells) _ourParagraphs(c.blocks).join()],
      ],
      [
        ['Name', 'Qty', 'Price'],
        ['Apples', '3', '1.20'],
        ['Spanning two', '9.99'],
      ],
    );
    // And the oracle indeed flattened it (documented quirk).
    expect(
      _Oracle(_expected('synthetic_rich_textutil.doc.json')).tableCount,
      0,
    );

    final feat = readBytes(
      File('test/fixtures/legacy/synthetic/doc_features.doc').readAsBytesSync(),
    ).document;
    final ft = tables(feat.body).single;
    expect(ft.rows.map((r) => r.cells.length), [3, 3, 3]);
    expect(ft.columnWidthsPt, [150, 100, 100]);
  });

  test('page geometry from the section properties', () {
    // sample.doc: A4 (the oracle writes no section properties).
    final sample = readBytes(
      File('test/fixtures/legacy/sample.doc').readAsBytesSync(),
    ).document.sections.single;
    expect(sample.pageWidthPt, closeTo(595.35, 0.01));
    expect(sample.pageHeightPt, closeTo(842, 0.01));
  });

  test('a DocReadResult exposes no unexpected warnings on the samples', () {
    for (final (fixture, _) in cases) {
      final r = readBytes(
        File('test/fixtures/legacy/$fixture').readAsBytesSync(),
      );
      expect(
        r.warnings.where((w) => !w.contains('property modifier')),
        isEmpty,
        reason: fixture,
      );
    }
  });
}
