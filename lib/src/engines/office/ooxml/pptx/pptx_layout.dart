import 'dart:ui';

import '../../fonts/font_families.dart';
import '../../model/display_list.dart';
import '../../model/path_data.dart';
import '../../model/style.dart';
import '../../model/part_content.dart';
import '../../model/text_block.dart';
import '../../extract/text_extractor.dart' show ShapeLink;
import '../drawing/charts/chart_model.dart';
import '../drawing/shapes.dart';
import '../theme/theme.dart';
import 'preset_geometry/presets.dart';
import 'pptx_inheritance.dart';
import 'pptx_ir.dart';

/// Turns merged PPTX slide IR into a sendable [SlideContent].
///
/// Runs in the worker. Nothing is measured or laid out here (that needs
/// `dart:ui` text layout): text becomes [TextBlock]s that the UI isolate lays
/// out when a tile is requested; preset geometry becomes [PathData]; charts
/// are parsed once into a [ChartModel].
class PptxLayout {
  const PptxLayout();

  SlideContent layout(
    PptxSlide slide,
    OfficeTheme theme, {
    bool applyInheritance = true,
  }) {
    final merged = applyInheritance
        ? const PptxInheritance().merge(slide)
        : slide;
    final size = merged.size;
    final ops = <DisplayOp>[];
    final bg = merged.backgroundFill?.color ?? const Color(0xFFFFFFFF);
    ops.add(FillRectOp(Rect.fromLTWH(0, 0, size.width, size.height), bg));
    final links = <ShapeLink>[];
    for (final node in merged.shapes) {
      _emitNode(ops, node, node.transform, theme, links, topLevel: true);
    }
    return SlideContent(
      display: DisplayList(ops: ops, size: size),
      name: merged.name,
      title: _title(merged.shapes),
      links: links,
    );
  }

  /// The text of the first title placeholder (`title` / `ctrTitle`), or null.
  String? _title(List<PptxShapeNode> nodes) {
    for (final n in nodes) {
      switch (n) {
        case PptxShape(:final placeholderType, :final textBody):
          if ((placeholderType == 'title' || placeholderType == 'ctrTitle') &&
              textBody != null) {
            final text = textBody.paragraphs
                .map((p) => p.runs.map((r) => r.text).join())
                .where((t) => t.trim().isNotEmpty)
                .join(' ')
                .replaceAll(RegExp(r'\s+'), ' ')
                .trim();
            if (text.isNotEmpty) return text;
          }
        case PptxGroup(:final children):
          final t = _title(children);
          if (t != null) return t;
        case PptxPicture():
        case PptxTable():
        case PptxChart():
          break;
      }
    }
    return null;
  }

  /// Emits [node] placed by [xfrm]. A top-level node uses its own transform;
  /// a group child gets a transform already mapped into the group's space.
  void _emitNode(
    List<DisplayOp> out,
    PptxShapeNode node,
    ShapeTransform xfrm,
    OfficeTheme theme,
    List<ShapeLink> links, {
    bool topLevel = false,
  }) {
    switch (node) {
      case PptxGroup():
        final children = <DisplayOp>[];
        final inner = <ShapeLink>[];
        for (final child in node.children) {
          _emitNode(
            children,
            child,
            _childTransformInGroup(child.transform, xfrm),
            theme,
            inner,
          );
        }
        if (children.isEmpty) return;
        final m = transformMatrixFor(xfrm);
        out.add(
          GroupOp(
            transform: m,
            bounds: transformBounds(m, unionBounds(children)),
            children: children,
          ),
        );
        for (final l in inner) {
          links.add(ShapeLink(transformBounds(m, l.rect), l.target));
        }
      case PptxShape():
        if (node.hidden) return;
        _emitShape(out, node, xfrm);
        final target = node.hyperlink;
        if (target != null && xfrm.width > 0 && xfrm.height > 0) {
          links.add(
            ShapeLink(
              transformBounds(
                transformMatrixFor(xfrm),
                Rect.fromLTWH(0, 0, xfrm.width, xfrm.height),
              ),
              target,
            ),
          );
        }
      case PptxPicture():
        out.add(
          ImageOp(image: ImageRef(node.imagePartPath), dst: xfrm.boundsRect),
        );
      case PptxTable():
        _emitTable(out, node, xfrm, theme);
      case PptxChart():
        _emitChart(out, node, xfrm);
    }
  }

  /// Maps [child] from the group's child space (`chOff`/`chExt`) into the
  /// group's local space (`0..width`, `0..height`). The group's own offset is
  /// applied once by the group matrix.
  ShapeTransform _childTransformInGroup(
    ShapeTransform child,
    ShapeTransform group,
  ) {
    final gw = group.childExtentW > 0 ? group.childExtentW : group.width;
    final gh = group.childExtentH > 0 ? group.childExtentH : group.height;
    if (gw <= 0 || gh <= 0) return child;
    final sx = group.width / gw;
    final sy = group.height / gh;
    return child.copyWith(
      x: (child.x - group.childOffsetX) * sx,
      y: (child.y - group.childOffsetY) * sy,
      width: child.width * sx,
      height: child.height * sy,
    );
  }

  GroupOp _placed(ShapeTransform xfrm, List<DisplayOp> children) {
    final m = transformMatrixFor(xfrm);
    return GroupOp(
      transform: m,
      bounds: transformBounds(m, unionBounds(children)),
      children: children,
    );
  }

  void _emitShape(List<DisplayOp> out, PptxShape shape, ShapeTransform xfrm) {
    final rect = Rect.fromLTWH(0, 0, xfrm.width, xfrm.height);
    final path = presetPath(
      shape.presetGeometry,
      rect,
      adjust: shape.adjustValues,
    );
    final children = <DisplayOp>[];

    Color? fill;
    switch (shape.fill) {
      case SolidShapeFill(:final color):
        fill = color;
      case GradientShapeFill(:final stops, angleDeg: _):
        if (stops.isNotEmpty) fill = _averageGradientColor(stops);
      case null:
        break;
    }
    final outline = shape.outline;
    final hasStroke =
        outline != null && outline.fill != null && outline.widthPt > 0;
    if (fill != null || hasStroke) {
      children.add(
        PathOp.of(
          path,
          PaintSpec(
            fill: fill,
            stroke: hasStroke ? outline.fill!.color : null,
            strokeWidth: hasStroke ? outline.widthPt : 0,
          ),
        ),
      );
    }

    final body = shape.textBody;
    if (body != null && xfrm.width > 0 && xfrm.height > 0) {
      final text = _textOp(body, xfrm, shape.placeholderType);
      if (text != null) children.add(text);
    }
    if (children.isEmpty) return;
    out.add(_placed(xfrm, children));
  }

  TextOp? _textOp(PptxTextBody body, ShapeTransform xfrm, String? placeholder) {
    final paras = <TextPara>[];
    for (final para in body.paragraphs) {
      final raw = para.runs.map((r) => r.text).join();
      if (raw.trim().isEmpty) continue;
      final runs = <StyledRun>[];
      final links = <LinkSpan>[];
      var at = 0;
      for (final r in para.runs) {
        if (r.text.isEmpty) continue;
        final link = r.link;
        if (link != null) {
          links.add(LinkSpan(start: at, end: at + r.text.length, target: link));
        }
        runs.add(
          StyledRun(
            start: at,
            end: at + r.text.length,
            style: _withFamily(r.style),
          ),
        );
        at += r.text.length;
      }
      final first = runs.isEmpty ? const ComputedRunStyle() : runs.first.style;
      final bullet = para.bullet;
      final hasBullet = bullet != null && bullet.isNotEmpty;
      final indent = para.style.indentLeftPt > 0
          ? para.style.indentLeftPt
          : (hasBullet ? 12.0 : 0.0);
      final gap = first.fontSizePt * 0.15;
      paras.add(
        TextPara(
          text: raw,
          runs: runs,
          links: links,
          style: para.style.copyWith(
            indentLeftPt: indent,
            spaceAfterPt: para.style.spaceAfterPt > 0
                ? para.style.spaceAfterPt
                : gap,
          ),
          marker: hasBullet
              ? TextMarker(
                  text: bullet,
                  style: first,
                  gutterPt: indent.clamp(10.0, 24.0),
                )
              : null,
        ),
      );
    }
    if (paras.isEmpty) return null;
    final centered =
        placeholder == 'title' ||
        placeholder == 'ctrTitle' ||
        placeholder == 'subTitle';
    final w = xfrm.width;
    final h = xfrm.height;
    final box = centered
        ? Rect.fromLTWH(4, 4, (w - 8).clamp(1.0, w), (h - 8).clamp(1.0, h))
        : Rect.fromLTWH(4, 8, (w - 8).clamp(1.0, w), (h - 12).clamp(1.0, h));
    return TextOp(
      TextBlock(
        paras: paras,
        vAlign: centered ? TextVAlign.middle : TextVAlign.top,
        clip: true,
      ),
      box,
    );
  }

  ComputedRunStyle _withFamily(ComputedRunStyle s) => ComputedRunStyle(
    fontFamily: BundledFonts.resolve(s.fontFamily),
    fontSizePt: s.fontSizePt <= 0 ? 18 : s.fontSizePt,
    bold: s.bold,
    italic: s.italic,
    underline: s.underline,
    strike: s.strike,
    color: s.color,
  );

  void _emitTable(
    List<DisplayOp> out,
    PptxTable table,
    ShapeTransform xfrm,
    OfficeTheme theme,
  ) {
    if (xfrm.width <= 0 || xfrm.height <= 0 || table.rows.isEmpty) return;
    final accent = theme.colorScheme.accent1;
    final bandFill = _tint(accent, 0.80);
    const plainFill = Color(0xFFFFFFFF);
    final grid = table.bandRow || table.firstRow
        ? const Color(0xFFFFFFFF)
        : const Color(0xFFB0B0B0);

    // Scale the grid to the graphicFrame so tables sit in the slide frame
    // instead of painting at absolute EMU sizes that look over-zoomed.
    final colCount = table.rows
        .map((r) => r.cells.length)
        .fold<int>(0, (m, n) => n > m ? n : m);
    final rawCols = <double>[
      for (var c = 0; c < colCount; c++)
        c < table.columnWidthsPt.length && table.columnWidthsPt[c] > 0
            ? table.columnWidthsPt[c]
            : (xfrm.width / (colCount == 0 ? 1 : colCount)),
    ];
    final rawRows = <double>[
      for (final row in table.rows) row.heightPt > 0 ? row.heightPt : 24.0,
    ];
    final sumW = rawCols.fold<double>(0, (a, b) => a + b);
    final sumH = rawRows.fold<double>(0, (a, b) => a + b);
    final scaleX = sumW > 0 ? xfrm.width / sumW : 1.0;
    final scaleY = sumH > 0 ? xfrm.height / sumH : 1.0;
    final colWs = [for (final w in rawCols) w * scaleX];
    final rowHs = [for (final h in rawRows) h * scaleY];

    final children = <DisplayOp>[];
    var y = 0.0;
    for (var r = 0; r < table.rows.length; r++) {
      final row = table.rows[r];
      final rowH = rowHs[r];
      final isHeader = table.firstRow && r == 0;
      final bodyIndex = table.firstRow ? r - 1 : r;
      final isBand =
          table.bandRow && !isHeader && bodyIndex >= 0 && bodyIndex.isEven;
      var x = 0.0;
      for (var c = 0; c < row.cells.length; c++) {
        final cell = row.cells[c];
        final colW = c < colWs.length ? colWs[c] : 0.0;
        final cellRect = Rect.fromLTWH(x, y, colW, rowH);
        final fill =
            cell.fill ??
            (isHeader
                ? accent
                : isBand
                ? bandFill
                : plainFill);
        children.add(FillRectOp(cellRect, fill));
        children.add(
          PathOp.of(
            PathData.rect(cellRect),
            PaintSpec(stroke: grid, strokeWidth: 0.75),
          ),
        );
        if (cell.text.trim().isNotEmpty) {
          final style = cell.style;
          children.add(
            TextOp(
              TextBlock(
                clip: true,
                paras: [
                  TextPara.plain(
                    cell.text,
                    ComputedRunStyle(
                      fontFamily: BundledFonts.resolve(style.fontFamily),
                      fontSizePt: style.fontSizePt > 0 ? style.fontSizePt : 12,
                      bold: isHeader || style.bold,
                      italic: style.italic,
                      color: isHeader ? const Color(0xFFFFFFFF) : style.color,
                    ),
                    style: const ComputedParaStyle(lineSpacingMultiple: 1.0),
                  ),
                ],
              ),
              Rect.fromLTWH(
                x + 4,
                y + 4,
                (colW - 8).clamp(1.0, colW),
                (rowH - 6).clamp(1.0, rowH),
              ),
            ),
          );
        }
        x += colW;
      }
      y += rowH;
    }
    out.add(_placed(xfrm, children));
  }

  /// Mix [color] toward white by [amount] (0 = unchanged, 1 = white).
  Color _tint(Color color, double amount) {
    final a = amount.clamp(0.0, 1.0);
    return Color.fromARGB(
      255,
      (color.r * 255 * (1 - a) + 255 * a).round().clamp(0, 255),
      (color.g * 255 * (1 - a) + 255 * a).round().clamp(0, 255),
      (color.b * 255 * (1 - a) + 255 * a).round().clamp(0, 255),
    );
  }

  void _emitChart(List<DisplayOp> out, PptxChart chart, ShapeTransform xfrm) {
    if (xfrm.width <= 0 || xfrm.height <= 0) return;
    final model = ChartModel.parse(
      chart.chartXml,
      titleFallback: chart.titleFallback ?? 'Chart',
    );
    out.add(
      _placed(xfrm, [
        ChartOp(model, Rect.fromLTWH(0, 0, xfrm.width, xfrm.height)),
      ]),
    );
  }

  Color _averageGradientColor(List<GradientStop> stops) {
    if (stops.length == 1) return stops.first.color;
    var r = 0.0, g = 0.0, b = 0.0;
    for (final s in stops) {
      r += s.color.r;
      g += s.color.g;
      b += s.color.b;
    }
    final n = stops.length;
    return Color.fromARGB(
      255,
      (r / n * 255).round().clamp(0, 255),
      (g / n * 255).round().clamp(0, 255),
      (b / n * 255).round().clamp(0, 255),
    );
  }
}
