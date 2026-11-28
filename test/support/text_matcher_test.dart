import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/engine_support.dart';

List<String> _found(
  String haystack,
  String needle, {
  bool caseSensitive = false,
  bool wholeWord = false,
}) {
  final m = TextMatcher(haystack, caseSensitive: caseSensitive);
  return [
    for (final hit in m.find(needle, wholeWord: wholeWord))
      haystack.substring(hit.start, hit.end),
  ];
}

void main() {
  group('TextMatcher normalisation', () {
    test('case folds by default and respects caseSensitive', () {
      expect(_found('Hello HELLO hello', 'hello'), ['Hello', 'HELLO', 'hello']);
      expect(_found('Hello HELLO hello', 'hello', caseSensitive: true), [
        'hello',
      ]);
    });

    test('non-breaking spaces match plain spaces (both ways)', () {
      expect(_found('a b', 'a b'), ['a b']);
      expect(_found('a b', 'a b'), ['a b']);
      expect(_found('a b c', 'a b c'), ['a b c']);
    });

    test('soft hyphens are stripped', () {
      expect(_found('con­sti­tu­tion', 'constitution'), ['con­sti­tu­tion']);
      expect(_found('constitution', 'con­stitution'), ['constitution']);
    });

    test('runs of whitespace collapse, including across newlines', () {
      expect(_found('one   two\n\t three', 'one two three'), [
        'one   two\n\t three',
      ]);
      expect(_found('a  b', 'a      b'), ['a  b']);
    });

    test('ligatures expand', () {
      expect(_found('oﬃce', 'office'), ['oﬃce']);
      expect(_found('deﬁne', 'define'), ['deﬁne']);
      expect(_found('define', 'deﬁne'), ['define']);
    });

    test('case folding is locale independent (Turkish dotted/dotless i)', () {
      expect(_found('ISTANBUL', 'istanbul'), ['ISTANBUL']);
      expect(_found('ıi', 'ıi'), ['ıi']);
    });

    test('offsets map back to the original, also across astral characters', () {
      const text = 'x \u{1F600} ab­ c';
      final m = TextMatcher(text);
      final hit = m.find('ab c').single;
      expect(text.substring(hit.start, hit.end), 'ab­ c');
      final emoji = m.find('\u{1F600}').single;
      expect(text.substring(emoji.start, emoji.end), '\u{1F600}');
      expect(emoji.end - emoji.start, 2);
    });

    test('originalOffset maps normalised positions', () {
      final m = TextMatcher('a  b');
      expect(m.normalized, 'a b');
      expect(m.originalOffset(0), 0);
      expect(m.originalOffset(2), 3);
      expect(m.originalOffset(99), 4);
      expect(m.originalOffset(-1), 0);
    });

    test('static normalize', () {
      expect(TextMatcher.normalize('  Ab C  '), ' ab c ');
      expect(TextMatcher.normalize('Ab', caseSensitive: true), 'Ab');
    });
  });

  group('TextMatcher.find', () {
    test('empty needle and no match', () {
      expect(TextMatcher('abc').find(''), isEmpty);
      expect(TextMatcher('abc').find('zzz'), isEmpty);
      expect(TextMatcher('').find('a'), isEmpty);
    });

    test('needle is literal, never a pattern', () {
      expect(_found('a.c abc a*c', 'a.c'), ['a.c']);
      expect(_found('(x) [y] \\d', '(x)'), ['(x)']);
      expect(_found('a+b', 'a+b'), ['a+b']);
    });

    test('non-overlapping matches in order and the max cap', () {
      expect(_found('aaaa', 'aa'), ['aa', 'aa']);
      final m = TextMatcher('x x x x');
      expect(m.find('x', max: 2), hasLength(2));
      expect(m.find('x').map((h) => h.start), [0, 2, 4, 6]);
    });

    test('wholeWord rejects matches inside words', () {
      expect(_found('cat concatenate cat.', 'cat', wholeWord: true), [
        'cat',
        'cat',
      ]);
      expect(_found('cat_x cat', 'cat', wholeWord: true), ['cat']);
      expect(_found('cafés café', 'café', wholeWord: true), ['café']);
      expect(_found('(cat)', 'cat', wholeWord: true), ['cat']);
      expect(_found('“cat”', 'cat', wholeWord: true), ['cat']);
    });

    test(
      'a hit inside a skipped whole-word candidate still finds the next',
      () {
        expect(_found('scatter cat', 'cat', wholeWord: true), ['cat']);
      },
    );

    test('TextMatch equality', () {
      expect(const TextMatch(1, 2), const TextMatch(1, 2));
      expect(const TextMatch(1, 2), isNot(const TextMatch(1, 3)));
      expect(const TextMatch(1, 2).hashCode, const TextMatch(1, 2).hashCode);
    });
  });
}
