import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

void main() {
  group('PartInfo / PartsUpdate', () {
    test('value equality covers every field', () {
      const base = PartInfo(index: 0, kind: PartKind.page, size: Size(1, 2));
      expect(
        base,
        const PartInfo(index: 0, kind: PartKind.page, size: Size(1, 2)),
      );
      expect(
        base,
        isNot(const PartInfo(index: 1, kind: PartKind.page, size: Size(1, 2))),
      );
      expect(
        base,
        isNot(const PartInfo(index: 0, kind: PartKind.slide, size: Size(1, 2))),
      );
      expect(
        base,
        isNot(const PartInfo(index: 0, kind: PartKind.page, size: Size(1, 3))),
      );
      expect(
        base,
        isNot(
          const PartInfo(
            index: 0,
            kind: PartKind.page,
            size: Size(1, 2),
            name: 'n',
          ),
        ),
      );
      expect(
        base,
        isNot(
          const PartInfo(
            index: 0,
            kind: PartKind.page,
            size: Size(1, 2),
            label: 'iv',
          ),
        ),
      );
      expect(
        base,
        isNot(
          const PartInfo(
            index: 0,
            kind: PartKind.page,
            size: Size(1, 2),
            revision: 1,
          ),
        ),
      );
      expect(
        base.hashCode,
        const PartInfo(
          index: 0,
          kind: PartKind.page,
          size: Size(1, 2),
        ).hashCode,
      );
      expect(base.revision, 0);
    });

    test('PartsUpdate defaults changed to empty', () {
      const u = PartsUpdate(parts: [], isFinal: true);
      expect(u.changed, isEmpty);
      expect(u.isFinal, isTrue);
    });
  });

  group('SearchQuery / SearchHit', () {
    test('query equality ignores identity of the parts set', () {
      expect(const SearchQuery('a'), const SearchQuery('a'));
      expect(const SearchQuery('a'), isNot(const SearchQuery('b')));
      expect(
        const SearchQuery('a', caseSensitive: true),
        isNot(const SearchQuery('a')),
      );
      expect(
        const SearchQuery('a', wholeWord: true),
        isNot(const SearchQuery('a')),
      );
      expect(
        const SearchQuery('a', parts: {1, 2}),
        const SearchQuery('a', parts: {2, 1}),
      );
      expect(
        const SearchQuery('a', parts: {1}),
        isNot(const SearchQuery('a', parts: {2})),
      );
      expect(const SearchQuery('a', parts: {1}), isNot(const SearchQuery('a')));
      expect(
        const SearchQuery('a', parts: {1, 2}).hashCode,
        const SearchQuery('a', parts: {2, 1}).hashCode,
      );
    });

    test('hit defaults', () {
      const h = SearchHit(partIndex: 2, start: 3, end: 5);
      expect(h.rects, isEmpty);
      expect(h.context, isNull);
    });
  });

  group('links and outline', () {
    test('LinkTarget values compare by content and switch exhaustively', () {
      expect(
        UriTarget(Uri.parse('https://a.b')),
        UriTarget(Uri.parse('https://a.b')),
      );
      expect(
        const PartTarget(2, position: Offset(1, 2)),
        const PartTarget(2, position: Offset(1, 2)),
      );
      expect(const PartTarget(2), isNot(const PartTarget(3)));
      expect(const PartTarget(2, zoomPercent: 150), isNot(const PartTarget(2)));
      expect(const NamedTarget('x'), const NamedTarget('x'));
      String kind(LinkTarget t) => switch (t) {
        UriTarget() => 'uri',
        PartTarget() => 'part',
        NamedTarget() => 'named',
      };
      expect(kind(UriTarget(Uri.parse('mailto:a@b.c'))), 'uri');
      expect(kind(const PartTarget(0)), 'part');
      expect(kind(const NamedTarget('n')), 'named');
    });

    test('PartLink carries rects, target and tooltip', () {
      const l = PartLink(
        partIndex: 1,
        rects: [Rect.fromLTWH(0, 0, 10, 10)],
        target: PartTarget(4),
        tooltip: 'go',
      );
      expect(l.partIndex, 1);
      expect(l.rects.single.width, 10);
      expect(l.tooltip, 'go');
    });

    test('OutlineNode.flatten walks depth first', () {
      const tree = OutlineNode(
        title: 'root',
        children: [
          OutlineNode(
            title: 'a',
            children: [OutlineNode(title: 'a1')],
          ),
          OutlineNode(title: 'b', target: PartTarget(3)),
        ],
      );
      expect(tree.flatten().map((n) => n.title), ['root', 'a', 'a1', 'b']);
      expect(tree.target, isNull);
    });
  });

  group('PartText geometry', () {
    // "hello world\nsecond": two lines, 6pt per character.
    const text = PartText(
      partIndex: 0,
      text: 'hello world\nsecond',
      fragments: [
        TextFragment(
          start: 0,
          end: 11,
          bounds: Rect.fromLTWH(10, 10, 66, 12),
          paragraph: 0,
        ),
        TextFragment(
          start: 12,
          end: 18,
          bounds: Rect.fromLTWH(10, 30, 36, 12),
          paragraph: 1,
        ),
      ],
    );

    test(
      'rectsForRange: whole fragment, partial range and spanning ranges',
      () {
        expect(text.rectsForRange(0, 11), [
          const Rect.fromLTWH(10, 10, 66, 12),
        ]);
        final partial = text.rectsForRange(6, 11).single;
        expect(partial.left, closeTo(46, 1e-6));
        expect(partial.right, closeTo(76, 1e-6));
        expect(text.rectsForRange(0, 18), hasLength(2));
        expect(text.rectsForRange(5, 5), isEmpty);
        expect(text.rectsForRange(11, 12), isEmpty, reason: 'only the newline');
      },
    );

    test('rectsForRange uses explicit charBoxes when given', () {
      final boxed = PartText(
        partIndex: 0,
        text: 'ab',
        fragments: [
          TextFragment(
            start: 0,
            end: 2,
            bounds: const Rect.fromLTWH(0, 0, 100, 10),
            charBoxes: Float32List.fromList([0, 0, 30, 10, 30, 0, 100, 10]),
          ),
        ],
      );
      expect(
        boxed.rectsForRange(1, 2).single,
        const Rect.fromLTRB(30, 0, 100, 10),
      );
    });

    test('rtl fragments run right to left', () {
      const rtl = PartText(
        partIndex: 0,
        text: 'abcd',
        fragments: [
          TextFragment(
            start: 0,
            end: 4,
            bounds: Rect.fromLTWH(0, 0, 40, 10),
            direction: TextDirection.rtl,
          ),
        ],
      );
      expect(rtl.rectsForRange(0, 1).single.left, closeTo(30, 1e-6));
      expect(rtl.rectsForRange(3, 4).single.left, closeTo(0, 1e-6));
    });

    test('offsetAt hits, misses, and snaps with nearest', () {
      expect(text.offsetAt(const Offset(10.5, 15)), 0);
      expect(text.offsetAt(const Offset(46.5, 15)), 6);
      expect(text.offsetAt(const Offset(500, 500)), isNull);
      expect(text.offsetAt(const Offset(500, 500), nearest: true), isNotNull);
      expect(text.offsetAt(const Offset(12, 35)), 12);
      expect(
        const PartText.empty(3).offsetAt(const Offset(1, 1), nearest: true),
        isNull,
      );
    });

    test('wordAt and paragraphAt', () {
      expect(text.wordAt(1), const TextRange(start: 0, end: 5));
      expect(
        text.wordAt(5),
        const TextRange(start: 5, end: 6),
        reason: 'space run',
      );
      expect(text.wordAt(8), const TextRange(start: 6, end: 11));
      expect(
        text.wordAt(11),
        const TextRange(start: 11, end: 12),
        reason: 'newline',
      );
      expect(text.paragraphAt(3), const TextRange(start: 0, end: 11));
      expect(text.paragraphAt(14), const TextRange(start: 12, end: 18));
      expect(const PartText.empty(0).wordAt(0), const TextRange.collapsed(0));
      expect(
        const PartText.empty(0).paragraphAt(0),
        const TextRange.collapsed(0),
      );
      // Offsets outside any fragment fall back to newline-delimited blocks.
      const bare = PartText(partIndex: 0, text: 'one\ntwo');
      expect(bare.paragraphAt(5), const TextRange(start: 4, end: 7));
    });
  });
}
