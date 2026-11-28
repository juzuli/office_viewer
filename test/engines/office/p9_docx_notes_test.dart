// P9a: footnotes at the bottom of the page that references them (with a
// separator), and endnotes after the body.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/display_list_util.dart';
import 'helpers/ooxml_zip.dart';

const _lorem =
    'The quick brown fox jumps over the lazy dog while the five boxing '
    'wizards jump quickly and a pack of liquor jugs sits on the table. ';

String _ref(int id) =>
    '<w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr>'
    '<w:footnoteReference w:id="$id"/></w:r>';

String _para(String text, {String after = ''}) =>
    '<w:p><w:r><w:t xml:space="preserve">$text</w:t></w:r>$after</w:p>';

String _notes(String kind, Map<int, String> notes) =>
    '<w:${kind}s xmlns:w="$wNs">'
    '<w:$kind w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:$kind>'
    '<w:$kind w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:$kind>'
    '${notes.entries.map((e) => '<w:$kind w:id="${e.key}"><w:p><w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr><w:footnoteRef/></w:r><w:r><w:t xml:space="preserve"> ${e.value}</w:t></w:r></w:p></w:$kind>').join()}'
    '</w:${kind}s>';

DocxPaginator _paginate(
  String body, {
  Map<int, String> footnotes = const {},
  Map<int, String> endnotes = const {},
}) {
  final rels = <(String, String, String)>[
    if (footnotes.isNotEmpty) ('rId20', 'footnotes', 'footnotes.xml'),
    if (endnotes.isNotEmpty) ('rId21', 'endnotes', 'endnotes.xml'),
  ];
  final bytes = docxOf(
    body: body,
    rels: rels,
    extra: {
      if (footnotes.isNotEmpty)
        'word/footnotes.xml': _notes('footnote', footnotes),
      if (endnotes.isNotEmpty) 'word/endnotes.xml': _notes('endnote', endnotes),
    },
  );
  return DocxPaginator(
    const DocxParser().parse(PackageReader.open(bytes)),
    FontRegistry.instance,
  )..runToCompletion();
}

List<PlacedText> _texts(DocxPaginator p, int page) =>
    placedTexts(p.pages[page].display);

/// Every paragraph of every text of the page (notes share one text op).
List<String> _lines(DocxPaginator p, int page) => [
  for (final t in _texts(p, page)) ...t.text.split('\n'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  test('a footnote sits at the bottom of the page that references it', () {
    final p = _paginate(
      _para('Body text with a note', after: _ref(1)) + _para('More body.'),
      footnotes: {1: 'The note text.'},
    );
    expect(p.pageCount, 1);
    final texts = _texts(p, 0);
    final note = texts.firstWhere((t) => t.text.contains('The note text.'));
    final body = texts.firstWhere((t) => t.text.startsWith('Body text'));
    // Bottom margin is 72 pt on a 792 pt page.
    expect(note.rect.bottom, closeTo(720, 1));
    expect(note.rect.top, greaterThan(body.rect.bottom + 100));
    // The mark is numbered from 1 and superscript in both places.
    expect(body.text, 'Body text with a note1');
    expect(note.text, startsWith('1 The note text'));
    expect(
      note.op.block.paras.first.runs.first.style.vertAlign.name,
      'superscript',
    );
  });

  test('a separator rule is drawn above the notes', () {
    final p = _paginate(_para('Text', after: _ref(1)), footnotes: {1: 'Note.'});
    final note = _texts(p, 0).firstWhere((t) => t.text.contains('Note.'));
    final rules = p.pages.first.ops.whereType<FillRectOp>().where(
      (o) => o.rect.height <= 1 && o.rect.width > 50 && o.rect.width < 200,
    );
    expect(rules, hasLength(1));
    expect(rules.single.rect.bottom, lessThan(note.rect.top));
    expect(rules.single.rect.left, closeTo(72, 0.5));
  });

  test('notes are numbered by reference order, not by id', () {
    final p = _paginate(
      _para('First', after: _ref(7)) + _para('Second', after: _ref(3)),
      footnotes: {3: 'Three', 7: 'Seven'},
    );
    final lines = _lines(p, 0);
    expect(lines.where((t) => t.startsWith('1 Seven')), hasLength(1));
    expect(lines.where((t) => t.startsWith('2 Three')), hasLength(1));
  });

  test('each page shows only the notes of its own references', () {
    final p = _paginate(
      [
        _para('Page one', after: _ref(1)),
        '<w:p><w:r><w:br w:type="page"/></w:r></w:p>',
        _para('Page two', after: _ref(2)),
      ].join(),
      footnotes: {1: 'Alpha note', 2: 'Beta note'},
    );
    expect(p.pageCount, 2);
    final first = _texts(p, 0).map((t) => t.text).join('|');
    final second = _texts(p, 1).map((t) => t.text).join('|');
    expect(first, contains('Alpha note'));
    expect(first, isNot(contains('Beta note')));
    expect(second, contains('Beta note'));
    expect(second, isNot(contains('Alpha note')));
  });

  test('the body leaves room for the notes: a line with a note moves over', () {
    // Fill the page so the last line sits at the very bottom; its footnote
    // must not push the page past its bottom margin.
    final filler = [for (var i = 0; i < 44; i++) _para('filler $i')].join();
    final p = _paginate(
      filler + _para('Last line with a note', after: _ref(1)),
      footnotes: {1: 'A footnote that needs room at the foot of the page.'},
    );
    for (var i = 0; i < p.pageCount; i++) {
      final texts = _texts(p, i);
      final note = texts.where((t) => t.text.contains('foot of the page'));
      final bodyBottom = texts
          .where((t) => !t.text.contains('foot of the page'))
          .map((t) => t.rect.bottom)
          .fold<double>(0, (a, b) => a > b ? a : b);
      if (note.isNotEmpty) {
        expect(bodyBottom, lessThanOrEqualTo(note.single.rect.top + 0.5));
      }
      expect(
        texts
            .map((t) => t.rect.bottom)
            .fold<double>(0, (a, b) => a > b ? a : b),
        lessThanOrEqualTo(720.5),
      );
    }
    // The referencing line and its note share a page.
    final withNote = [
      for (var i = 0; i < p.pageCount; i++)
        if (_texts(p, i).any((t) => t.text.contains('foot of the page'))) i,
    ].single;
    expect(
      _texts(p, withNote).any((t) => t.text.startsWith('Last line')),
      isTrue,
    );
  });

  test('footnotes in a long document stay with their pages', () {
    final body = [
      for (var i = 0; i < 40; i++)
        _para('$i $_lorem$_lorem', after: i % 5 == 0 ? _ref(i ~/ 5 + 1) : ''),
    ].join();
    final p = _paginate(
      body,
      footnotes: {for (var i = 1; i <= 8; i++) i: 'note number $i text'},
    );
    expect(p.pageCount, greaterThan(2));
    final noted = <int, int>{};
    for (var i = 0; i < p.pageCount; i++) {
      for (final t in _lines(p, i)) {
        final m = RegExp(r'^(\d) note number \d text').firstMatch(t);
        if (m != null) noted[int.parse(m.group(1)!)] = i;
      }
      // Marks on this page ("...N" at the end of a body paragraph).
    }
    expect(noted.keys, containsAll([1, 2, 3, 4, 5, 6, 7, 8]));
  });

  test('endnotes follow the body with lower roman marks', () {
    final p = _paginate(
      _para('Text', after: '<w:r><w:endnoteReference w:id="1"/></w:r>') +
          _para('More', after: '<w:r><w:endnoteReference w:id="2"/></w:r>'),
      endnotes: {1: 'First end', 2: 'Second end'},
    );
    final texts = _texts(p, 0);
    final first = texts.firstWhere((t) => t.text.contains('First end'));
    final second = texts.firstWhere((t) => t.text.contains('Second end'));
    final body = texts.firstWhere((t) => t.text.startsWith('More'));
    expect(first.text, startsWith('i '));
    expect(second.text, startsWith('ii '));
    expect(first.rect.top, greaterThan(body.rect.bottom));
    expect(second.rect.top, greaterThan(first.rect.top));
    expect(body.text, 'Moreii');
  });

  test('a reference to a missing note draws nothing', () {
    final p = _paginate(_para('Text', after: _ref(99)));
    expect(_texts(p, 0).single.text, 'Text');
  });
}
