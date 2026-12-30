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

/// Text drawn on top of a laid-out paragraph: tab leaders and baseline-shifted
/// (super/subscript) runs. Positions are relative to the paragraph origin.
class ParagraphOverlay {
  ParagraphOverlay(this.paragraph, this.offset, {this.clip});

  final ui.Paragraph paragraph;
  final ui.Offset offset;

  /// Clip in paragraph space (a leader never leaves its tab gap).
  final ui.Rect? clip;
}

/// A native paragraph and its [ParagraphOverlay]s.
class BuiltParagraph {
  BuiltParagraph(this.paragraph, this.overlays);

  final ui.Paragraph paragraph;
  final List<ParagraphOverlay> overlays;

  void dispose() {
    paragraph.dispose();
    for (final o in overlays) {
      o.paragraph.dispose();
    }
  }
}

/// Reduced size of super/subscript text, and how far it moves (fractions of
/// the run's font size).
const double _shiftScale = 0.65;
const double _superRaise = 0.34;
const double _subDrop = 0.12;
const double _smallCapsScale = 0.8;
const int _maxTabs = 12;
const int _maxShiftedChars = 240;

typedef _Span = ({int start, int end, ComputedRunStyle style});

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
  final built = buildParagraphEx(para, width, fonts, layout: layout);
  for (final o in built.overlays) {
    o.paragraph.dispose();
  }
  return built.paragraph;
}

/// [buildParagraph] plus the overlays tabs and baseline shifts need.
/// [leftOffsetPt] is the distance from the text area's left edge to the
/// paragraph's origin (tab stops are measured from the text area).
BuiltParagraph buildParagraphEx(
  TextPara para,
  double width,
  FontRegistry fonts, {
  bool layout = true,
  double leftOffsetPt = 0,
}) {
  final text = para.text;
  final ps = para.style;
  final shift = ps.indentFirstPt > 0.5 ? 1 : 0;
  final tabAt = <int>[
    if (!ps.rtl)
      for (var i = 0; i < text.length; i++)
        if (text.codeUnitAt(i) == 0x09) i,
  ];
  final shifted = _shiftedSpans(para);
  final w = math.max(1.0, width);

  final widths = List<double>.filled(tabAt.length, 0.01);
  final leaders = List<TabLeader>.filled(tabAt.length, TabLeader.none);
  var p = _makeParagraph(
    para,
    w,
    fonts,
    widths,
    tabAt,
    shifted.isNotEmpty,
    layout,
  );
  if (tabAt.isNotEmpty && layout) {
    for (var t = 0; t < tabAt.length; t++) {
      if (t >= _maxTabs) {
        widths[t] = ps.defaultTabPt;
        continue;
      }
      final r = _tabWidth(p, para, w, t, tabAt, shift, leftOffsetPt);
      widths[t] = r.$1;
      leaders[t] = r.$2;
      p.dispose();
      p = _makeParagraph(
        para,
        w,
        fonts,
        widths,
        tabAt,
        shifted.isNotEmpty,
        layout,
      );
    }
  }

  final overlays = <ParagraphOverlay>[];
  if (layout) {
    _tabLeaders(p, para, fonts, tabAt, leaders, shift, overlays);
    _shiftOverlays(p, para, fonts, shifted, shift, overlays);
  }
  return BuiltParagraph(p, overlays);
}

/// The ranges of [para] drawn as overlays (super/subscript).
List<_Span> _shiftedSpans(TextPara para) {
  final out = <_Span>[];
  var chars = 0;
  for (final r in para.runs) {
    if (r.style.vertAlign == VertAlign.baseline) continue;
    final start = r.start.clamp(0, para.text.length);
    final end = r.end.clamp(start, para.text.length);
    if (end == start) continue;
    chars += end - start;
    if (chars > _maxShiftedChars) return const [];
    out.add((start: start, end: end, style: r.style));
  }
  return out;
}

ui.ParagraphStyle _paragraphStyle(TextPara para, FontRegistry fonts) {
  final first = para.firstStyle;
  final family = fonts.familyFor(first.fontFamily);
  final ps = para.style;
  final exact = ps.lineSpacingExactPt;
  final multiple = ps.lineSpacingMultiple <= 0 ? 1.0 : ps.lineSpacingMultiple;
  var maxFont = first.fontSizePt <= 0 ? 11.0 : first.fontSizePt;
  for (final r in para.runs) {
    if (r.style.fontSizePt > maxFont) maxFont = r.style.fontSizePt;
  }
  return ui.ParagraphStyle(
    textAlign: ps.alignment,
    textDirection: ps.rtl ? ui.TextDirection.rtl : ui.TextDirection.ltr,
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
  );
}

ui.TextStyle _textStyle(
  ComputedRunStyle s,
  TextPara para,
  FontRegistry fonts, {
  required bool link,
  double sizeScale = 1,
  bool invisible = false,
}) {
  final ps = para.style;
  final exact = ps.lineSpacingExactPt;
  final multiple = ps.lineSpacingMultiple <= 0 ? 1.0 : ps.lineSpacingMultiple;
  final size = (s.fontSizePt <= 0 ? 11.0 : s.fontSizePt) * sizeScale;
  final highlight = s.highlight;
  final dstrike = s.doubleStrike;
  final underlined = s.underline || link;
  return ui.TextStyle(
    color: invisible
        ? const ui.Color(0x00000000)
        : (link ? _linkColor : s.color),
    fontFamily: fonts.familyFor(s.fontFamily),
    fontSize: size,
    fontWeight: s.bold ? ui.FontWeight.w700 : ui.FontWeight.w400,
    fontStyle: s.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
    decoration: _decoration(underlined, s.strike || dstrike),
    decorationStyle: dstrike && !underlined
        ? ui.TextDecorationStyle.double
        : null,
    decorationColor: invisible ? const ui.Color(0x00000000) : null,
    letterSpacing: s.letterSpacingPt == 0 ? null : s.letterSpacingPt,
    background: highlight == null || invisible
        ? null
        : (ui.Paint()..color = highlight),
    height: exact != null && exact > 0 ? null : multiple,
  );
}

ui.Paragraph _makeParagraph(
  TextPara para,
  double width,
  FontRegistry fonts,
  List<double> tabWidths,
  List<int> tabAt,
  bool hideShifted,
  bool layout,
) {
  final text = para.text;
  final first = para.firstStyle;
  final ps = para.style;
  final builder = ui.ParagraphBuilder(_paragraphStyle(para, fonts));
  final exact = ps.lineSpacingExactPt;
  final multiple = ps.lineSpacingMultiple <= 0 ? 1.0 : ps.lineSpacingMultiple;
  final family = fonts.familyFor(first.fontFamily);

  if (ps.indentFirstPt > 0.5) {
    builder.addPlaceholder(
      ps.indentFirstPt,
      0.01,
      ui.PlaceholderAlignment.baseline,
      baseline: ui.TextBaseline.alphabetic,
    );
  }

  var tabNo = 0;

  void addChunk(String chunk, ComputedRunStyle s, bool link) {
    if (chunk.isEmpty) return;
    final shiftedRun = s.vertAlign != VertAlign.baseline;
    final scale = shiftedRun ? _shiftScale : 1.0;
    final hide = shiftedRun && hideShifted;
    if (s.allCaps || !s.smallCaps) {
      builder.pushStyle(
        _textStyle(
          s,
          para,
          fonts,
          link: link,
          sizeScale: scale,
          invisible: hide,
        ),
      );
      builder.addText(s.allCaps ? _upperCase(chunk) : chunk);
      builder.pop();
      return;
    }
    // Small caps: lowercase letters become capitals at a reduced size.
    var i = 0;
    while (i < chunk.length) {
      final lower = _isLower(chunk[i]);
      var j = i + 1;
      while (j < chunk.length && _isLower(chunk[j]) == lower) {
        j++;
      }
      var piece = chunk.substring(i, j);
      var pieceScale = scale;
      if (lower) {
        final up = piece.toUpperCase();
        if (up.length == piece.length) {
          piece = up;
          pieceScale = scale * _smallCapsScale;
        }
      }
      builder.pushStyle(
        _textStyle(
          s,
          para,
          fonts,
          link: link,
          sizeScale: pieceScale,
          invisible: hide,
        ),
      );
      builder.addText(piece);
      builder.pop();
      i = j;
    }
  }

  void addSegment(int start, int end, ComputedRunStyle s, bool link) {
    if (end <= start) return;
    final seg = text.substring(start, end);
    if (tabAt.isEmpty || !seg.contains('\t')) {
      addChunk(seg, s, link);
      return;
    }
    var from = 0;
    while (from <= seg.length) {
      final tab = seg.indexOf('\t', from);
      final stop = tab < 0 ? seg.length : tab;
      addChunk(seg.substring(from, stop), s, link);
      if (tab < 0) break;
      builder.addPlaceholder(
        tabNo < tabWidths.length ? tabWidths[tabNo] : 0.01,
        0.01,
        ui.PlaceholderAlignment.baseline,
        baseline: ui.TextBaseline.alphabetic,
      );
      tabNo++;
      from = tab + 1;
    }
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
    // Nothing to draw; the height comes from the style.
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
  if (layout) p.layout(ui.ParagraphConstraints(width: width));
  return p;
}

bool _isLower(String ch) {
  final u = ch.toUpperCase();
  return u != ch && u.length == ch.length && ch.toLowerCase() == ch;
}

/// [s] in capitals, code point by code point. A letter whose capital has
/// another length (`ß`) is left alone, so text offsets stay valid.
String _upperCase(String s) {
  final out = StringBuffer();
  for (final rune in s.runes) {
    final ch = String.fromCharCode(rune);
    final up = ch.toUpperCase();
    out.write(up.length == ch.length ? up : ch);
  }
  return out.toString();
}

/// The baseline of the line holding code unit [offset].
double _baselineAt(ui.Paragraph p, int offset) {
  final line = p.getLineNumberAt(offset);
  final m = line == null ? null : p.getLineMetricsAt(line);
  return m?.baseline ?? p.alphabeticBaseline;
}

/// Width tab [t] must have so the text after it lines up at its stop, and
/// the leader of that stop.
(double, TabLeader) _tabWidth(
  ui.Paragraph p,
  TextPara para,
  double width,
  int t,
  List<int> tabAt,
  int shift,
  double leftOffsetPt,
) {
  final ps = para.style;
  final phIndex = t + (shift > 0 ? 1 : 0);
  final boxes = p.getBoxesForPlaceholders();
  if (phIndex >= boxes.length) return (ps.defaultTabPt, TabLeader.none);
  final box = boxes[phIndex];
  final x = box.left + leftOffsetPt;
  final baseline = _baselineAt(p, tabAt[t] + shift);

  TabStop? stop;
  for (final s in ps.tabs) {
    if (s.posPt > x + 0.5) {
      stop = s;
      break;
    }
  }
  double stopX;
  var align = TabAlign.left;
  if (stop != null) {
    stopX = stop.posPt;
    align = stop.align;
  } else {
    final grid = ps.defaultTabPt <= 0 ? 36.0 : ps.defaultTabPt;
    stopX = ((x + 0.5) / grid).floor() * grid + grid;
  }

  var after = 0.0;
  if (align != TabAlign.left) {
    final text = para.text;
    final segStart = tabAt[t] + 1;
    var segEnd = t + 1 < tabAt.length ? tabAt[t + 1] : text.length;
    final nl = text.indexOf('\n', segStart);
    if (nl >= 0 && nl < segEnd) segEnd = nl;
    var measureEnd = segEnd;
    if (align == TabAlign.decimal) {
      final seg = text.substring(segStart, segEnd);
      final dot = seg.indexOf(RegExp(r'[.,]'));
      if (dot >= 0) measureEnd = segStart + dot;
    }
    if (measureEnd > segStart) {
      var lo = double.infinity, hi = -double.infinity;
      for (final b in p.getBoxesForRange(
        segStart + shift,
        measureEnd + shift,
      )) {
        if (b.top < baseline && baseline < b.bottom) {
          lo = math.min(lo, b.left);
          hi = math.max(hi, b.right);
        }
      }
      if (hi > lo) after = hi - lo;
    }
    if (align == TabAlign.center) after /= 2;
  }
  final room = math.max(0.01, width - box.left);
  return (
    (stopX - x - after).clamp(0.01, room).toDouble(),
    stop?.leader ?? TabLeader.none,
  );
}

String _leaderChar(TabLeader l) => switch (l) {
  TabLeader.dot => '.',
  TabLeader.hyphen => '-',
  TabLeader.underscore => '_',
  TabLeader.none => '',
};

void _tabLeaders(
  ui.Paragraph p,
  TextPara para,
  FontRegistry fonts,
  List<int> tabAt,
  List<TabLeader> leaders,
  int shift,
  List<ParagraphOverlay> out,
) {
  if (tabAt.isEmpty || leaders.every((l) => l == TabLeader.none)) return;
  final boxes = p.getBoxesForPlaceholders();
  for (var t = 0; t < tabAt.length && t < _maxTabs; t++) {
    if (leaders[t] == TabLeader.none) continue;
    final phIndex = t + (shift > 0 ? 1 : 0);
    if (phIndex >= boxes.length) break;
    final box = boxes[phIndex];
    final gap = box.right - box.left;
    if (gap < 3) continue;
    final ch = _leaderChar(leaders[t]);
    final style = _styleAt(para, tabAt[t]);
    final probe = _singleLine(fonts, style, ch * 8);
    final charW = probe.maxIntrinsicWidth / 8;
    probe.dispose();
    if (charW <= 0.2) continue;
    final n = (gap / charW).floor();
    if (n < 1) continue;
    final leader = _singleLine(fonts, style, ch * n);
    final baseline = _baselineAt(p, tabAt[t] + shift);
    out.add(
      ParagraphOverlay(
        leader,
        ui.Offset(
          box.right - leader.maxIntrinsicWidth,
          baseline - leader.alphabeticBaseline,
        ),
        clip: ui.Rect.fromLTRB(
          box.left,
          baseline - 60,
          box.right,
          baseline + 40,
        ),
      ),
    );
  }
}

ComputedRunStyle _styleAt(TextPara para, int offset) {
  for (final r in para.runs) {
    if (r.start <= offset && offset < r.end) return r.style;
  }
  return para.firstStyle;
}

ui.Paragraph _singleLine(
  FontRegistry fonts,
  ComputedRunStyle style,
  String text, {
  double sizeScale = 1,
}) {
  final size = (style.fontSizePt <= 0 ? 11.0 : style.fontSizePt) * sizeScale;
  final family = fonts.familyFor(style.fontFamily);
  final b = ui.ParagraphBuilder(
    ui.ParagraphStyle(fontFamily: family, fontSize: size, height: 1.0),
  );
  b.pushStyle(
    ui.TextStyle(
      color: style.color,
      fontFamily: family,
      fontSize: size,
      fontWeight: style.bold ? ui.FontWeight.w700 : ui.FontWeight.w400,
      fontStyle: style.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
      decoration: _decoration(style.underline, style.strike),
      letterSpacing: style.letterSpacingPt == 0 ? null : style.letterSpacingPt,
      height: 1.0,
    ),
  );
  b.addText(text);
  b.pop();
  final p = b.build();
  p.layout(const ui.ParagraphConstraints(width: 100000));
  return p;
}

void _shiftOverlays(
  ui.Paragraph p,
  TextPara para,
  FontRegistry fonts,
  List<_Span> spans,
  int shift,
  List<ParagraphOverlay> out,
) {
  for (final span in spans) {
    final style = span.style;
    final drop =
        style.fontSizePt *
        (style.baselineShift != 0
            ? -style.baselineShift
            : style.vertAlign == VertAlign.superscript
            ? -_superRaise
            : _subDrop);
    var next = span.start;
    for (var i = span.start; i < span.end; i = next) {
      // A surrogate pair is one character: half of it cannot be drawn.
      final pair =
          (para.text.codeUnitAt(i) & 0xFC00) == 0xD800 && i + 1 < span.end;
      next = i + (pair ? 2 : 1);
      final ch = para.text.substring(i, next);
      if (ch == '\n' || ch == '\t') continue;
      final boxes = p.getBoxesForRange(i + shift, next + shift);
      if (boxes.isEmpty) continue;
      final box = boxes.first;
      final capital = style.allCaps || (style.smallCaps && _isLower(ch));
      final over = _singleLine(
        fonts,
        style,
        capital ? _upperCase(ch) : ch,
        sizeScale: _shiftScale,
      );
      final baseline = _baselineAt(p, i + shift);
      out.add(
        ParagraphOverlay(
          over,
          ui.Offset(box.left, baseline - over.alphabeticBaseline + drop),
        ),
      );
    }
  }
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
    this.overlays = const [],
  });

  final TextPara source;
  final ui.Paragraph paragraph;
  final ui.Paragraph? marker;

  /// Tab leaders and shifted runs, drawn over [paragraph].
  final List<ParagraphOverlay> overlays;

  /// Offset of the paragraph inside the block box.
  final double dx;
  final double dy;
  final double width;
  final double markerDx;

  /// This paragraph and its marker, [x] further right.
  LaidOutPara movedBy(double x) => LaidOutPara(
    source: source,
    paragraph: paragraph,
    dx: dx + x,
    dy: dy,
    width: width,
    marker: marker,
    markerDx: markerDx + x,
    overlays: overlays,
  );

  void dispose() {
    paragraph.dispose();
    marker?.dispose();
    for (final o in overlays) {
      o.paragraph.dispose();
    }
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
    final built = buildParagraphEx(para, w, fonts, leftOffsetPt: dx);
    final paragraph = built.paragraph;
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
        overlays: built.overlays,
      ),
    );
    y += h + (range == null ? ps.spaceAfterPt : 0);
    height = y;
  }
  return LaidOutBlock(
    block.anchorCenter ? _centred(out, width) : out,
    height,
    lineTop: lineTop,
  );
}

/// Moves [paras] so that the block, as wide as its widest line, sits in the
/// middle of [width].
List<LaidOutPara> _centred(List<LaidOutPara> paras, double width) {
  var used = 0.0;
  for (final p in paras) {
    for (final line in p.paragraph.computeLineMetrics()) {
      used = math.max(used, p.dx + line.width + p.source.style.indentRightPt);
    }
  }
  final half = math.max(0.0, width - used) / 2;
  return [
    for (final p in paras)
      p.movedBy(switch (p.source.style.alignment) {
        ui.TextAlign.center => 0,
        ui.TextAlign.right || ui.TextAlign.end => -half,
        _ => half,
      }),
  ];
}
