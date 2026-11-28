import 'dart:math' as math;
import 'dart:ui' show Color, Size, TextAlign;

import 'package:xml/xml.dart';

import '../limits.dart';
import '../model/style.dart';
import '../ooxml/drawing/shapes.dart';
import '../ooxml/pptx/pptx_ir.dart';
import 'odf_common.dart';
import 'odf_package.dart';
import 'odf_styles.dart';

/// Maps an OpenDocument presentation (`.odp`) to the [PptxDocument] IR that the
/// PPTX layout and painter already handle.
///
/// * Each `draw:page` is a slide; the slide size is the page size of its
///   master page (`style:page-layout`).
/// * The background is the slide's (or its master page's) solid
///   `draw:fill-color`, white otherwise.
/// * Shapes, in document order, groups flattened (ODF children carry absolute
///   coordinates): `draw:frame` with a text box (paragraphs, runs with the
///   spans' styles, lists as bullets), an image from the package, or a table;
///   `draw:custom-shape` (the `draw:enhanced-geometry` type maps to a
///   preset: rectangle, rounded rectangle, ellipse, diamond, triangles, right
///   arrow; anything else is a rectangle), `draw:rect`, `draw:ellipse`,
///   `draw:circle`, `draw:line` and `draw:connector`. Fill and outline come
///   from the graphic style. The non-placeholder shapes of the master page
///   are drawn under each slide.
/// * `draw:transform` rotation is applied to custom shapes, frames and lines.
///
/// Not read: freeform polygons and paths (skipped, counted in the warnings),
/// gradients and image fills, notes, animations, charts and OLE objects.
class OdpConverter {
  OdpConverter(this.package, {ResourceLimits? limits})
    : limits = limits ?? package.limits;

  final OdfPackage package;
  final ResourceLimits limits;

  final List<String> _warnings = [];
  final Set<String> _warned = {};
  var _shapeCount = 0;

  late final OdfStyles _styles = OdfStyles.build(
    common: package.styles,
    auto: package.content,
  );
  late final OdfStyles _masterStyles = OdfStyles.build(
    common: package.styles,
    auto: package.styles ?? package.content,
  );

  void _warnOnce(String m) {
    if (_warned.add(m)) _warnings.add(m);
  }

  static const Set<String> _presets = {
    'rect',
    'roundRect',
    'ellipse',
    'triangle',
    'rtTriangle',
    'diamond',
    'rightArrow',
    'line',
  };

  PptxDocument convert() {
    final body = package.bodyElement;
    final pages = body == null
        ? const <XmlElement>[]
        : oKids(body, 'page').toList();
    Size? deckSize;
    final slides = <PptxSlide>[];
    for (final page in pages) {
      final masterName = oAttr(page, 'master-page-name');
      final layout = _layoutOf(masterName);
      final size = Size(layout.widthPt, layout.heightPt);
      deckSize ??= size;
      final shapes = <PptxShapeNode>[];
      final master = _masterStyles.masterPages[masterName];
      if (master != null) {
        _shapes(master.element, _masterStyles, shapes, master: true);
      }
      _shapes(page, _styles, shapes);
      final fill = _background(page, master);
      slides.add(
        PptxSlide(
          index: slides.length,
          partPath: 'content.xml',
          size: deckSize,
          shapes: shapes,
          backgroundFill: SolidShapeFill(fill),
          name: oAttr(page, 'name') ?? 'Slide ${slides.length + 1}',
        ),
      );
    }
    return PptxDocument(
      slideSize: deckSize ?? const Size(793.7, 446.4),
      slides: slides,
      theme: PptxThemeParts(),
      warnings: List.unmodifiable(_warnings),
    );
  }

  OdfPageLayout _layoutOf(String? masterName) {
    final m =
        _masterStyles.masterPages[masterName] ??
        (_masterStyles.masterOrder.isEmpty
            ? null
            : _masterStyles.masterPages[_masterStyles.masterOrder.first]);
    final name = m?.layoutName;
    return (name == null ? null : _masterStyles.pageLayouts[name]) ??
        const OdfPageLayout(widthPt: 793.7, heightPt: 446.4);
  }

  Color _background(XmlElement page, OdfMasterPage? master) {
    Color? fromStyle(OdfStyles s, String? name) {
      final props = <String, String>{};
      final chain = <OdfStyle>[];
      final seen = <String>{};
      var c = s.find('drawing-page', name);
      while (c != null && seen.add(c.name)) {
        chain.add(c);
        c = s.find('drawing-page', c.parent);
      }
      for (final x in chain.reversed) {
        props.addAll(x.drawingPage);
      }
      if (props['fill'] == 'solid') return oColor(props['fill-color']);
      return null;
    }

    return fromStyle(_styles, oAttr(page, 'style-name')) ??
        fromStyle(_masterStyles, master?.styleName) ??
        const Color(0xFFFFFFFF);
  }

  // ---- shapes ---------------------------------------------------------------

  void _shapes(
    XmlElement parent,
    OdfStyles styles,
    List<PptxShapeNode> out, {
    bool master = false,
  }) {
    for (final e in oKids(parent)) {
      if (_shapeCount > limits.maxSlideShapes * 20) {
        _warnOnce('Shapes beyond the limit were skipped.');
        return;
      }
      if (master && oAttr(e, 'class') != null) continue; // placeholders
      switch (e.name.local) {
        case 'g' || 'a':
          _shapes(e, styles, out, master: master);
        case 'frame':
          _frame(e, styles, out);
        case 'custom-shape':
          _shape(e, styles, out, _customPreset(e));
        case 'rect':
          _shape(e, styles, out, 'rect');
        case 'ellipse' || 'circle':
          _shape(e, styles, out, 'ellipse');
        case 'line' || 'connector':
          _line(e, styles, out);
        case 'polygon' ||
            'polyline' ||
            'path' ||
            'regular-polygon' ||
            'measure':
          _warnOnce('Freeform shapes are not drawn.');
        case 'page-thumbnail' ||
            'notes' ||
            'plugin' ||
            'floating-frame' ||
            'control' ||
            'event-listeners' ||
            'glue-point' ||
            'layer-set' ||
            'forms' ||
            'animations':
          break;
        default:
          break;
      }
    }
  }

  ({double x, double y, double w, double h, double rot, bool flipH}) _geom(
    XmlElement e,
  ) {
    var x = oLength(oAttr(e, 'x')) ?? 0;
    var y = oLength(oAttr(e, 'y')) ?? 0;
    final w = oLength(oAttr(e, 'width')) ?? 0;
    final h = oLength(oAttr(e, 'height')) ?? 0;
    var rot = 0.0;
    final tr = oAttr(e, 'transform');
    if (tr != null) {
      final r = RegExp(r'rotate\s*\(\s*([-+0-9.eE]+)\s*\)').firstMatch(tr);
      final t = RegExp(
        r'translate\s*\(\s*([-+0-9.eE]+\w*)\s+([-+0-9.eE]+\w*)\s*\)',
      ).firstMatch(tr);
      final a = r == null ? 0.0 : (double.tryParse(r.group(1)!) ?? 0.0);
      if (t != null) {
        final tx = oLength(t.group(1)) ?? 0;
        final ty = oLength(t.group(2)) ?? 0;
        // `rotate(a) translate(t)` turns the translation about the origin;
        // the shape is the w x h box at that point, turned about its centre.
        final cx = tx + w / 2, cy = ty + h / 2;
        final rx = cx * math.cos(a) + cy * math.sin(a);
        final ry = -cx * math.sin(a) + cy * math.cos(a);
        x = rx - w / 2;
        y = ry - h / 2;
      }
      rot = -a * 180 / math.pi;
    }
    return (x: x, y: y, w: w, h: h, rot: rot, flipH: false);
  }

  Map<String, String> _graphic(OdfStyles styles, XmlElement e) {
    final name = oAttr(e, 'style-name');
    // `presentation:style-name` and `draw:style-name` share the local name:
    // read both explicitly.
    String? pres, draw;
    for (final a in e.attributes) {
      if (a.name.local != 'style-name') continue;
      if (a.name.prefix == 'presentation') pres = a.value;
      if (a.name.prefix == 'draw') draw = a.value;
    }
    final props = <String, String>{};
    final r1 = styles.resolve('graphic', draw ?? name);
    props.addAll(r1.graphic);
    if (pres != null) {
      props.addAll(styles.resolve('presentation', pres).graphic);
    }
    return props;
  }

  Map<String, String> _textProps(OdfStyles styles, XmlElement e) {
    String? pres, draw;
    for (final a in e.attributes) {
      if (a.name.local != 'style-name') continue;
      if (a.name.prefix == 'presentation') pres = a.value;
      if (a.name.prefix == 'draw') draw = a.value;
    }
    final t = <String, String>{};
    t.addAll(styles.resolve('graphic', draw ?? oAttr(e, 'style-name')).text);
    if (pres != null) t.addAll(styles.resolve('presentation', pres).text);
    return t;
  }

  ShapeFill? _fill(Map<String, String> g) {
    if (g['fill'] == 'solid') {
      final c = oColor(g['fill-color']);
      if (c != null) return SolidShapeFill(c);
    }
    return null;
  }

  ShapeOutline? _outline(Map<String, String> g) {
    final stroke = g['stroke'];
    if (stroke == null || stroke == 'none') return null;
    final c = oColor(g['stroke-color']) ?? const Color(0xFF3465A4);
    return ShapeOutline(
      widthPt: oLength(g['stroke-width']) ?? 0.75,
      fill: SolidShapeFill(c),
    );
  }

  String _customPreset(XmlElement e) {
    final eg = oKid(e, 'enhanced-geometry');
    final t = oAttr(eg, 'type');
    if (t == null) return 'rect';
    if (t.startsWith('ooxml-')) {
      final n = t.substring(6);
      return _presets.contains(n) ? n : 'rect';
    }
    switch (t) {
      case 'rectangle' || 'quad-bevel':
        return 'rect';
      case 'round-rectangle':
        return 'roundRect';
      case 'ellipse' || 'circle':
        return 'ellipse';
      case 'diamond':
        return 'diamond';
      case 'isosceles-triangle':
        return 'triangle';
      case 'right-triangle':
        return 'rtTriangle';
      case 'right-arrow':
        return 'rightArrow';
    }
    _warnOnce('Some custom shapes are drawn as rectangles.');
    return 'rect';
  }

  void _shape(
    XmlElement e,
    OdfStyles styles,
    List<PptxShapeNode> out,
    String preset,
  ) {
    final g = _geom(e);
    final props = _graphic(styles, e);
    // The text of a drawn shape is centred unless the paragraph says
    // otherwise (ODF's default for custom shapes).
    final text = _textBody(
      e,
      styles,
      _textProps(styles, e),
      defaultAlign: TextAlign.center,
    );
    _shapeCount++;
    out.add(
      PptxShape(
        transform: ShapeTransform(
          x: g.x,
          y: g.y,
          width: g.w,
          height: g.h,
          rotationDeg: g.rot,
        ),
        presetGeometry: preset,
        fill: _fill(props),
        outline: _outline(props),
        textBody: text,
      ),
    );
  }

  void _line(XmlElement e, OdfStyles styles, List<PptxShapeNode> out) {
    final x1 = oLength(oAttr(e, 'x1')) ?? 0;
    final y1 = oLength(oAttr(e, 'y1')) ?? 0;
    final x2 = oLength(oAttr(e, 'x2')) ?? 0;
    final y2 = oLength(oAttr(e, 'y2')) ?? 0;
    final props = _graphic(styles, e);
    final outline =
        _outline(props) ??
        const ShapeOutline(
          widthPt: 0.75,
          fill: SolidShapeFill(Color(0xFF3465A4)),
        );
    _shapeCount++;
    out.add(
      PptxShape(
        transform: ShapeTransform(
          x: math.min(x1, x2),
          y: math.min(y1, y2),
          width: (x2 - x1).abs(),
          height: (y2 - y1).abs(),
          flipH: false,
          flipV: (x2 >= x1) != (y2 >= y1),
        ),
        presetGeometry: 'line',
        outline: outline,
      ),
    );
  }

  void _frame(XmlElement frame, OdfStyles styles, List<PptxShapeNode> out) {
    final g = _geom(frame);
    final props = _graphic(styles, frame);
    final transform = ShapeTransform(
      x: g.x,
      y: g.y,
      width: g.w,
      height: g.h,
      rotationDeg: g.rot,
    );
    for (final c in oKids(frame)) {
      switch (c.name.local) {
        case 'text-box':
          _shapeCount++;
          out.add(
            PptxShape(
              transform: transform,
              fill: _fill(props),
              outline: _outline(props),
              textBody: _textBody(c, styles, _textProps(styles, frame)),
            ),
          );
          return;
        case 'image':
          final href = oAttr(c, 'href');
          if (href != null && package.zip.contains(href)) {
            _shapeCount++;
            out.add(PptxPicture(transform: transform, imagePartPath: href));
          } else {
            _warnOnce('Images that are not stored in the file are not shown.');
          }
          return;
        case 'table':
          final t = _table(c, styles, transform);
          if (t != null) {
            _shapeCount++;
            out.add(t);
          }
          return;
        case 'object' || 'object-ole' || 'chart':
          _warnOnce('Charts and embedded objects are not shown.');
          return;
      }
    }
  }

  PptxTable? _table(XmlElement table, OdfStyles styles, ShapeTransform t) {
    final widths = <double>[];
    void cols(XmlElement parent) {
      for (final c in oKids(parent)) {
        if (c.name.local == 'table-column') {
          final rep =
              (int.tryParse(oAttr(c, 'number-columns-repeated') ?? '') ?? 1)
                  .clamp(1, 256);
          final w = oLength(
            styles
                .find('table-column', oAttr(c, 'style-name'))
                ?.column['column-width'],
          );
          for (var i = 0; i < rep; i++) {
            widths.add(w ?? 72);
          }
        } else if (c.name.local.startsWith('table-') &&
            c.name.local.contains('column')) {
          cols(c);
        }
      }
    }

    cols(table);
    final rows = <PptxTableRow>[];
    void rowList(XmlElement parent) {
      for (final r in oKids(parent)) {
        if (rows.length > 500) return;
        switch (r.name.local) {
          case 'table-row':
            final st = styles.find('table-row', oAttr(r, 'style-name'));
            final h =
                oLength(st?.row['row-height'] ?? st?.row['min-row-height']) ??
                24;
            final cells = <PptxTableCell>[];
            for (final c in oKids(r)) {
              if (c.name.local != 'table-cell' &&
                  c.name.local != 'covered-table-cell') {
                continue;
              }
              final rep =
                  (int.tryParse(oAttr(c, 'number-columns-repeated') ?? '') ?? 1)
                      .clamp(1, 64);
              final cs = styles.resolve('table-cell', oAttr(c, 'style-name'));
              final paras = [
                for (final p in oKids(c))
                  if (p.name.local == 'p' || p.name.local == 'h') oPlainText(p),
              ];
              final style = _runStyle(
                cs.text,
                const ComputedRunStyle(
                  fontFamily: 'Liberation Sans',
                  fontSizePt: 14,
                ),
              );
              for (
                var i = 0;
                i < rep && cells.length < widths.length + 64;
                i++
              ) {
                cells.add(
                  PptxTableCell(
                    text: c.name.local == 'covered-table-cell'
                        ? ''
                        : paras.join('\n'),
                    style: style,
                    fill: oColor(cs.cell['background-color']),
                  ),
                );
              }
            }
            rows.add(PptxTableRow(heightPt: h, cells: cells));
          case 'table-header-rows' || 'table-row-group' || 'table-rows':
            rowList(r);
        }
      }
    }

    rowList(table);
    if (rows.isEmpty) return null;
    return PptxTable(
      transform: t,
      columnWidthsPt: widths.isEmpty ? [t.width] : widths,
      rows: rows,
    );
  }

  // ---- text -----------------------------------------------------------------

  PptxTextBody? _textBody(
    XmlElement holder,
    OdfStyles styles,
    Map<String, String> shapeText, {
    TextAlign defaultAlign = TextAlign.left,
  }) {
    final paras = <PptxParagraph>[];
    void walk(XmlElement parent, int level) {
      for (final c in oKids(parent)) {
        switch (c.name.local) {
          case 'p' || 'h':
            paras.add(_paragraph(c, styles, shapeText, level, defaultAlign));
          case 'list':
            for (final item in oKids(c)) {
              if (item.name.local == 'list-item' ||
                  item.name.local == 'list-header') {
                walk(item, level + 1);
              }
            }
        }
      }
    }

    walk(holder, 0);
    if (paras.isEmpty) return null;
    return PptxTextBody(paragraphs: paras);
  }

  PptxParagraph _paragraph(
    XmlElement p,
    OdfStyles styles,
    Map<String, String> shapeText,
    int listLevel,
    TextAlign defaultAlign,
  ) {
    final r = styles.resolve('paragraph', oAttr(p, 'style-name'));
    final text = Map<String, String>.of(shapeText)..addAll(r.text);
    final runs = <PptxTextRun>[];
    final sb = StringBuffer();
    ComputedRunStyle? cur;
    var lastSpace = true;
    void flush() {
      final c = cur;
      if (sb.isNotEmpty && c != null) {
        runs.add(PptxTextRun(text: sb.toString(), style: c));
      }
      sb.clear();
    }

    void add(String t, ComputedRunStyle s) {
      final c = cur;
      if (c != null && !_same(c, s)) flush();
      cur = s;
      sb.write(t);
    }

    void walk(XmlElement el, Map<String, String> props) {
      final style = _runStyle(
        props,
        const ComputedRunStyle(fontFamily: 'Liberation Sans', fontSizePt: 18),
        styles: styles,
      );
      for (final c in el.children) {
        if (c is XmlText) {
          for (final u in c.value.runes) {
            final ws = u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D;
            if (ws) {
              if (!lastSpace) add(' ', style);
              lastSpace = true;
            } else {
              add(String.fromCharCode(u), style);
              lastSpace = false;
            }
          }
        } else if (c is XmlElement) {
          switch (c.name.local) {
            case 's':
              add(
                ' ' * (int.tryParse(oAttr(c, 'c') ?? '1') ?? 1).clamp(0, 200),
                style,
              );
              lastSpace = true;
            case 'tab':
              add('\t', style);
              lastSpace = true;
            case 'line-break':
              add('\n', style);
              lastSpace = true;
            case 'span' || 'a':
              walk(
                c,
                Map<String, String>.of(props)
                  ..addAll(styles.resolve('text', oAttr(c, 'style-name')).text),
              );
            case 'annotation' || 'note':
              break;
            default:
              walk(c, props);
          }
        }
      }
    }

    walk(p, text);
    flush();
    if (runs.isNotEmpty && runs.last.text.endsWith(' ')) {
      final l = runs.removeLast();
      final t = l.text.trimRight();
      if (t.isNotEmpty) runs.add(PptxTextRun(text: t, style: l.style));
    }
    final props = r.paragraph;
    var align = defaultAlign;
    switch (props['text-align']) {
      case 'center':
        align = TextAlign.center;
      case 'end' || 'right':
        align = TextAlign.right;
      case 'justify':
        align = TextAlign.justify;
    }
    final pct = oPercent(props['line-height']);
    return PptxParagraph(
      // The ODP reader resolves paragraph styling itself (see the runs'
      // default `RunExplicit.all`): inheritance leaves it alone.
      resolved: true,
      runs: runs.isEmpty
          ? [
              PptxTextRun(
                text: '',
                style: _runStyle(
                  text,
                  const ComputedRunStyle(
                    fontFamily: 'Liberation Sans',
                    fontSizePt: 18,
                  ),
                  styles: styles,
                ),
              ),
            ]
          : runs,
      level: listLevel > 0 ? listLevel - 1 : 0,
      bullet: listLevel > 0 ? '•' : null,
      style: ComputedParaStyle(
        alignment: align,
        lineSpacingMultiple: pct == null ? 1.15 : 1.15 * pct,
        spaceBeforePt: oLength(props['margin-top']) ?? 0,
        spaceAfterPt: oLength(props['margin-bottom']) ?? 0,
        indentLeftPt: oLength(props['margin-left']) ?? 0,
      ),
    );
  }

  static bool _same(ComputedRunStyle a, ComputedRunStyle b) =>
      a.fontFamily == b.fontFamily &&
      a.fontSizePt == b.fontSizePt &&
      a.bold == b.bold &&
      a.italic == b.italic &&
      a.underline == b.underline &&
      a.strike == b.strike &&
      a.color == b.color;

  ComputedRunStyle _runStyle(
    Map<String, String> t,
    ComputedRunStyle base, {
    OdfStyles? styles,
  }) {
    final reg = styles ?? _styles;
    var size = base.fontSizePt;
    final fs = t['font-size'];
    if (fs != null) {
      final pct = oPercent(fs);
      size = pct != null ? base.fontSizePt * pct : (oLength(fs) ?? size);
    }
    final weight = t['font-weight'];
    final ul = t['text-underline-style'];
    final st = t['text-line-through-style'];
    return ComputedRunStyle(
      fontFamily: reg.fontFamily(t) ?? base.fontFamily,
      fontSizePt: size,
      bold: weight == null
          ? base.bold
          : (weight == 'bold' || (int.tryParse(weight) ?? 0) >= 600),
      italic: t['font-style'] == null
          ? base.italic
          : (t['font-style'] == 'italic' || t['font-style'] == 'oblique'),
      underline: ul == null ? base.underline : ul != 'none',
      strike: st == null ? base.strike : st != 'none',
      color: oColor(t['color']) ?? base.color,
    );
  }
}
