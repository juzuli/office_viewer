import 'dart:typed_data';
import 'dart:ui' show Size, TextAlign;

import '../../model/style.dart';
import '../../ooxml/drawing/shapes.dart';
import '../../ooxml/pptx/pptx_ir.dart';
import '../../ooxml/pptx/pptx_master_styles.dart';
import '../odraw/odraw_blip.dart';
import 'ppt_model.dart';
import 'ppt_records.dart';

/// A legacy presentation mapped to the PPTX IR.
class PptConversion {
  const PptConversion({required this.document, required this.media});

  /// Slides, shapes and text bodies; `PptxInheritance` and `PptxLayout` take
  /// it from here exactly as for an OOXML deck.
  final PptxDocument document;

  /// The pictures the slides reference, by the part path their
  /// [PptxPicture.imagePartPath] holds (`ppt/media/imageN.ext`).
  final Map<String, Uint8List> media;
}

/// Maps [ppt] to the IR the OOXML pipeline lays out and paints.
///
/// * Hidden slides are left out unless [includeHidden] (as the PPTX parser
///   does for `show="0"`).
/// * Master objects (the non-placeholder shapes of the slide's master) are
///   placed under the slide's own shapes when the slide shows them: the IR's
///   master shapes are only used for inheritance and are not painted.
/// * Text is fully resolved here (master text styles, runs, scheme colours,
///   bullets). Only title, centred-title and subtitle placeholders keep their
///   `placeholderType` (so the layout centres them); the IR's inheritance
///   would otherwise replace the resolved bullets of body placeholders. Runs
///   carry [RunExplicit.all] and paragraphs `resolved: true`, which tells the
///   inheritance that every value is stated and must not be replaced.
/// * A placeholder without an anchor takes the rectangle of the master
///   placeholder of the same type.
PptConversion pptToIr(PptPresentation ppt, {bool includeHidden = false}) {
  final media = <String, Uint8List>{};
  final paths = <int, String>{};

  String? pathFor(int pib) {
    final cached = paths[pib];
    if (cached != null) return cached;
    final blip = ppt.blips[pib];
    if (blip == null) return null;
    final p = 'ppt/media/image$pib.${blip.format.extension}';
    media[p] = blip.data;
    paths[pib] = p;
    return p;
  }

  final size = Size(ppt.slideWidthPt, ppt.slideHeightPt);
  final slides = <PptxSlide>[];
  for (final slide in ppt.slides) {
    if (slide.hidden && !includeHidden) continue;
    final master = ppt.masterFor(slide);
    final conv = _Conv(pathFor, master);
    final shapes = <PptxShapeNode>[];
    if (slide.showMasterObjects && master != null) {
      for (final s in master.shapes) {
        if (s.placeholder != null) continue;
        final n = conv.node(s);
        if (n != null) shapes.add(n);
      }
    }
    for (final s in slide.shapes) {
      final n = conv.node(s);
      if (n != null) shapes.add(n);
    }
    final bg = slide.background ?? master?.background ?? slide.scheme[0];
    slides.add(
      PptxSlide(
        index: slides.length,
        partPath: 'ppt/slides/slide${slide.index + 1}.xml',
        size: size,
        shapes: shapes,
        backgroundFill: SolidShapeFill(bg),
        masterStyles: master == null
            ? PptxMasterStyles.defaults
            : _masterStyles(master),
        name: 'Slide ${slides.length + 1}',
      ),
    );
  }
  return PptConversion(
    document: PptxDocument(
      slideSize: size,
      slides: slides,
      theme: PptxThemeParts(),
      warnings: ppt.warnings,
    ),
    media: media,
  );
}

PptxMasterStyles _masterStyles(PptMaster master) {
  final title = master.textStyles[PptTextType.title]?.firstOrNull;
  final other = master.textStyles[PptTextType.other]?.firstOrNull;
  return PptxMasterStyles(
    title: title == null
        ? PptxMasterStyles.defaults.title
        : _computedRun(title.run),
    titleAlign: title == null ? TextAlign.center : _align(title.para.align),
    other: other == null
        ? PptxMasterStyles.defaults.other
        : _computedRun(other.run),
    otherAlign: other == null ? TextAlign.left : _align(other.para.align),
  );
}

TextAlign _align(int a) => switch (a) {
  1 => TextAlign.center,
  2 => TextAlign.right,
  3 => TextAlign.justify,
  _ => TextAlign.left,
};

ComputedRunStyle _computedRun(PptRunStyle s) => ComputedRunStyle(
  fontFamily: s.fontName,
  fontSizePt: s.sizePt,
  bold: s.bold,
  italic: s.italic,
  underline: s.underline,
  color: s.color,
);

class _Conv {
  _Conv(this.pathFor, this.master);

  final String? Function(int pib) pathFor;
  final PptMaster? master;

  PptShape? _masterPlaceholder(String? type) {
    if (type == null || master == null) return null;
    for (final s in master!.shapes) {
      for (final c in s.all) {
        if (c.placeholder?.type == type && c.width > 0 && c.height > 0) {
          return c;
        }
      }
    }
    return null;
  }

  PptxShapeNode? node(PptShape s) {
    var x = s.x, y = s.y, w = s.width, h = s.height;
    final ph = s.placeholder?.type;
    if (w <= 0 && h <= 0 && ph != null) {
      final m = _masterPlaceholder(ph) ?? _masterPlaceholder('body');
      if (m != null) {
        x = m.x;
        y = m.y;
        w = m.width;
        h = m.height;
      }
    }
    final t = ShapeTransform(
      x: x,
      y: y,
      width: w,
      height: h,
      rotationDeg: s.rotationDeg,
      flipH: s.flipH,
      flipV: s.flipV,
      childOffsetX: s.childOffsetX,
      childOffsetY: s.childOffsetY,
      childExtentW: s.childExtentW,
      childExtentH: s.childExtentH,
    );
    switch (s.kind) {
      case PptShapeKind.group:
        final table = _asTable(s, t);
        if (table != null) return table;
        final kids = <PptxShapeNode>[];
        for (final c in s.children) {
          final n = node(c);
          if (n != null) kids.add(n);
        }
        return PptxGroup(transform: t, children: kids);
      case PptShapeKind.picture:
        final path = pathFor(s.pictureIndex ?? 0);
        if (path == null) return null;
        final c = s.crop;
        return PptxPicture(
          transform: t,
          imagePartPath: path,
          srcCrop: c == null || c.length < 4
              ? null
              : (l: c[0], t: c[1], r: c[2], b: c[3]),
        );
      case PptShapeKind.shape:
        final centered = ph == 'title' || ph == 'ctrTitle' || ph == 'subTitle';
        final line = s.line;
        return PptxShape(
          transform: t,
          placeholderType: centered ? ph : null,
          presetGeometry: s.preset,
          adjustValues: s.adjust,
          fill: s.fill,
          outline: _outline(line),
          textBody: s.text == null ? null : _body(s.text!, bullets: !centered),
          hidden: s.hidden,
          hyperlink: _link(s.hyperlink),
        );
    }
  }

  static ShapeOutline? _outline(PptLine? line) => line == null
      ? null
      : ShapeOutline(
          widthPt: line.widthPt,
          fill: SolidShapeFill(line.color),
          dash: _dashes[line.dash],
        );

  /// `MSOLINEDASHING` as on / off lengths in line widths.
  static const _dashes = <int, List<double>>{
    1: [3, 1],
    2: [1, 1],
    3: [3, 1, 1, 1],
    4: [3, 1, 1, 1, 1, 1],
    5: [1, 3],
    6: [4, 3],
    7: [8, 3],
    8: [4, 3, 1, 3],
    9: [8, 3, 1, 3],
    10: [8, 3, 1, 3, 1, 3],
  };

  /// A group of plain rectangles that tile a grid exactly is how PowerPoint
  /// 97-2003 stores a table: map it to a [PptxTable] (merged cells included).
  PptxTable? _asTable(PptShape g, ShapeTransform t) {
    final cells = g.children;
    if (cells.length < 3) return null;
    for (final c in cells) {
      if (c.kind != PptShapeKind.shape ||
          c.width <= 0 ||
          c.height <= 0 ||
          c.rotationDeg != 0 ||
          c.flipH ||
          c.flipV ||
          (c.preset != null && c.preset != 'rect')) {
        return null;
      }
    }
    List<double> edges(Iterable<double> values) {
      final sorted = values.toList()..sort();
      final out = <double>[];
      for (final v in sorted) {
        if (out.isEmpty || v - out.last > 1.0) out.add(v);
      }
      return out;
    }

    final xs = edges([
      for (final c in cells) ...[c.x, c.x + c.width],
    ]);
    final ys = edges([
      for (final c in cells) ...[c.y, c.y + c.height],
    ]);
    final cols = xs.length - 1, rows = ys.length - 1;
    if (cols < 2 || rows < 2 || cols * rows > 600) return null;
    int index(List<double> e, double v) {
      var best = 0;
      for (var i = 1; i < e.length; i++) {
        if ((e[i] - v).abs() < (e[best] - v).abs()) best = i;
      }
      return best;
    }

    final grid = List.generate(rows, (_) => List<PptShape?>.filled(cols, null));
    final origin = <PptShape, (int, int, int, int)>{};
    for (final c in cells) {
      final c0 = index(xs, c.x), c1 = index(xs, c.x + c.width);
      final r0 = index(ys, c.y), r1 = index(ys, c.y + c.height);
      if (c1 <= c0 || r1 <= r0) return null;
      for (var r = r0; r < r1; r++) {
        for (var k = c0; k < c1; k++) {
          if (grid[r][k] != null) return null; // overlapping: not a grid
          grid[r][k] = c;
        }
      }
      origin[c] = (r0, c0, r1 - r0, c1 - c0);
    }
    for (final row in grid) {
      if (row.any((c) => c == null)) return null; // gaps: not a grid
    }

    final sx = g.childExtentW > 0 ? g.width / g.childExtentW : 1.0;
    final sy = g.childExtentH > 0 ? g.height / g.childExtentH : 1.0;
    final tableRows = <PptxTableRow>[];
    for (var r = 0; r < rows; r++) {
      final tableCells = <PptxTableCell>[];
      for (var k = 0; k < cols; k++) {
        final shape = grid[r][k]!;
        final (r0, c0, rs, cs) = origin[shape]!;
        if (r != r0 || k != c0) {
          tableCells.add(
            PptxTableCell(text: '', hMerge: r == r0, vMerge: r != r0),
          );
          continue;
        }
        final body = shape.text == null
            ? null
            : _body(shape.text!, bullets: true);
        var first = const ComputedRunStyle();
        if (body != null) {
          for (final p in body.paragraphs) {
            if (p.runs.isNotEmpty) {
              first = p.runs.first.style;
              break;
            }
          }
        }
        final fill = shape.fill;
        final fillColor = switch (fill) {
          SolidShapeFill(:final color) => color,
          GradientShapeFill(:final stops) when stops.isNotEmpty =>
            stops.first.color,
          _ => null,
        };
        final edge = _outline(shape.line) ?? const ShapeOutline(widthPt: 0);
        tableCells.add(
          PptxTableCell(
            text: body == null
                ? ''
                : body.paragraphs
                      .map((p) => p.runs.map((r) => r.text).join())
                      .where((x) => x.isNotEmpty)
                      .join('\n'),
            style: first,
            fill: fillColor,
            noFill: fillColor == null,
            body: body,
            gridSpan: cs,
            rowSpan: rs,
            borderLeft: edge,
            borderRight: edge,
            borderTop: edge,
            borderBottom: edge,
          ),
        );
      }
      tableRows.add(
        PptxTableRow(heightPt: (ys[r + 1] - ys[r]) * sy, cells: tableCells),
      );
    }
    return PptxTable(
      transform: t.copyWith(
        x: t.x + (xs.first - g.childOffsetX) * sx,
        y: t.y + (ys.first - g.childOffsetY) * sy,
        width: (xs.last - xs.first) * sx,
        height: (ys.last - ys.first) * sy,
        childOffsetX: 0,
        childOffsetY: 0,
        childExtentW: 0,
        childExtentH: 0,
      ),
      columnWidthsPt: [for (var i = 0; i < cols; i++) (xs[i + 1] - xs[i]) * sx],
      rows: tableRows,
    );
  }

  PptxTextBody _body(PptTextBody b, {required bool bullets}) => PptxTextBody(
    paragraphs: [
      for (final p in b.paragraphs)
        PptxParagraph(
          resolved: true,
          level: p.level,
          // Titles and subtitles never draw a bullet (as before the IR marked
          // paragraphs resolved, when the inheritance dropped it for them).
          bullet: bullets ? p.style.bullet : null,
          style: ComputedParaStyle(
            alignment: _align(p.style.align),
            lineSpacingMultiple: p.style.lineSpacingMultiple ?? 1.15,
            lineSpacingExactPt: p.style.lineSpacingExactPt,
            spaceBeforePt: p.style.spaceBeforePt,
            spaceAfterPt: p.style.spaceAfterPt,
            indentLeftPt: p.style.leftMarginPt,
          ),
          runs: [
            for (final r in p.runs)
              PptxTextRun(
                text: r.text,
                style: _computedRun(r.style),
                explicit: RunExplicit.all,
                link: _link(r.hyperlink),
              ),
          ],
        ),
    ],
  );
}

/// A PPT hyperlink in the IR's encoding: an external URL stays, a location
/// `#<slideId>,<slideNumber>,<title>` becomes `#slide:<index>`, any other
/// location stays a `#name`.
String? _link(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  if (!raw.startsWith('#')) return raw;
  final m = RegExp(r'^#(\d+),(\d+)(?:,|$)').firstMatch(raw);
  if (m != null) {
    final n = int.parse(m.group(2)!);
    if (n >= 1) return '#slide:${n - 1}';
  }
  return raw;
}

/// The BLIP formats the painter cannot draw (placeholders), for callers that
/// want to report them.
bool pptBlipIsPlaceholder(OdBlip blip) => blip.format.isPlaceholder;
