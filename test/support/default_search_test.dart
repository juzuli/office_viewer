import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/engine_support.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

Future<OfficeDocumentHandle> _open(List<String> texts) => FakeOfficeEngine(
  partCount: texts.length,
  partTexts: texts,
).open(const DocumentSource.file('a.pdf'));

void main() {
  test('finds hits per part with rects and context', () async {
    final h = await _open(['alpha beta', 'no match', 'beta gamma beta']);
    addTearDown(h.close);
    final hits = await h.search(const SearchQuery('beta')).toList();
    expect(hits.map((x) => (x.partIndex, x.start)), [(0, 6), (2, 0), (2, 11)]);
    expect(hits.first.end, 10);
    expect(hits.first.rects, hasLength(1));
    expect(hits.first.context, contains('alpha beta'));
  });

  test('starts at startPart and wraps around', () async {
    final h = await _open(['x', 'x', 'x']);
    addTearDown(h.close);
    final order = await h
        .search(const SearchQuery('x'), startPart: 1)
        .map((x) => x.partIndex)
        .toList();
    expect(order, [1, 2, 0]);
  });

  test('honours the parts filter, case and whole-word options', () async {
    final h = await _open(['Cat concat', 'cat', 'cat']);
    addTearDown(h.close);
    expect(
      await h
          .search(const SearchQuery('cat', parts: {1}))
          .map((x) => x.partIndex)
          .toList(),
      [1],
    );
    expect(
      await h.search(const SearchQuery('cat', caseSensitive: true)).length,
      3,
    );
    expect(await h.search(const SearchQuery('cat', wholeWord: true)).length, 3);
    expect(
      await h
          .search(
            const SearchQuery('cat', wholeWord: true, caseSensitive: true),
          )
          .length,
      2,
    );
  });

  test(
    'empty query, empty document and out-of-range start yield nothing / clamp',
    () async {
      final h = await _open(['abc']);
      addTearDown(h.close);
      expect(await h.search(const SearchQuery('')).toList(), isEmpty);
      expect(await h.search(const SearchQuery('abc'), startPart: 99).length, 1);
      final noText = await FakeOfficeEngine(partCount: 2)
          .open(const DocumentSource.file('a.pdf'));
      expect(await noText.search(const SearchQuery('abc')).toList(), isEmpty);
      final none = await FakeOfficeEngine(
        partCount: 0,
        partTexts: const ['x'],
      ).open(const DocumentSource.file('a.pdf'));
      expect(await none.search(const SearchQuery('x')).toList(), isEmpty);
    },
  );

  test('a cancelled token stops the search', () async {
    final h = await _open(List.filled(50, 'needle'));
    addTearDown(h.close);
    final source = CancellationSource();
    final hits = <SearchHit>[];
    await for (final hit in h.search(
      const SearchQuery('needle'),
      cancel: source.token,
    )) {
      hits.add(hit);
      if (hits.length == 3) source.cancel();
    }
    expect(hits.length, lessThan(50));
    expect(hits.length, greaterThanOrEqualTo(3));
  });

  test('a closed handle ends the search', () async {
    final h = await _open(['a', 'a', 'a']);
    var seen = 0;
    await for (final _ in h.search(const SearchQuery('a'))) {
      seen++;
      await h.close();
    }
    expect(seen, 1);
  });

  test('defaultSearch can be called directly and is exported', () async {
    final h = await _open(['one two']);
    addTearDown(h.close);
    expect(await defaultSearch(h, const SearchQuery('two')).length, 1);
  });
}
