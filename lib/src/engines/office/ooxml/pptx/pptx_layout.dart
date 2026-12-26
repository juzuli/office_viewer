import 'dart:math' as math;
import 'dart:typed_data';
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
import '../theme/color.dart';
import '../theme/theme.dart';
import 'preset_geometry/presets.dart';
import 'pptx_inheritance.dart';
import 'pptx_ir.dart';
import 'pptx_table_styles.dart';

/// PowerPoint's default text insets (`a:bodyPr` without `lIns` ...).
const double _defaultInsetX = 7.2;
const double _defaultInsetY = 3.6;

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
    _emitBackground(ops, merged.backgroundFill, size);
    final links = <ShapeLink>[];
    final ctx = _Ctx(theme, merged.index + 1);
    for (final node in merged.underlay) {
      _emitNode(ops, node, node.transform, ctx, links);
    }
    for (final node in merged.shapes) {
      _emitNode(ops, node, node.transform, ctx, links, topLevel: true);
    }
    return SlideContent(
      display: DisplayList(ops: ops, size: size),
      name: merged.name,
      title: _title(merged.shapes),
      links: links,
    );
  }

  void _emitBackground(List<DisplayOp> ops, ShapeFill? bg, Size size) {
    final rect = Rect.fromLTWH(0, 0, size.width, size.height);
    const white = Color(0xFFFFFFFF);
    // White first: a translucent or tiled background sits on paper.
    ops.add(FillRectOp(rect, white));
    switch (bg) {
      case null:
        break;
      case SolidShapeFill(:final color):
        ops.add(FillRectOp(rect, color));
      case GradientShapeFill() || PatternShapeFill():
        final spec = _paintFor(bg, rect);
        if (spec != null) ops.add(PathOp.of(PathData.rect(rect), spec));
      case PictureShapeFill():
        ops.add(_pictureFillOp(bg, rect, null));
    }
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
    _Ctx ctx,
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
            ctx,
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
        _emitShape(out, node, xfrm, ctx);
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
        _emitPicture(out, node, xfrm);
      case PptxTable():
        _emitTable(out, node, xfrm, ctx);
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

  // ---- pictures ---------------------------------------------------------------

  void _emitPicture(List<DisplayOp> out, PptxPicture pic, ShapeTransform xfrm) {
    if (xfrm.width <= 0 || xfrm.height <= 0) return;
    final rect = Rect.fromLTWH(0, 0, xfrm.width, xfrm.height);
    var dst = rect;
    Rect? crop;
    final c = pic.srcCrop;
    if (c != null) {
      // Negative insets pad the picture: shrink the destination instead.
      final vw = 1 - c.l - c.r, vh = 1 - c.t - c.b;
      if (vw > 0 && vh > 0) {
        final l = math.max(0.0, c.l), t = math.max(0.0, c.t);
        final r = math.max(0.0, c.r), b = math.max(0.0, c.b);
        crop = Rect.fromLTRB(l, t, 1 - r, 1 - b);
        dst = Rect.fromLTRB(
          rect.left + (l - c.l) / vw * rect.width,
          rect.top + (t - c.t) / vh * rect.height,
          rect.right - (r - c.r) / vw * rect.width,
          rect.bottom - (b - c.b) / vh * rect.height,
        );
      }
    }
    final geometry = pic.presetGeometry;
    final clip = geometry == null
        ? null
        : presetPath(geometry, rect, adjust: pic.adjustValues);
    final children = <DisplayOp>[
      ImageOp(
        image: ImageRef(pic.imagePartPath),
        dst: dst,
        srcCrop: crop,
        clip: clip,
      ),
    ];
    final line = pic.outline;
    if (line != null && line.fill != null && line.widthPt > 0) {
      children.add(PathOp.of(clip ?? PathData.rect(rect), _strokeSpec(line)));
    }
    out.add(_placed(xfrm, children));
  }

  // ---- shapes -----------------------------------------------------------------

  /// A scaled copy of [p] (custom geometry paths into the shape's extent).
  PathData _scaled(PathData p, double sx, double sy) {
    final c = Float64List(p.coords.length);
    for (var i = 0; i + 1 < c.length; i += 2) {
      c[i] = p.coords[i] * sx;
      c[i + 1] = p.coords[i + 1] * sy;
    }
    return PathData(p.verbs, c);
  }

  PaintSpec _strokeSpec(ShapeOutline o, {Color? fill}) => PaintSpec(
    fill: fill,
    stroke: o.fill?.color,
    strokeWidth: o.widthPt,
    dash: o.dash,
    cap: o.cap,
    join: o.join,
  );

  /// The fill part of a [PaintSpec] for [fill] over [bounds], or null for
  /// fills that are not painted by a path (pictures).
  PaintSpec? _paintFor(ShapeFill? fill, Rect bounds) {
    switch (fill) {
      case SolidShapeFill(:final color):
        return PaintSpec(fill: color, strokeWidth: 0);
      case GradientShapeFill(:final stops, :final angleDeg, :final path):
        if (stops.isEmpty) return null;
        if (stops.length == 1) {
          return PaintSpec(fill: stops.first.color, strokeWidth: 0);
        }
        return PaintSpec(
          strokeWidth: 0,
          gradient: GradientPaint(
            colors: [for (final s in stops) s.color],
            stops: [for (final s in stops) s.position.clamp(0.0, 1.0)],
            bounds: bounds,
            angleDeg: angleDeg,
            radial: path != null,
            focus: fill.focus,
          ),
        );
      case PatternShapeFill(
        :final preset,
        :final foreground,
        :final background,
      ):
        return PaintSpec(
          strokeWidth: 0,
          pattern: PatternPaint(
            preset: preset,
            foreground: foreground,
            background: background,
          ),
        );
      case PictureShapeFill():
      case null:
        return null;
    }
  }

  ImageOp _pictureFillOp(PictureShapeFill f, Rect rect, PathData? clip) {
    final c = f.srcRect;
    Rect? crop;
    if (c != null && 1 - c.l - c.r > 0 && 1 - c.t - c.b > 0) {
      crop = Rect.fromLTRB(
        math.max(0, c.l),
        math.max(0, c.t),
        1 - math.max(0, c.r),
        1 - math.max(0, c.b),
      );
    }
    final t = f.tile;
    return ImageOp(
      image: ImageRef(f.imagePartPath),
      dst: rect,
      srcCrop: crop,
      opacity: f.alpha,
      clip: clip,
      // Tile size needs the picture's natural size, which is unknown here:
      // a quarter of the shape's smaller side stands in for it.
      tile: t == null
          ? null
          : ImageTileSpec(
              tileW:
                  math.max(8, math.min(rect.width, rect.height) / 4) * t.scaleX,
              tileH:
                  math.max(8, math.min(rect.width, rect.height) / 4) * t.scaleY,
              offsetX: t.offsetXPt,
              offsetY: t.offsetYPt,
            ),
    );
  }

  void _emitShape(
    List<DisplayOp> out,
    PptxShape shape,
    ShapeTransform xfrm,
    _Ctx ctx,
  ) {
    final rect = Rect.fromLTWH(0, 0, xfrm.width, xfrm.height);
    final children = <DisplayOp>[];

    // Geometry: custom paths or the preset (several paths for custGeom).
    final paths = <(PathData, bool, bool)>[]; // path, fillable, strokable
    final custom = shape.customGeometry;
    if (custom != null) {
      for (final g in custom.paths) {
        paths.add((
          _scaled(
            g.path,
            g.width > 0 ? xfrm.width / g.width : 1,
            g.height > 0 ? xfrm.height / g.height : 1,
          ),
          g.fill,
          g.stroke,
        ));
      }
    } else {
      final name = shape.presetGeometry;
      paths.add((
        presetPath(name, rect, adjust: shape.adjustValues),
        presetIsClosed(name) && !shape.isConnector,
        true,
      ));
    }

    final outline = shape.outline;
    final hasStroke =
        outline != null && outline.fill != null && outline.widthPt > 0;
    final fill = shape.fill;

    for (final (path, fillable, strokable) in paths) {
      final filled = fillable && fill != null;
      if (filled && fill is PictureShapeFill) {
        children.add(
          _pictureFillOp(
            fill,
            rect,
            shape.presetGeometry == null || shape.presetGeometry == 'rect'
                ? null
                : path,
          ),
        );
      }
      final fillSpec = filled ? _paintFor(fill, path.bounds) : null;
      final stroke = hasStroke && strokable;
      if (fillSpec != null || stroke) {
        children.add(
          PathOp.of(
            path,
            PaintSpec(
              fill: fillSpec?.fill,
              gradient: fillSpec?.gradient,
              pattern: fillSpec?.pattern,
              stroke: stroke ? outline.fill!.color : null,
              strokeWidth: stroke ? outline.widthPt : 0,
              dash: stroke ? outline.dash : null,
              cap: stroke ? outline.cap : null,
              join: stroke ? outline.join : null,
            ),
          ),
        );
      }
    }

    if (hasStroke && (outline.head != null || outline.tail != null)) {
      _emitArrowheads(children, paths, outline);
    }

    final body = shape.textBody;
    if (body != null && xfrm.width > 0 && xfrm.height > 0) {
      final text = _textOps(body, xfrm, shape, ctx);
      children.addAll(text);
    }
    if (children.isEmpty) return;
    out.add(_placed(xfrm, children));
  }

  // ---- arrowheads --------------------------------------------------------------

  void _emitArrowheads(
    List<DisplayOp> out,
    List<(PathData, bool, bool)> paths,
    ShapeOutline outline,
  ) {
    for (final (path, fillable, _) in paths) {
      if (fillable) continue; // closed shapes carry no arrowheads
      final ends = _lineEnds(path);
      if (ends == null) continue;
      final color = outline.fill!.color;
      final lw = math.max(outline.widthPt, 1.0);
      final head = outline.head;
      final tail = outline.tail;
      if (head != null && !head.isNone) {
        _arrow(out, head, ends.startPoint, ends.startAngle, lw, color);
      }
      if (tail != null && !tail.isNone) {
        _arrow(out, tail, ends.endPoint, ends.endAngle, lw, color);
      }
    }
  }

  /// Draws an arrowhead of [end]'s type with its tip at [tip] pointing along
  /// [angle] (radians, the direction the line runs *out of* the shape).
  void _arrow(
    List<DisplayOp> out,
    LineEnd end,
    Offset tip,
    double angle,
    double lw,
    Color color,
  ) {
    double scale(String s) => switch (s) {
      'sm' => 2.0,
      'lg' => 5.0,
      _ => 3.0,
    };
    final w = scale(end.width) * lw;
    final l = scale(end.length) * lw;
    final ux = math.cos(angle), uy = math.sin(angle);
    final nx = -uy, ny = ux;
    Offset at(double along, double side) => Offset(
      tip.dx - ux * along + nx * side,
      tip.dy - uy * along + ny * side,
    );
    final b = PathBuilder();
    var filled = true;
    switch (end.type) {
      case 'triangle':
        final a = at(l, w / 2), c = at(l, -w / 2);
        b
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(a.dx, a.dy)
          ..lineTo(c.dx, c.dy)
          ..close();
      case 'stealth':
        final a = at(l, w / 2), c = at(l, -w / 2), d = at(l * 0.65, 0);
        b
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(a.dx, a.dy)
          ..lineTo(d.dx, d.dy)
          ..lineTo(c.dx, c.dy)
          ..close();
      case 'diamond':
        final f = at(l / 2, 0), s1 = at(l / 2, w / 2), s2 = at(l / 2, -w / 2);
        final back = at(l, 0);
        b
          ..moveTo(f.dx - (f.dx - tip.dx), f.dy - (f.dy - tip.dy))
          ..lineTo(s1.dx, s1.dy)
          ..lineTo(back.dx, back.dy)
          ..lineTo(s2.dx, s2.dy)
          ..close();
      case 'oval':
        final c = at(l / 2, 0);
        b.arc(c.dx, c.dy, math.max(w, l) / 2, 0, 2 * math.pi);
        b.close();
      case 'arrow':
        filled = false;
        final a = at(l, w / 2), c = at(l, -w / 2);
        b
          ..moveTo(a.dx, a.dy)
          ..lineTo(tip.dx, tip.dy)
          ..lineTo(c.dx, c.dy);
      default:
        return;
    }
    final p = b.build();
    out.add(
      PathOp.of(
        p,
        PaintSpec(
          fill: filled ? color : null,
          stroke: filled ? null : color,
          strokeWidth: filled ? 0 : lw,
          join: 'miter',
        ),
      ),
    );
  }

  /// The two ends of an open [path]: points and the outward directions.
  ({Offset startPoint, double startAngle, Offset endPoint, double endAngle})?
  _lineEnds(PathData path) {
    final v = path.verbs, c = path.coords;
    if (v.isEmpty || c.length < 4) return null;
    // Collect the points in order (control points included).
    final pts = <Offset>[];
    for (var i = 0; i + 1 < c.length; i += 2) {
      pts.add(Offset(c[i], c[i + 1]));
    }
    Offset? firstDistinct(Iterable<Offset> from, Offset origin) {
      for (final p in from) {
        if ((p - origin).distance > 1e-6) return p;
      }
      return null;
    }

    final s = pts.first, e = pts.last;
    final afterStart = firstDistinct(pts.skip(1), s);
    final beforeEnd = firstDistinct(pts.reversed.skip(1), e);
    if (afterStart == null || beforeEnd == null) return null;
    return (
      startPoint: s,
      startAngle: math.atan2(s.dy - afterStart.dy, s.dx - afterStart.dx),
      endPoint: e,
      endAngle: math.atan2(e.dy - beforeEnd.dy, e.dx - beforeEnd.dx),
    );
  }

  // ---- text -------------------------------------------------------------------

  /// The text of [body] as ops: normally one [TextOp]; vertical text is
  /// rotated inside a group.
  List<DisplayOp> _textOps(
    PptxTextBody body,
    ShapeTransform xfrm,
    PptxShape shape,
    _Ctx ctx,
  ) {
    final props = body.props;
    final fontScale = props.autofit == PptxAutofit.shrink
        ? props.fontScale
        : 1.0;
    final lnScale = props.autofit == PptxAutofit.shrink
        ? 1 - props.lineSpacingReduction
        : 1.0;

    final paras = <TextPara>[];
    for (final para in body.paragraphs) {
      final runs = <StyledRun>[];
      final links = <LinkSpan>[];
      var raw = '';
      var at = 0;
      for (final r in para.runs) {
        var text = r.text;
        final f = r.field;
        if (f != null &&
            f.startsWith('slidenum') &&
            (text.isEmpty || text.contains('‹') || text.contains('#'))) {
          text = '${ctx.slideNumber}';
        }
        if (text.isEmpty) continue;
        raw += text;
        final link = r.link;
        if (link != null) {
          links.add(LinkSpan(start: at, end: at + text.length, target: link));
        }
        var style = r.style;
        final fc = shape.styleFontColor;
        if (fc != null && !r.explicit.color) {
          style = ComputedRunStyle(
            fontFamily: style.fontFamily,
            fontSizePt: style.fontSizePt,
            bold: style.bold,
            italic: style.italic,
            underline: style.underline,
            strike: style.strike,
            color: fc,
          );
        }
        runs.add(
          StyledRun(
            start: at,
            end: at + text.length,
            style: _withFamily(style, scale: fontScale),
          ),
        );
        at += text.length;
      }
      if (raw.isEmpty) {
        // A blank paragraph still takes one line (of its own size).
        if (para.runs.isEmpty) continue;
        final style = _withFamily(para.runs.first.style, scale: fontScale);
        paras.add(
          TextPara(
            text: '',
            runs: [StyledRun(start: 0, end: 0, style: style)],
            style: para.style.copyWith(spaceBeforePt: para.style.spaceBeforePt),
          ),
        );
        continue;
      }
      final first = runs.first.style;
      final bullet = para.bullet;
      final hasBullet = bullet != null && bullet.isNotEmpty;
      final ps = para.style;
      // Where the bullet sits: the hanging indent, else a default gutter.
      double gutter;
      double indentLeft = ps.indentLeftPt;
      if (hasBullet) {
        if (ps.indentFirstPt < -0.5) {
          gutter = -ps.indentFirstPt;
        } else {
          gutter = indentLeft > 0 ? math.min(indentLeft, 20) : 14;
        }
        if (indentLeft < gutter) indentLeft = gutter;
      } else {
        gutter = 0;
      }
      // Legacy converters state no spacing: keep a small gap.
      final after = ps.spaceAfterPt > 0 || !para.resolved
          ? ps.spaceAfterPt
          : first.fontSizePt * 0.15;
      var multiple = ps.lineSpacingMultiple;
      if (lnScale != 1.0) multiple *= lnScale;
      paras.add(
        TextPara(
          text: raw,
          runs: runs,
          links: links,
          style: ComputedParaStyle(
            alignment: ps.alignment,
            lineSpacingMultiple: multiple,
            lineSpacingExactPt: ps.lineSpacingExactPt,
            spaceBeforePt: ps.spaceBeforePt,
            spaceAfterPt: after,
            indentLeftPt: indentLeft,
            indentRightPt: ps.indentRightPt,
            indentFirstPt: ps.indentFirstPt,
            contextualSpacing: ps.contextualSpacing,
          ),
          marker: hasBullet
              ? TextMarker(
                  text: bullet,
                  style: _bulletStyle(first, para),
                  gutterPt: gutter,
                )
              : null,
        ),
      );
    }
    if (paras.isEmpty) return const [];

    final placeholder = shape.placeholderType;
    final legacyMiddle =
        placeholder == 'title' ||
        placeholder == 'ctrTitle' ||
        placeholder == 'subTitle';
    final anchor = props.anchor;
    final vAlign = switch (anchor) {
      'ctr' => TextVAlign.middle,
      'b' => TextVAlign.bottom,
      't' => TextVAlign.top,
      _ => legacyMiddle ? TextVAlign.middle : TextVAlign.top,
    };

    final w = xfrm.width, h = xfrm.height;
    final vert = props.vert;
    final rotate = vert == null || vert == 'horz'
        ? 0.0
        : (vert == 'vert270' ? -math.pi / 2 : math.pi / 2);
    // Vertical text is laid out horizontally in a swapped box, then rotated.
    final bw = rotate == 0 ? w : h, bh = rotate == 0 ? h : w;
    final l = props.leftPt ?? _defaultInsetX;
    final t = props.topPt ?? _defaultInsetY;
    final r = props.rightPt ?? _defaultInsetX;
    final b = props.bottomPt ?? _defaultInsetY;
    var boxW = math.max(1.0, bw - l - r);
    final boxH = math.max(1.0, bh - t - b);
    var boxX = l;
    if (props.wrap == false) {
      // No wrapping: let lines run past the shape on the side the text
      // grows towards.
      const wide = 4000.0;
      final align = paras.first.style.alignment;
      if (align == TextAlign.center) {
        boxX = (bw - wide) / 2;
      } else if (align == TextAlign.right) {
        boxX = bw - r - wide;
      }
      boxW = wide;
    }
    // `ellipsis` is drawn as a plain cut.
    final cut =
        props.verticalOverflow == 'clip' ||
        props.verticalOverflow == 'ellipsis';
    final block = TextBlock(
      paras: paras,
      vAlign: vAlign,
      clip: cut,
      spill: cut ? TextSpill.none : TextSpill.anchored,
    );
    final box = Rect.fromLTWH(boxX, t, boxW, boxH);
    if (rotate == 0) {
      return [TextOp(block, box)];
    }
    // Rotate about the shape centre.
    final cx = w / 2, cy = h / 2;
    final c = math.cos(rotate), s = math.sin(rotate);
    final a = c, bb = s, d = -s, e = c;
    final tx = cx - (a * cx + d * cy), ty = cy - (bb * cx + e * cy);
    final m = Float64List.fromList([
      a, bb, 0, 0, //
      d, e, 0, 0, //
      0, 0, 1, 0, //
      tx, ty, 0, 1,
    ]);
    final local = Rect.fromLTWH(
      cx - bw / 2 + boxX,
      cy - bh / 2 + t,
      boxW,
      boxH,
    );
    final op = TextOp(block, local);
    return [
      GroupOp(transform: m, bounds: transformBounds(m, local), children: [op]),
    ];
  }

  ComputedRunStyle _bulletStyle(ComputedRunStyle first, PptxParagraph para) {
    final size = para.bulletSizePct == null
        ? first.fontSizePt
        : first.fontSizePt * para.bulletSizePct!;
    return ComputedRunStyle(
      fontFamily: first.fontFamily,
      fontSizePt: size,
      bold: false,
      color: para.bulletColor ?? first.color,
    );
  }

  ComputedRunStyle _withFamily(ComputedRunStyle s, {double scale = 1.0}) =>
      ComputedRunStyle(
        fontFamily: BundledFonts.resolve(s.fontFamily),
        fontSizePt: (s.fontSizePt <= 0 ? 18 : s.fontSizePt) * scale,
        bold: s.bold,
        italic: s.italic,
        underline: s.underline,
        strike: s.strike,
        color: s.color,
      );

  // ---- tables -----------------------------------------------------------------

  void _emitTable(
    List<DisplayOp> out,
    PptxTable table,
    ShapeTransform xfrm,
    _Ctx ctx,
  ) {
    if (xfrm.width <= 0 || xfrm.height <= 0 || table.rows.isEmpty) return;
    final style =
        table.style ??
        (table.styleId == null && (table.firstRow || table.bandRow)
            ? PptxTableStyles.defaultStyle(
                ThemeColorResolver(ctx.theme.colorScheme),
              )
            : null);

    final rowCount = table.rows.length;
    final colCount = table.rows
        .map((r) => r.cells.length)
        .fold<int>(0, (m, n) => n > m ? n : m);
    // Scale the grid to the graphicFrame so tables sit in the slide frame
    // instead of painting at absolute EMU sizes that look over-zoomed.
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
    final colX = <double>[0];
    for (final w in rawCols) {
      colX.add(colX.last + w * scaleX);
    }
    final rowY = <double>[0];
    for (final h in rawRows) {
      rowY.add(rowY.last + h * scaleY);
    }

    PptxTableStylePart? part(String name) => style?.parts[name];
    // The style parts that apply to the cell at ([r], [c]), weakest first.
    List<PptxTableStylePart> partsAt(int r, int c) {
      final out = <PptxTableStylePart>[];
      void add(String name) {
        final p = part(name);
        if (p != null) out.add(p);
      }

      add('wholeTbl');
      final bodyRow = r - (table.firstRow ? 1 : 0);
      if (table.bandRow && !(table.firstRow && r == 0) && bodyRow >= 0) {
        if (!(table.lastRow && r == rowCount - 1)) {
          add(bodyRow.isEven ? 'band1H' : 'band2H');
        }
      }
      final bodyCol = c - (table.firstCol ? 1 : 0);
      if (table.bandCol && !(table.firstCol && c == 0) && bodyCol >= 0) {
        add(bodyCol.isEven ? 'band1V' : 'band2V');
      }
      if (table.lastCol && c == colCount - 1) add('lastCol');
      if (table.firstCol && c == 0) add('firstCol');
      if (table.lastRow && r == rowCount - 1) add('lastRow');
      if (table.firstRow && r == 0) add('firstRow');
      return out;
    }

    T? lastOf<T>(
      List<PptxTableStylePart> ps,
      T? Function(PptxTableStylePart) f,
    ) {
      T? v;
      for (final p in ps) {
        final x = f(p);
        if (x != null) v = x;
      }
      return v;
    }

    final fallbackGrid = table.styleId == null && style == null;
    const gridColor = Color(0xFFB0B0B0);

    final children = <DisplayOp>[];
    final lines = <DisplayOp>[];
    for (var r = 0; r < rowCount; r++) {
      final row = table.rows[r];
      for (var c = 0; c < row.cells.length; c++) {
        final cell = row.cells[c];
        if (cell.hMerge || cell.vMerge) continue;
        final spanC = math.max(1, math.min(cell.gridSpan, colCount - c));
        final spanR = math.max(1, math.min(cell.rowSpan, rowCount - r));
        final cellRect = Rect.fromLTRB(
          colX[c],
          rowY[r],
          colX[c + spanC],
          rowY[r + spanR],
        );
        final ps = partsAt(r, c);

        // Fill: the cell's own, else the style's.
        final Color? fill = cell.noFill
            ? null
            : (cell.fill ?? lastOf(ps, (p) => p.fill));
        if (fill != null) children.add(FillRectOp(cellRect, fill));

        // Borders: explicit cell lines over the style's edge lines. The
        // table-wide part states its outer edges (`left` ...) and the inner
        // grid (`insideH` / `insideV`); the other parts state the edges of
        // their own cells wherever those cells are.
        ShapeOutline? edge(
          ShapeOutline? explicit,
          ShapeOutline? Function(PptxTableStylePart) outer,
          ShapeOutline? Function(PptxTableStylePart) inner,
          bool atOuter,
        ) {
          if (explicit != null) return explicit;
          ShapeOutline? v;
          for (final p in ps) {
            final whole = identical(p, part('wholeTbl'));
            final x = whole
                ? (atOuter ? outer(p) : inner(p))
                : (outer(p) ?? (atOuter ? null : inner(p)));
            if (x != null) v = x;
          }
          return v;
        }

        final left = edge(
          cell.borderLeft ??
              (c > 0 ? table.rows[r].cells[c - 1].borderRight : null),
          (p) => p.left,
          (p) => p.insideV,
          c == 0,
        );
        final right = edge(
          cell.borderRight ??
              (c + spanC < colCount && c + spanC < row.cells.length
                  ? row.cells[c + spanC].borderLeft
                  : null),
          (p) => p.right,
          (p) => p.insideV,
          c + spanC >= colCount,
        );
        final top = edge(
          cell.borderTop ??
              (r > 0 && c < table.rows[r - 1].cells.length
                  ? table.rows[r - 1].cells[c].borderBottom
                  : null),
          (p) => p.top,
          (p) => p.insideH,
          r == 0,
        );
        final bottom = edge(
          cell.borderBottom ??
              (r + spanR < rowCount && c < table.rows[r + spanR].cells.length
                  ? table.rows[r + spanR].cells[c].borderTop
                  : null),
          (p) => p.bottom,
          (p) => p.insideH,
          r + spanR >= rowCount,
        );
        void line(ShapeOutline? o, Offset a, Offset b) {
          if (o == null) {
            if (!fallbackGrid) return;
            o = const ShapeOutline(
              widthPt: 0.75,
              fill: SolidShapeFill(gridColor),
            );
          }
          if (o.fill == null || o.widthPt <= 0) return;
          lines.add(
            PathOp.of(PathData.line(a.dx, a.dy, b.dx, b.dy), _strokeSpec(o)),
          );
        }

        line(left, cellRect.topLeft, cellRect.bottomLeft);
        line(right, cellRect.topRight, cellRect.bottomRight);
        line(top, cellRect.topLeft, cellRect.topRight);
        line(bottom, cellRect.bottomLeft, cellRect.bottomRight);

        // Text.
        final body = cell.body;
        final hasText = cell.text.trim().isNotEmpty;
        if (hasText && body != null) {
          final textColor = lastOf(ps, (p) => p.textColor);
          final bold = lastOf(ps, (p) => p.bold);
          final paras = <TextPara>[];
          for (final para in body.paragraphs) {
            final runs = <StyledRun>[];
            var raw = '';
            var at = 0;
            for (final run in para.runs) {
              if (run.text.isEmpty) continue;
              var s = run.style;
              s = ComputedRunStyle(
                fontFamily: s.fontFamily,
                fontSizePt: s.fontSizePt,
                bold: run.explicit.bold ? s.bold : (bold ?? s.bold),
                italic: s.italic,
                underline: s.underline,
                strike: s.strike,
                color: run.explicit.color ? s.color : (textColor ?? s.color),
              );
              raw += run.text;
              runs.add(
                StyledRun(
                  start: at,
                  end: at + run.text.length,
                  style: _withFamily(s),
                ),
              );
              at += run.text.length;
            }
            if (raw.isEmpty) continue;
            paras.add(
              TextPara(
                text: raw,
                runs: runs,
                style: ComputedParaStyle(
                  alignment: para.style.alignment,
                  lineSpacingMultiple: 1.0,
                  spaceBeforePt: para.style.spaceBeforePt,
                  spaceAfterPt: para.style.spaceAfterPt,
                ),
              ),
            );
          }
          if (paras.isNotEmpty) {
            final ml = cell.marginLeftPt ?? _defaultInsetX;
            final mr = cell.marginRightPt ?? _defaultInsetX;
            final mt = cell.marginTopPt ?? _defaultInsetY;
            final mb = cell.marginBottomPt ?? _defaultInsetY;
            children.add(
              TextOp(
                TextBlock(
                  clip: true,
                  vAlign: switch (cell.anchor) {
                    'ctr' => TextVAlign.middle,
                    'b' => TextVAlign.bottom,
                    _ => TextVAlign.top,
                  },
                  paras: paras,
                ),
                Rect.fromLTWH(
                  cellRect.left + ml,
                  cellRect.top + mt,
                  math.max(1.0, cellRect.width - ml - mr),
                  math.max(1.0, cellRect.height - mt - mb),
                ),
              ),
            );
          }
        }
      }
    }
    // Lines over every fill, text over the lines.
    final texts = children.whereType<TextOp>().toList();
    final fills = children.where((o) => o is! TextOp).toList();
    out.add(_placed(xfrm, [...fills, ...lines, ...texts]));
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
}

class _Ctx {
  _Ctx(this.theme, this.slideNumber);

  final OfficeTheme theme;
  final int slideNumber;
}
