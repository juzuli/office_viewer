import 'dart:math' as math;
import 'dart:ui' as ui;

import '../fonts/font_registry.dart';
import '../model/style.dart';
import '../model/text_block.dart';

const ui.Color _linkColor = ui.Color(0xFF0563C1);

ui.TextDecoration _decoration(bool underline, bool strike) {
  if (underline && strike) {
    return ui.TextDecoration.combine([
      ui.TextDecoration.underline,
      ui.TextDecoration.lineThrough,
    ]);
  }
  if (underline) return ui.TextDecoration.underline;
  if (strike) return ui.TextDecoration.lineThrough;
  return ui.TextDecoration.none;
}

/// Builds the native paragraph for [para] laid out at [width] (UI isolate
/// only). Multi-run styling, link styling, line spacing and a positive
/// first-line indent are applied here; left/right indents are the caller's
/// business (it narrows [width] and offsets the paragraph).
ui.Paragraph buildParagraph(
  TextPara para,
  double width,
  FontRegistry fonts, {
  bool layout = true,
}) {
  final text = para.text;
  final first = para.firstStyle;
  final family = fonts.familyFor(first.fontFamily);
  final ps = para.style;
  final exact = ps.lineSpacingExactPt;
  final multiple = ps.lineSpacingMultiple <= 0 ? 1.0 : ps.lineSpacingMultiple;
  var maxFont = first.fontSizePt <= 0 ? 11.0 : first.fontSizePt;
  for (final r in para.runs) {
    if (r.style.fontSizePt > maxFont) maxFont = r.style.fontSizePt;
  }

  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(
      textAlign: ps.alignment,
      fontFamily: family,
      fontSize: first.fontSizePt <= 0 ? 11 : first.fontSizePt,
      height: exact != null && exact > 0 ? null : multiple,
      strutStyle: exact != null && exact > 0
          ? ui.StrutStyle(
              fontFamily: family,
              fontSize: maxFont,
              height: exact / maxFont,
              forceStrutHeight: true,
              leading: 0,
            )
          : null,
    ),
  );

  if (ps.indentFirstPt > 0.5) {
    builder.addPlaceholder(
      ps.indentFirstPt,
      0.01,
      ui.PlaceholderAlignment.baseline,
      baseline: ui.TextBaseline.alphabetic,
    );
  }

  void addSegment(int start, int end, ComputedRunStyle s, bool link) {
    if (end <= start) return;
    final size = s.fontSizePt <= 0 ? 11.0 : s.fontSizePt;
    builder.pushStyle(
      ui.TextStyle(
        color: link ? _linkColor : s.color,
        fontFamily: fonts.familyFor(s.fontFamily),
        fontSize: size,
        fontWeight: s.bold ? ui.FontWeight.w700 : ui.FontWeight.w400,
        fontStyle: s.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
        decoration: _decoration(s.underline || link, s.strike),
        height: exact != null && exact > 0 ? null : multiple,
      ),
    );
    builder.addText(text.substring(start, end));
    builder.pop();
  }

  // Segment boundaries: run edges and link edges.
  final cuts = <int>{0, text.length};
  for (final r in para.runs) {
    cuts
      ..add(r.start.clamp(0, text.length))
      ..add(r.end.clamp(0, text.length));
  }
  for (final l in para.links) {
    cuts
      ..add(l.start.clamp(0, text.length))
      ..add(l.end.clamp(0, text.length));
  }
  final sorted = cuts.toList()..sort();
  if (text.isEmpty) {
    addSegment(
      0,
      0,
      first,
      false,
    ); // nothing; height comes from the strut/style
    builder.pushStyle(
      ui.TextStyle(
        fontFamily: family,
        fontSize: first.fontSizePt <= 0 ? 11 : first.fontSizePt,
        height: exact != null && exact > 0 ? null : multiple,
      ),
    );
    builder.addText(' ');
    builder.pop();
  }
  var runIdx = 0;
  for (var i = 0; i + 1 < sorted.length; i++) {
    final a = sorted[i], b = sorted[i + 1];
    if (b <= a) continue;
    while (runIdx + 1 < para.runs.length && para.runs[runIdx].end <= a) {
      runIdx++;
    }
    final run = para.runs.isEmpty ? null : para.runs[runIdx];
    final style = run != null && run.start <= a && a < run.end
        ? run.style
        : (run != null && a >= run.end ? run.style : first);
    final link = para.links.any((l) => l.start <= a && b <= l.end);
    addSegment(a, b, style, link);
  }

  final p = builder.build();
  if (layout) p.layout(ui.ParagraphConstraints(width: math.max(1.0, width)));
  return p;
}

/// Heights of the lines of a laid-out [paragraph].
List<double> lineHeights(ui.Paragraph paragraph) => [
  for (final m in paragraph.computeLineMetrics()) m.height,
];

/// One laid-out paragraph of a [LaidOutBlock].
class LaidOutPara {
  LaidOutPara({
    required this.source,
    required this.paragraph,
    required this.dx,
    required this.dy,
    required this.width,
    this.marker,
    this.markerDx = 0,
  });

  final TextPara source;
  final ui.Paragraph paragraph;
  final ui.Paragraph? marker;

  /// Offset of the paragraph inside the block box.
  final double dx;
  final double dy;
  final double width;
  final double markerDx;

  void dispose() {
    paragraph.dispose();
    marker?.dispose();
  }
}

/// A text block laid out at one width.
class LaidOutBlock {
  LaidOutBlock(this.paras, this.contentHeight, {this.lineTop = 0});

  final List<LaidOutPara> paras;

  /// Height of the stacked paragraphs (lines in range only, for a split).
  final double contentHeight;

  /// For a [LineRange] block: the top of the first shown line in the whole
  /// paragraph (the paragraph is drawn that much higher).
  final double lineTop;

  /// Native memory estimate (paragraph glyph runs are roughly 24 bytes/char).
  int get estimatedBytes {
    var n = 256;
    for (final p in paras) {
      n += 512 + p.source.text.length * 24;
    }
    return n;
  }

  void dispose() {
    for (final p in paras) {
      p.dispose();
    }
  }
}

/// Lays out [block] in a box [width] wide: paragraphs stacked with their
/// spacing; list markers in the gutter; only the lines of `lineRange` when set.
LaidOutBlock layoutTextBlock(
  TextBlock block,
  double width,
  FontRegistry fonts,
) {
  final out = <LaidOutPara>[];
  var y = 0.0;
  var lineTop = 0.0;
  var height = 0.0;
  final range = block.lineRange;
  for (var i = 0; i < block.paras.length; i++) {
    final para = block.paras[i];
    final ps = para.style;
    final hanging = ps.indentFirstPt < 0 && para.marker == null
        ? ps.indentFirstPt
        : 0.0;
    final dx = math.max(0.0, ps.indentLeftPt + hanging);
    final w = math.max(1.0, width - dx - ps.indentRightPt);
    final paragraph = buildParagraph(para, w, fonts);
    ui.Paragraph? marker;
    var markerDx = 0.0;
    final m = para.marker;
    if (m != null) {
      final gutter = m.gutterPt;
      marker = buildParagraph(
        TextPara(
          text: m.text,
          runs: [StyledRun(start: 0, end: m.text.length, style: m.style)],
          style: ComputedParaStyle(
            alignment: ui.TextAlign.right,
            lineSpacingMultiple: ps.lineSpacingMultiple,
            lineSpacingExactPt: ps.lineSpacingExactPt,
          ),
        ),
        gutter - 3,
        fonts,
      );
      markerDx = dx - gutter;
    }
    if (i > 0 || range == null) y += ps.spaceBeforePt;
    var h = paragraph.height;
    var dy = y;
    if (range != null) {
      final heights = lineHeights(paragraph);
      final start = range.start.clamp(0, heights.length);
      final end = range.end.clamp(start, heights.length);
      for (var k = 0; k < start; k++) {
        lineTop += heights[k];
      }
      h = 0;
      for (var k = start; k < end; k++) {
        h += heights[k];
      }
      dy = y - lineTop;
    }
    out.add(
      LaidOutPara(
        source: para,
        paragraph: paragraph,
        dx: dx,
        dy: dy,
        width: w,
        marker: marker,
        markerDx: markerDx,
      ),
    );
    y += h + (range == null ? ps.spaceAfterPt : 0);
    height = y;
  }
  return LaidOutBlock(out, height, lineTop: lineTop);
}
