import 'dart:ui';

/// A text search request.
final class SearchQuery {
  const SearchQuery(
    this.text, {
    this.caseSensitive = false,
    this.wholeWord = false,
    this.parts,
  });

  /// The literal text to find. Never interpreted as a pattern.
  final String text;

  final bool caseSensitive;

  final bool wholeWord;

  /// Restricts the search to these part indices. Null searches every part.
  final Set<int>? parts;

  @override
  bool operator ==(Object other) =>
      other is SearchQuery &&
      other.text == text &&
      other.caseSensitive == caseSensitive &&
      other.wholeWord == wholeWord &&
      _setEquals(other.parts, parts);

  @override
  int get hashCode => Object.hash(
    text,
    caseSensitive,
    wholeWord,
    parts == null ? null : Object.hashAllUnordered(parts!),
  );

  @override
  String toString() =>
      'SearchQuery("$text"${caseSensitive ? ', caseSensitive' : ''}'
      '${wholeWord ? ', wholeWord' : ''})';
}

bool _setEquals(Set<int>? a, Set<int>? b) {
  if (a == null || b == null) return a == b;
  return a.length == b.length && a.containsAll(b);
}

/// One match of a [SearchQuery].
final class SearchHit {
  const SearchHit({
    required this.partIndex,
    required this.start,
    required this.end,
    this.rects = const [],
    this.context,
  });

  final int partIndex;

  /// Offsets into `PartText.text` (UTF-16 code units), end exclusive.
  final int start;
  final int end;

  /// Highlight rectangles in part points.
  final List<Rect> rects;

  /// A short excerpt around the match, for result lists.
  final String? context;

  @override
  String toString() => 'SearchHit(part $partIndex, $start..$end)';
}
