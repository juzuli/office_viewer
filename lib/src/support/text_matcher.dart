/// A match found by [TextMatcher]: offsets into the **original** string.
final class TextMatch {
  const TextMatch(this.start, this.end);

  /// UTF-16 code-unit offsets into the original text, end exclusive.
  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      other is TextMatch && other.start == start && other.end == end;
  @override
  int get hashCode => Object.hash(start, end);
  @override
  String toString() => 'TextMatch($start, $end)';
}

/// Literal text search with the normalisation a document viewer needs.
///
/// The haystack and the needle are both normalised: case folded (locale
/// independent, so Turkish dotted/dotless i behave the same everywhere),
/// non-breaking spaces become spaces, soft hyphens vanish, typographic
/// ligatures expand (`ﬁ` -> `fi`) and runs of whitespace collapse to one
/// space. An offset map translates matches in the normalised text back to
/// offsets in the original, so highlight rectangles line up.
final class TextMatcher {
  /// Normalises [source] once; [find] can then be called many times.
  TextMatcher(this.source, {this.caseSensitive = false}) {
    _build();
  }

  /// The original text.
  final String source;

  final bool caseSensitive;

  late final String _normalized;
  late final List<int> _starts; // normalized index -> original start
  late final List<int> _ends; // normalized index -> original end (exclusive)

  /// The normalised text matches are searched in.
  String get normalized => _normalized;

  /// Normalises [text] the way [find] does (without an offset map).
  static String normalize(String text, {bool caseSensitive = false}) =>
      TextMatcher(text, caseSensitive: caseSensitive)._normalized;

  /// All non-overlapping matches of [needle], in order. An empty needle (or
  /// one that is only whitespace after normalisation... a single space is
  /// allowed) yields nothing. [max] caps the result.
  List<TextMatch> find(String needle, {bool wholeWord = false, int? max}) {
    final n = normalize(needle, caseSensitive: caseSensitive);
    if (n.isEmpty) return const [];
    final out = <TextMatch>[];
    var from = 0;
    while (true) {
      final i = _normalized.indexOf(n, from);
      if (i < 0) break;
      final j = i + n.length;
      if (!wholeWord || _isWholeWord(i, j)) {
        out.add(TextMatch(_starts[i], _ends[j - 1]));
        if (max != null && out.length >= max) break;
        from = j;
      } else {
        from = i + 1;
      }
    }
    return out;
  }

  /// Maps an offset in [normalized] to the original text.
  int originalOffset(int normalizedIndex) {
    if (normalizedIndex <= 0) return 0;
    if (normalizedIndex >= _starts.length) return source.length;
    return _starts[normalizedIndex];
  }

  bool _isWholeWord(int start, int end) {
    bool isWord(int unit) =>
        (unit >= 0x30 && unit <= 0x39) ||
        (unit >= 0x41 && unit <= 0x5A) ||
        (unit >= 0x61 && unit <= 0x7A) ||
        unit == 0x5F ||
        unit > 0x7F && !_isOtherSeparator(unit);
    if (start > 0 && isWord(_normalized.codeUnitAt(start - 1))) return false;
    if (end < _normalized.length && isWord(_normalized.codeUnitAt(end))) {
      return false;
    }
    return true;
  }

  static bool _isOtherSeparator(int unit) =>
      unit == 0x2013 ||
      unit == 0x2014 ||
      unit == 0x2018 ||
      unit == 0x2019 ||
      unit == 0x201C ||
      unit == 0x201D ||
      unit == 0x2026 ||
      unit == 0x00B7;

  void _build() {
    final buf = StringBuffer();
    final starts = <int>[];
    final ends = <int>[];
    var lastWasSpace = false;

    void emit(String s, int from, int to) {
      for (var k = 0; k < s.length; k++) {
        buf.writeCharCode(s.codeUnitAt(k));
        starts.add(from);
        ends.add(to);
      }
    }

    var i = 0;
    while (i < source.length) {
      final unit = source.codeUnitAt(i);
      var len = 1;
      var cp = unit;
      if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < source.length) {
        final lo = source.codeUnitAt(i + 1);
        if (lo >= 0xDC00 && lo <= 0xDFFF) {
          cp = 0x10000 + ((unit - 0xD800) << 10) + (lo - 0xDC00);
          len = 2;
        }
      }
      final from = i;
      final to = i + len;
      i = to;

      if (cp == 0x00AD) continue; // soft hyphen
      if (_isSpace(cp)) {
        if (lastWasSpace) {
          ends[ends.length - 1] = to; // collapsed run extends the match end
        } else {
          emit(' ', from, to);
          lastWasSpace = true;
        }
        continue;
      }
      lastWasSpace = false;
      final lig = _ligatures[cp];
      if (lig != null) {
        emit(caseSensitive ? lig : lig.toLowerCase(), from, to);
        continue;
      }
      var ch = String.fromCharCode(cp);
      if (!caseSensitive) ch = ch.toLowerCase();
      emit(ch, from, to);
    }
    _normalized = buf.toString();
    _starts = starts;
    _ends = ends;
  }

  static bool _isSpace(int cp) =>
      cp == 0x20 ||
      cp == 0x09 ||
      cp == 0x0A ||
      cp == 0x0B ||
      cp == 0x0C ||
      cp == 0x0D ||
      cp == 0xA0 ||
      cp == 0x1680 ||
      (cp >= 0x2000 && cp <= 0x200A) ||
      cp == 0x2028 ||
      cp == 0x2029 ||
      cp == 0x202F ||
      cp == 0x205F ||
      cp == 0x3000;

  static const Map<int, String> _ligatures = {
    0xFB00: 'ff',
    0xFB01: 'fi',
    0xFB02: 'fl',
    0xFB03: 'ffi',
    0xFB04: 'ffl',
    0xFB05: 'st',
    0xFB06: 'st',
  };
}
