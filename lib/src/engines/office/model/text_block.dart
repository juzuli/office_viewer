import 'dart:ui' show Color, TextAlign;

import 'style.dart';

/// A hyperlink over `[start, end)` of a [TextPara.text].
class LinkSpan {
  const LinkSpan({
    required this.start,
    required this.end,
    required this.target,
  });

  final int start;
  final int end;

  /// External URL, or `#name` for an in-document anchor / bookmark.
  final String target;
}

/// Styling of `[start, end)` of a [TextPara.text].
class StyledRun {
  const StyledRun({
    required this.start,
    required this.end,
    required this.style,
  });

  final int start;
  final int end;
  final ComputedRunStyle style;
}

/// A list marker (bullet or number) drawn in the gutter left of a paragraph.
class TextMarker {
  const TextMarker({
    required this.text,
    required this.style,
    this.gutterPt = 18,
  });

  final String text;
  final ComputedRunStyle style;
  final double gutterPt;
}

/// One paragraph: the source string (kept whole, for search and selection),
/// multi-run styling, paragraph style and links. Plain sendable data.
class TextPara {
  const TextPara({
    required this.text,
    required this.runs,
    this.style = const ComputedParaStyle(),
    this.links = const [],
    this.marker,
  });

  /// A single-run paragraph.
  factory TextPara.plain(
    String text,
    ComputedRunStyle run, {
    ComputedParaStyle style = const ComputedParaStyle(),
  }) => TextPara(
    text: text,
    runs: [StyledRun(start: 0, end: text.length, style: run)],
    style: style,
  );

  final String text;
  final List<StyledRun> runs;
  final ComputedParaStyle style;
  final List<LinkSpan> links;
  final TextMarker? marker;

  /// The style of the first run (or the default).
  ComputedRunStyle get firstStyle =>
      runs.isEmpty ? const ComputedRunStyle() : runs.first.style;
}

enum TextVAlign { top, middle, bottom }

/// A half-open range of lines `[start, end)` of a paragraph.
class LineRange {
  const LineRange(this.start, this.end);
  final int start;
  final int end;
}

/// Whether text may be drawn outside its box, and in which direction.
enum TextSpill {
  /// The box holds the text, or cuts it off.
  none,

  /// Text too tall for the box runs past its bottom.
  below,

  /// Text too tall for the box spills as its alignment says: both ways when
  /// centred, upwards when bottom-aligned (DrawingML shapes).
  anchored,
}

/// Text to draw inside the box of the owning `TextOp`. It is **not laid out**
/// here: the UI isolate lays it out when the part is prepared.
///
/// A block with [lineRange] holds exactly one paragraph and shows only those
/// lines (a paragraph split across pages is several blocks over the same
/// [TextPara]).
class TextBlock {
  const TextBlock({
    required this.paras,
    this.vAlign = TextVAlign.top,
    this.lineRange,
    this.clip = false,
    this.maxLines,
    this.spill = TextSpill.none,
    this.anchorCenter = false,
  });

  /// One single-paragraph, single-style block (chart labels, sheet text).
  factory TextBlock.simple(
    String text, {
    String fontFamily = 'OV Sans',
    double sizePt = 10,
    bool bold = false,
    bool italic = false,
    bool underline = false,
    Color color = const Color(0xFF000000),
    TextAlign align = TextAlign.left,
    TextVAlign vAlign = TextVAlign.top,
    TextSpill spill = TextSpill.none,
    bool clip = false,
  }) => TextBlock(
    vAlign: vAlign,
    spill: spill,
    clip: clip,
    paras: [
      TextPara.plain(
        text,
        ComputedRunStyle(
          fontFamily: fontFamily,
          fontSizePt: sizePt,
          bold: bold,
          italic: italic,
          underline: underline,
          color: color,
        ),
        style: ComputedParaStyle(alignment: align, lineSpacingMultiple: 1.0),
      ),
    ],
  );

  final List<TextPara> paras;
  final TextVAlign vAlign;
  final LineRange? lineRange;
  final TextSpill spill;

  /// Centres the block, as wide as its widest line, in the box; paragraphs
  /// keep their own alignment inside it (`a:bodyPr@anchorCtr`).
  final bool anchorCenter;

  /// Where the text starts, measured from the top of a box [boxHeight] tall.
  double topOffset(double boxHeight, double contentHeight) {
    var spare = boxHeight - contentHeight;
    if (spare < 0 && spill != TextSpill.anchored) spare = 0;
    return switch (vAlign) {
      TextVAlign.top => 0,
      TextVAlign.middle => spare / 2,
      TextVAlign.bottom => spare,
    };
  }

  /// Clip drawing to the op's box (text frames).
  final bool clip;
  final int? maxLines;

  /// The plain text of the block (paragraphs joined by `\n`).
  String get plainText => paras.map((p) => p.text).join('\n');

  /// Rough size of the data held, for cache accounting.
  int get byteSize {
    var n = 64;
    for (final p in paras) {
      n += 48 + p.text.length * 2 + p.runs.length * 40;
    }
    return n;
  }
}
