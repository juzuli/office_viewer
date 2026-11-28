// defaultSearch over a handle that is still gaining parts: it follows the
// parts as they arrive, ends only when the document is final, and wraps to the
// parts before the start part last.

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

void main() {
  test('hits stream as parts arrive and the search ends when final', () async {
    final engine = FakeOfficeEngine(
      partCount: 4,
      progressiveInitialParts: 1,
      partTexts: const ['needle zero', 'one', 'needle two', 'needle three'],
    );
    final handle = await engine.open(
      const DocumentSource.file('a.docx'),
    ) as FakeDocumentHandle;
    addTearDown(handle.close);
    expect(handle.partsFinal, isFalse);

    final seen = <int>[];
    var done = false;
    final sub = handle
        .search(const SearchQuery('needle'))
        .listen((h) => seen.add(h.partIndex), onDone: () => done = true);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(seen, [0], reason: 'only the first part exists');
    expect(done, isFalse, reason: 'a growing document keeps the search open');

    handle.appendParts(1); // part 1: no hit
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(done, isFalse);
    handle.appendParts(2, isFinal: true); // parts 2 and 3
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(seen, [0, 2, 3]);
    expect(done, isTrue);
    await sub.cancel();
  });

  test(
    'a search started on a later part wraps after the document is final',
    () async {
      final engine = FakeOfficeEngine(
        partCount: 3,
        progressiveInitialParts: 2,
        partTexts: const ['needle a', 'needle b', 'needle c'],
      );
      final handle = await engine.open(
        const DocumentSource.file('a.docx'),
      ) as FakeDocumentHandle;
      addTearDown(handle.close);
      final seen = <int>[];
      final sub = handle
          .search(const SearchQuery('needle'), startPart: 1)
          .listen((h) => seen.add(h.partIndex));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(seen, [1]);
      handle.appendParts(1, isFinal: true);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(seen, [1, 2, 0], reason: 'forward to the end, then wrap');
      await sub.cancel();
    },
  );

  test('cancelling stops a search that is waiting for parts', () async {
    final engine = FakeOfficeEngine(
      partCount: 3,
      progressiveInitialParts: 1,
      partTexts: const ['x', 'y', 'z'],
    );
    final handle = await engine.open(
      const DocumentSource.file('a.docx'),
    ) as FakeDocumentHandle;
    addTearDown(handle.close);
    final source = CancellationSource();
    var done = false;
    handle
        .search(const SearchQuery('q'), cancel: source.token)
        .listen((_) {}, onDone: () => done = true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(done, isFalse);
    source.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(done, isTrue);
  });
}
