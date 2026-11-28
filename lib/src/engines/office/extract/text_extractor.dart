import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../../api/text.dart';
import '../fonts/font_registry.dart';
import '../model/display_list.dart';
import '../model/text_block.dart';
import '../paint/text_layout.dart';
import '../paint/ui_scheduler.dart';

/// A link found while extracting a part: where it is (part points) and the raw
/// target string as the IR stores it (an external URL, `#name` for a bookmark
/// or location, `#slide:N` for a slide jump).
class RawLink {
  const RawLink(this.rects, this.target);

  final List<ui.Rect> rects;
  final String target;
}

/// A link over a whole shape (a slide shape with a hyperlink and no text
/// range): the shape's rectangle in part points.
class ShapeLink {
  const ShapeLink(this.rect, this.target);

  final ui.Rect rect;

  /// Same encoding as [RawLink.target].
  final String target;
}

/// The text and links of one part, plus a rough size for cache accounting.
class ExtractedPart {
  const ExtractedPart(this.text, this.links);

  final PartText text;
  final List<RawLink> links;

  int get byteSize {
    var n = 128 + text.text.length * 2;
    for (final f in text.fragments) {
      n += 112 + (f.charBoxes?.lengthInBytes ?? 0);
    }
    n += links.length * 96;
    return n;
  }
}

/// Builds [PartText] and links from the sendable display list of a part (a
/// DOCX page or a slide), using the same paragraph layout the painter uses so
/// every glyph box lines up with what is on screen.
///
/// Text comes from the **source strings** kept in each `TextBlock` (never from
/// painted glyphs); `Paragraph.getGlyphInfoAt` gives each grapheme cluster its
/// box. Group transforms and clips are honoured, lines of a paragraph split
/// across pages come out through the block's `LineRange`, and paragraphs are
/// separated by `\n`.
abstract final class DisplayListExtractor {
  /// Extracts [display]. With [sortByTop] the text blocks are read top to
  /// bottom (a stable sort), so a page's header, body and footer come out in
  /// reading order even though the paginator emits the header and footer
  /// first.
  static Future<ExtractedPart> extract({
    required int partIndex,
    required DisplayList display,
    required FontRegistry fonts,
    List<ShapeLink> shapeLinks = const [],
    bool sortByTop = false,
    bool Function()? cancelled,
  }) async {
    final blocks = <_BlockOut>[];
    final sw = Stopwatch()..start();

    Future<void> walk(
      List<DisplayOp> ops,
      _Affine m,
      ui.Rect? clip,
      int depth,
    ) async {
      for (final op in ops) {
        if (cancelled?.call() ?? false) return;
        switch (op) {
          case GroupOp():
            if (depth > 32) continue;
            final next = m.compose(op.transform);
            ui.Rect? c = clip;
            final local = op.clip;
            if (local != null) {
              final mapped = next.mapRect(local);
              c = c == null ? mapped : c.intersect(mapped);
            }
            await walk(op.children, next, c, depth + 1);
          case TextOp():
            final out = _extractBlock(op, m, clip, fonts);
            if (out != null) blocks.add(out);
            await UiScheduler.yieldIfNeeded(sw);
          case FillRectOp():
          case PathOp():
          case ImageOp():
          case ChartOp():
            break;
        }
      }
    }

    await walk(display.ops, _Affine.identity, null, 0);
    if (sortByTop) {
      final indexed = [for (var i = 0; i < blocks.length; i++) (i, blocks[i])];
      indexed.sort((a, b) {
        final c = a.$2.top.compareTo(b.$2.top);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
      blocks
        ..clear()
        ..addAll(indexed.map((e) => e.$2));
    }
    return _assemble(partIndex, blocks, shapeLinks);
  }

  static ExtractedPart _assemble(
    int partIndex,
    List<_BlockOut> blocks,
    List<ShapeLink> shapeLinks,
  ) {
    final text = StringBuffer();
    final fragments = <TextFragment>[];
    final links = <RawLink>[];
    var paragraph = 0;
    var first = true;
    for (final block in blocks) {
      for (final para in block.paras) {
        if (!first) text.write('\n');
        first = false;
        for (final line in para.lines) {
          final start = text.length;
          text.write(line.text);
          fragments.add(
            TextFragment(
              start: start,
              end: text.length,
              bounds: line.bounds,
              charBoxes: line.boxes,
              direction: line.direction,
              paragraph: paragraph,
            ),
          );
        }
        paragraph++;
        links.addAll(para.links);
      }
    }
    for (final s in shapeLinks) {
      links.add(RawLink([s.rect], s.target));
    }
    return ExtractedPart(
      PartText(
        partIndex: partIndex,
        text: text.toString(),
        fragments: fragments,
      ),
      links,
    );
  }

  static _BlockOut? _extractBlock(
    TextOp op,
    _Affine m,
    ui.Rect? clip,
    FontRegistry fonts,
  ) {
    final block = op.block;
    if (block.paras.isEmpty) return null;
    final box = op.bounds;
    if (clip != null && !_meets(m.mapRect(box), clip)) return null;
    final laid = layoutTextBlock(block, box.width, fonts);
    try {
      var top = box.top;
      final spare = box.height - laid.contentHeight;
      switch (block.vAlign) {
        case TextVAlign.top:
          break;
        case TextVAlign.middle:
          if (spare > 0) top += spare / 2;
        case TextVAlign.bottom:
          if (spare > 0) top += spare;
      }
      final range = block.lineRange;
      final out = _BlockOut(m.mapRect(box).top);
      for (final p in laid.paras) {
        final para = _extractPara(
          p,
          origin: ui.Offset(box.left + p.dx, top + p.dy),
          m: m,
          clip: clip,
          lineRange: range,
          boxClip: block.clip ? box : null,
        );
        out.paras.add(para);
      }
      return out;
    } finally {
      laid.dispose();
    }
  }

  static _ParaOut _extractPara(
    LaidOutPara p, {
    required ui.Offset origin,
    required _Affine m,
    required ui.Rect? clip,
    required LineRange? lineRange,
    required ui.Rect? boxClip,
  }) {
    final source = p.source;
    final text = source.text;
    final out = _ParaOut();
    if (text.isEmpty) return out;
    final para = p.paragraph;
    // A positive first-line indent is a placeholder character in the
    // paragraph, which shifts every code-unit offset by one.
    final shift = source.style.indentFirstPt > 0.5 ? 1 : 0;
    final total = text.length + shift;

    // Lines as code-unit ranges of the native paragraph.
    final lines = <ui.TextRange>[];
    var o = 0;
    while (o < total) {
      var r = para.getLineBoundary(ui.TextPosition(offset: o));
      if (r.end <= o || r.start > o) r = ui.TextRange(start: o, end: o + 1);
      lines.add(r);
      o = r.end;
    }
    var from = 0;
    var to = lines.length;
    if (lineRange != null) {
      from = lineRange.start.clamp(0, lines.length);
      to = lineRange.end.clamp(from, lines.length);
    }
    final spanRects = <LinkSpan, List<ui.Rect>>{};
    for (var li = from; li < to; li++) {
      final r = lines[li];
      final ls = math.max(0, r.start - shift);
      final le = math.min(text.length, r.end - shift);
      if (le <= ls) continue;
      final boxes = Float32List((le - ls) * 4);
      var bounds = ui.Rect.zero;
      var haveBounds = false;
      var direction = ui.TextDirection.ltr;
      var seenDirection = false;
      var u = ls;
      while (u < le) {
        final g = para.getGlyphInfoAt(u + shift);
        ui.Rect cell;
        var next = u + 1;
        if (g == null) {
          // No glyph (a placeholder, or the paragraph end): reuse the
          // previous box, or the line start.
          cell = haveBounds
              ? ui.Rect.fromLTWH(bounds.right, bounds.top, 0, bounds.height)
              : ui.Rect.zero;
        } else {
          cell = g.graphemeClusterLayoutBounds;
          final cluster = g.graphemeClusterCodeUnitRange;
          next = math.max(u + 1, cluster.end - shift);
          if (!seenDirection) {
            direction = g.writingDirection;
            seenDirection = true;
          }
        }
        final partRect = m.mapRect(cell.shift(origin));
        for (var k = u; k < math.min(next, le); k++) {
          final i = (k - ls) * 4;
          boxes[i] = partRect.left;
          boxes[i + 1] = partRect.top;
          boxes[i + 2] = partRect.right;
          boxes[i + 3] = partRect.bottom;
        }
        bounds = haveBounds ? bounds.expandToInclude(partRect) : partRect;
        haveBounds = true;
        u = next;
      }
      if (!haveBounds) continue;
      // Lines scrolled out of a clipped frame are not on the part.
      if (boxClip != null &&
          lineRange == null &&
          !_meets(bounds, m.mapRect(boxClip))) {
        continue;
      }
      if (clip != null && !_meets(bounds, clip)) continue;
      out.lines.add(
        _LineOut(
          text: text.substring(ls, le),
          boxes: boxes,
          bounds: bounds,
          direction: direction,
        ),
      );
      for (final link in source.links) {
        final lo = math.max(ls, link.start);
        final hi = math.min(le, link.end);
        if (lo >= hi) continue;
        ui.Rect? rect;
        for (var k = lo; k < hi; k++) {
          final i = (k - ls) * 4;
          final b = ui.Rect.fromLTRB(
            boxes[i],
            boxes[i + 1],
            boxes[i + 2],
            boxes[i + 3],
          );
          rect = rect == null ? b : rect.expandToInclude(b);
        }
        if (rect != null) (spanRects[link] ??= []).add(rect);
      }
    }
    for (final e in spanRects.entries) {
      out.links.add(RawLink(e.value, e.key.target));
    }
    return out;
  }

  static bool _meets(ui.Rect a, ui.Rect b) =>
      a.right >= b.left &&
      a.left <= b.right &&
      a.bottom >= b.top &&
      a.top <= b.bottom;
}

class _BlockOut {
  _BlockOut(this.top);
  final double top;
  final List<_ParaOut> paras = [];
}

class _ParaOut {
  final List<_LineOut> lines = [];
  final List<RawLink> links = [];
}

class _LineOut {
  _LineOut({
    required this.text,
    required this.boxes,
    required this.bounds,
    required this.direction,
  });

  final String text;
  final Float32List boxes;
  final ui.Rect bounds;
  final ui.TextDirection direction;
}

/// A 2D affine map (the 2D part of a display-list group matrix).
class _Affine {
  const _Affine(this.a, this.b, this.c, this.d, this.tx, this.ty);

  static const identity = _Affine(1, 0, 0, 1, 0, 0);

  final double a, b, c, d, tx, ty;

  /// `this` after the group matrix [g] (column-major 4x4, null = identity).
  _Affine compose(Float64List? g) {
    if (g == null) return this;
    final ga = g[0], gb = g[1], gc = g[4], gd = g[5], gtx = g[12], gty = g[13];
    return _Affine(
      a * ga + c * gb,
      b * ga + d * gb,
      a * gc + c * gd,
      b * gc + d * gd,
      a * gtx + c * gty + tx,
      b * gtx + d * gty + ty,
    );
  }

  ui.Rect mapRect(ui.Rect r) {
    if (identical(this, identity)) return r;
    double x(double px, double py) => a * px + c * py + tx;
    double y(double px, double py) => b * px + d * py + ty;
    final xs = [
      x(r.left, r.top),
      x(r.right, r.top),
      x(r.right, r.bottom),
      x(r.left, r.bottom),
    ];
    final ys = [
      y(r.left, r.top),
      y(r.right, r.top),
      y(r.right, r.bottom),
      y(r.left, r.bottom),
    ];
    return ui.Rect.fromLTRB(
      xs.reduce(math.min),
      ys.reduce(math.min),
      xs.reduce(math.max),
      ys.reduce(math.max),
    );
  }
}
