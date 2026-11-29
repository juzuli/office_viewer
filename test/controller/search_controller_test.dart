import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/controller/viewport_binding.dart';
import 'package:office_viewer/testing.dart';

class _Binding implements OfficeViewportBinding {
  final reveals = <(int, Rect?)>[];
  @override
  void revealRect(int part, Rect? rect) => reveals.add((part, rect));
  @override
  void goToPart(int part) {}
  @override
  void setZoom(ZoomLevel level, {Offset? focalPoint}) {}
  @override
  Offset? get viewPosition => null;
  @override
  void applyViewState(OfficeViewState state, Duration duration) =>
      applied.add(state);
  final applied = <OfficeViewState>[];
}

Future<OfficeDocumentController> _ready(
  List<String> texts, {
  OfficeEngine? engine,
}) async {
  final c = OfficeDocumentController(
    registry: OfficeEngineRegistry(
      engines: [
        engine ?? FakeOfficeEngine(partCount: texts.length, partTexts: texts),
      ],
    ),
  );
  addTearDown(c.dispose);
  await c.load(const DocumentSource.file('a.pdf'));
  return c;
}

void main() {
  test('start finds hits, selects the first and reveals it', () async {
    final c = await _ready(['one two', 'two', 'none']);
    final binding = _Binding();
    c.attachViewport(binding);
    await c.search.start('two');
    expect(c.search.hitCount, 2);
    expect(c.search.currentIndex, 0);
    expect(c.search.isSearching, isFalse);
    expect(c.search.isSupported, isTrue);
    expect(c.search.query, const SearchQuery('two'));
    expect(c.search.currentHit!.partIndex, 0);
    expect(binding.reveals.single.$1, 0);
    expect(binding.reveals.single.$2, isNotNull);
  });

  test('next and previous wrap and reveal', () async {
    final c = await _ready(['x', 'x', 'x']);
    final binding = _Binding();
    c.attachViewport(binding);
    await c.search.start('x');
    expect(c.search.hitCount, 3);
    c.search.next();
    expect(c.search.currentIndex, 1);
    expect(c.currentPart, 1);
    c.search.next();
    c.search.next();
    expect(c.search.currentIndex, 0, reason: 'wrapped');
    c.search.previous();
    expect(c.search.currentIndex, 2);
    expect(c.currentPart, 2);
    expect(binding.reveals.last.$1, 2);
  });

  test('hits start at the current part and wrap', () async {
    final c = await _ready(['x', 'x', 'x']);
    c.goToPart(2);
    await c.search.start('x');
    expect(c.search.hits.map((h) => h.partIndex), [2, 0, 1]);
  });

  test('case sensitivity and whole words are passed through', () async {
    final c = await _ready(['Cat cat concat']);
    await c.search.start('cat');
    expect(c.search.hitCount, 3);
    await c.search.start('cat', caseSensitive: true);
    expect(c.search.hitCount, 2);
    await c.search.start('cat', wholeWord: true);
    expect(c.search.hitCount, 2);
    await c.search.startQuery(
      const SearchQuery('cat', wholeWord: true, caseSensitive: true),
    );
    expect(c.search.hitCount, 1);
  });

  test('a new search cancels the previous one', () async {
    final c = await _ready(List.filled(40, 'a b'));
    final first = c.search.start('a');
    final second = c.search.start('b');
    await Future.wait([first, second]);
    expect(c.search.query!.text, 'b');
    expect(c.search.hits.every((h) => h.end - h.start == 1), isTrue);
    expect(c.search.hitCount, 40);
    expect(c.search.hits.every((h) => h.context!.contains('b')), isTrue);
  });

  test('clear cancels, forgets and notifies', () async {
    final c = await _ready(['x x']);
    var notified = 0;
    c.search.addListener(() => notified++);
    await c.search.start('x');
    final before = notified;
    c.search.clear();
    expect(c.search.hasQuery, isFalse);
    expect(c.search.hits, isEmpty);
    expect(c.search.currentIndex, -1);
    expect(c.search.currentHit, isNull);
    expect(notified, greaterThan(before));
    c.search.clear(); // idempotent, no extra notification
    final after = notified;
    c.search.clear();
    expect(notified, after);
  });

  test(
    'an empty query clears; next/previous with no hits do nothing',
    () async {
      final c = await _ready(['x']);
      await c.search.start('x');
      await c.search.start('');
      expect(c.search.hasQuery, isFalse);
      expect(c.search.hitCount, 0);
      c.search.next();
      c.search.previous();
      expect(c.search.currentIndex, -1);
    },
  );

  test('documents without text report unsupported and find nothing', () async {
    final c = await _ready([], engine: FakeOfficeEngine(partCount: 2));
    await c.search.start('x');
    expect(c.search.isSupported, isFalse);
    expect(c.search.hitCount, 0);
    expect(c.search.isSearching, isFalse);
  });

  test('searching with nothing open does nothing', () async {
    final c = OfficeDocumentController(registry: OfficeEngineRegistry());
    addTearDown(c.dispose);
    await c.search.start('x');
    expect(c.search.isSupported, isFalse);
    expect(c.search.hitCount, 0);
  });

  test('hits are capped at 10000 and flagged as truncated', () async {
    // 120 parts x 100 hits = 12 000 hits.
    final c = await _ready(List.filled(120, List.filled(100, 'x').join(' ')));
    await c.search.start('x');
    expect(OfficeSearchController.maxHits, 10000);
    expect(c.search.hitCount, 10000);
    expect(c.search.isTruncated, isTrue);
    expect(c.search.isSearching, isFalse);
  });

  test('loading another document drops the search', () async {
    final c = await _ready(['x']);
    await c.search.start('x');
    await c.load(const DocumentSource.file('b.pdf'));
    expect(c.search.hasQuery, isFalse);
    expect(c.search.hits, isEmpty);
  });

  test('dispose stops a running search without throwing', () async {
    final c = OfficeDocumentController(
      registry: OfficeEngineRegistry(
        engines: [
          FakeOfficeEngine(partCount: 200, partTexts: List.filled(200, 'x')),
        ],
      ),
    );
    await c.load(const DocumentSource.file('a.pdf'));
    final search = c.search.start('x');
    c.dispose();
    await search;
    expect(() => c.search.next(), returnsNormally);
  });

  test('results stream in and listeners hear about each batch', () async {
    final c = await _ready(['x', 'x', 'x']);
    final counts = <int>[];
    c.search.addListener(() => counts.add(c.search.hitCount));
    await c.search.start('x');
    expect(counts, containsAllInOrder([0, 1, 2, 3]));
  });
}
