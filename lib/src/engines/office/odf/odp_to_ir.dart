import 'dart:math' as math;
import 'dart:ui' show Color, Size, TextAlign;

import 'package:xml/xml.dart';

import '../limits.dart';
import '../model/path_data.dart';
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
/// * The background is the slide's (or its master page's) fill: solid,
///   gradient or bitmap (`draw:fill-color` for solid), white otherwise.
/// * Shapes, in document order, groups flattened (ODF children carry absolute
///   coordinates): `draw:frame` with a text box (paragraphs, runs with the
///   spans' styles, lists as bullets), an image from the package, or a table;
///   `draw:custom-shape` (the `draw:enhanced-geometry` type maps to a
///   preset: rectangle, rounded rectangle, ellipse, diamond, triangles, right
///   arrow; anything else is a rectangle), `draw:rect`, `draw:ellipse`,
///   `draw:circle`, `draw:line` and `draw:connector`. Fill and outline come
///   from the graphic style. The non-placeholder shapes of the master page
///   are drawn under each slide.
/// * `draw:transform` (a list of `rotate`, `translate`, `scale`, `matrix`) is
///   composed into one matrix; the box keeps its centre and takes the turn.
/// * Fills: solid, `draw:gradient` (linear, axial, radial, ellipsoid, square,
///   rectangular), `draw:hatch` (as a pattern) and `draw:fill-image` bitmaps.
/// * Custom shapes whose type is not a known preset draw their
///   `draw:enhanced-path` (M, L, C, Q, Z, N, F, S with `$n` modifiers and
///   `draw:equation` formulas); polygons, polylines and `draw:path` (M, L, H,
///   V, C, Q, Z) are custom geometry too.
///
/// Not read: arcs in enhanced paths and `draw:path` (those shapes draw as
/// rectangles or are skipped, counted in the warnings), regular polygons,
/// notes, animations, charts and OLE objects.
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
          backgroundFill: fill,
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

  ShapeFill _background(XmlElement page, OdfMasterPage? master) {
    ShapeFill? fromStyle(OdfStyles s, String? name) {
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
      return _fill(props);
    }

    return fromStyle(_styles, oAttr(page, 'style-name')) ??
        fromStyle(_masterStyles, master?.styleName) ??
        const SolidShapeFill(Color(0xFFFFFFFF));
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
          final preset = _customPreset(e);
          final path = preset == null ? _enhancedPath(e) : null;
          _shape(e, styles, out, preset ?? 'rect', custom: path);
        case 'rect':
          _shape(e, styles, out, 'rect');
        case 'ellipse' || 'circle':
          _shape(e, styles, out, 'ellipse');
        case 'line' || 'connector':
          _line(e, styles, out);
        case 'polygon' || 'polyline' || 'path':
          if (!_freeform(e, styles, out)) {
            _warnOnce('Freeform shapes are not drawn.');
          }
        case 'regular-polygon' || 'measure':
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
      // `draw:transform` is an SVG-style list applied right to left to the
      // w x h box at the origin. ODF's `rotate` is counter-clockwise (an SVG
      // rotate of -a). Compose the list into one matrix, then read the box's
      // centre and turn off it.
      var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0;
      void mul(
        double a2,
        double b2,
        double c2,
        double d2,
        double e2,
        double f2,
      ) {
        // [this] = [this] * [other]
        final na = a * a2 + c * b2, nb = b * a2 + d * b2;
        final nc = a * c2 + c * d2, nd = b * c2 + d * d2;
        final ne = a * e2 + c * f2 + tx, nf = b * e2 + d * f2 + ty;
        a = na;
        b = nb;
        c = nc;
        d = nd;
        tx = ne;
        ty = nf;
      }

      for (final m in RegExp(r'(\w+)\s*\(([^)]*)\)').allMatches(tr)) {
        final args = m.group(2)!.trim().split(RegExp(r'[\s,]+'));
        double n(int i) => i < args.length
            ? (oLength(args[i]) ?? double.tryParse(args[i]) ?? 0)
            : 0;
        switch (m.group(1)) {
          case 'rotate':
            final r = -(double.tryParse(args.first) ?? 0);
            mul(math.cos(r), math.sin(r), -math.sin(r), math.cos(r), 0, 0);
          case 'translate':
            mul(1, 0, 0, 1, n(0), n(1));
          case 'scale':
            final sx = double.tryParse(args.first) ?? 1;
            mul(
              sx,
              0,
              0,
              args.length > 1 ? (double.tryParse(args[1]) ?? sx) : sx,
              0,
              0,
            );
          case 'matrix':
            if (args.length >= 6) {
              mul(
                double.tryParse(args[0]) ?? 1,
                double.tryParse(args[1]) ?? 0,
                double.tryParse(args[2]) ?? 0,
                double.tryParse(args[3]) ?? 1,
                n(4),
                n(5),
              );
            }
        }
      }
      final cx = a * (w / 2) + c * (h / 2) + tx;
      final cy = b * (w / 2) + d * (h / 2) + ty;
      x = cx - w / 2;
      y = cy - h / 2;
      rot = math.atan2(b, a) * 180 / math.pi;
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

  /// The named `draw:gradient`, `draw:hatch` and `draw:fill-image` of the
  /// package (they live in `styles.xml`, sometimes in `content.xml`).
  late final Map<String, XmlElement> _gradients = _named('gradient');
  late final Map<String, XmlElement> _hatches = _named('hatch');
  late final Map<String, XmlElement> _fillImages = _named('fill-image');

  Map<String, XmlElement> _named(String local) {
    final out = <String, XmlElement>{};
    for (final doc in [package.styles, package.content]) {
      if (doc == null) continue;
      for (final el in doc.descendants.whereType<XmlElement>()) {
        if (el.name.local != local) continue;
        final n = oAttr(el, 'name');
        if (n != null) out.putIfAbsent(n, () => el);
      }
    }
    return out;
  }

  ShapeFill? _fill(Map<String, String> g) {
    switch (g['fill']) {
      case 'solid':
        final c = oColor(g['fill-color']);
        if (c != null) return SolidShapeFill(c);
      case 'gradient':
        final el = _gradients[g['fill-gradient-name'] ?? ''];
        if (el != null) return _gradientFill(el);
      case 'hatch':
        final el = _hatches[g['fill-hatch-name'] ?? ''];
        if (el != null) return _hatchFill(el, g);
      case 'bitmap':
        final el = _fillImages[g['fill-image-name'] ?? ''];
        final href = oAttr(el, 'href');
        if (href != null && package.zip.contains(href)) {
          return PictureShapeFill(
            imagePartPath: href,
            tile: g['repeat'] == 'repeat' ? const PictureTile() : null,
          );
        }
    }
    return null;
  }

  /// An ODF angle in degrees: `30deg`, `0.52rad`, `30°`, or a bare number
  /// in tenths of a degree (what LibreOffice writes for gradients).
  static double _angleDeg(String? v) {
    if (v == null) return 0;
    final m = RegExp(r'^\s*([-+0-9.eE]+)\s*(\D*)$').firstMatch(v);
    if (m == null) return 0;
    final n = double.tryParse(m.group(1)!) ?? 0;
    return switch (m.group(2)) {
      'rad' => n * 180 / math.pi,
      'grad' => n * 0.9,
      'deg' || '°' => n,
      _ => n / 10,
    };
  }

  Color _scaled(Color c, double percent) {
    final f = (percent / 100).clamp(0.0, 1.0);
    return Color.fromARGB(
      255,
      (c.r * 255 * f).round(),
      (c.g * 255 * f).round(),
      (c.b * 255 * f).round(),
    );
  }

  ShapeFill? _gradientFill(XmlElement el) {
    final a = oColor(oAttr(el, 'start-color')) ?? const Color(0xFF000000);
    final b = oColor(oAttr(el, 'end-color')) ?? const Color(0xFFFFFFFF);
    final start = _scaled(
      a,
      (oPercent(oAttr(el, 'start-intensity')) ?? 1) * 100,
    );
    final end = _scaled(b, (oPercent(oAttr(el, 'end-intensity')) ?? 1) * 100);
    final border = (oPercent(oAttr(el, 'border')) ?? 0).clamp(0.0, 0.9);
    final cx = oPercent(oAttr(el, 'cx')) ?? 0.5;
    final cy = oPercent(oAttr(el, 'cy')) ?? 0.5;
    final style = oAttr(el, 'style') ?? 'linear';
    // ODF turns the top-to-bottom gradient counter-clockwise by the angle;
    // DrawingML measures clockwise from the +x axis.
    final ang = 90 - _angleDeg(oAttr(el, 'angle'));
    GradientStop stop(double p, Color c) => GradientStop(position: p, color: c);
    switch (style) {
      case 'radial' || 'ellipsoid' || 'square' || 'rectangular':
        // Start colour outside, end colour in the middle.
        return GradientShapeFill(
          stops: [stop(0, end), stop(1 - border, start), stop(1, start)],
          path: style == 'radial' || style == 'ellipsoid' ? 'circle' : 'rect',
          focus: (l: cx, t: cy, r: 1 - cx, b: 1 - cy),
        );
      case 'axial':
        return GradientShapeFill(
          stops: [stop(0, end), stop(0.5, start), stop(1, end)],
          angleDeg: ang,
        );
      default:
        return GradientShapeFill(
          stops: [
            stop(0, start),
            if (border > 0) stop(border, start),
            stop(1, end),
          ],
          angleDeg: ang,
        );
    }
  }

  ShapeFill? _hatchFill(XmlElement el, Map<String, String> g) {
    final color = oColor(oAttr(el, 'color')) ?? const Color(0xFF000000);
    final rotation = _angleDeg(oAttr(el, 'rotation')) % 180;
    final style = oAttr(el, 'style') ?? 'single';
    final double2 = style != 'single';
    final String preset;
    if (rotation < 22.5 || rotation >= 157.5) {
      preset = double2 ? 'cross' : 'ltHorz';
    } else if (rotation < 67.5) {
      preset = double2 ? 'diagCross' : 'ltUpDiag';
    } else if (rotation < 112.5) {
      preset = double2 ? 'cross' : 'ltVert';
    } else {
      preset = double2 ? 'diagCross' : 'ltDnDiag';
    }
    final solid = g['fill-hatch-solid'] == 'true';
    return PatternShapeFill(
      preset: preset,
      foreground: color,
      background: solid
          ? (oColor(g['fill-color']) ?? const Color(0xFFFFFFFF))
          : const Color(0xFFFFFFFF),
    );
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

  /// The preset a custom shape's type names, `rect` for the plain ones, or
  /// null for a type that is not mapped (it may carry its own path).
  String? _customPreset(XmlElement e) {
    final eg = oKid(e, 'enhanced-geometry');
    final t = oAttr(eg, 'type');
    if (t == null) return _enhancedPath(e) == null ? 'rect' : null;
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
    if (_enhancedPath(e) != null) return null;
    _warnOnce('Some custom shapes are drawn as rectangles.');
    return 'rect';
  }

  /// The `draw:enhanced-path` of a custom shape as geometry (moves, lines,
  /// curves, closes, `N` / `F` / `S`), with `$n` modifiers and `?fn`
  /// equations evaluated; null when it has none or uses arcs.
  PptxCustomGeometry? _enhancedPath(XmlElement e) {
    final eg = oKid(e, 'enhanced-geometry');
    final pathText = oAttr(eg, 'enhanced-path');
    if (eg == null || pathText == null) return null;
    final vb = (oAttr(eg, 'viewBox') ?? '0 0 21600 21600')
        .trim()
        .split(RegExp(r'[\s,]+'))
        .map((v) => double.tryParse(v) ?? 0)
        .toList();
    if (vb.length < 4 || vb[2] <= 0 || vb[3] <= 0) return null;
    final g = _g(e);
    final env = _OdfFormulas(
      modifiers: (oAttr(eg, 'modifiers') ?? '')
          .trim()
          .split(RegExp(r'\s+'))
          .where((v) => v.isNotEmpty)
          .map((v) => double.tryParse(v) ?? 0)
          .toList(),
      width: g.w,
      height: g.h,
      logWidth: vb[2],
      logHeight: vb[3],
      left: vb[0],
      top: vb[1],
    );
    for (final eq in oKids(eg, 'equation')) {
      env.addFormula(oAttr(eq, 'name'), oAttr(eq, 'formula'));
    }
    final tokens = RegExp(r'[A-Za-z]|[-+]?\??\$?[A-Za-z0-9.]+')
        .allMatches(pathText)
        .map((m) => m.group(0)!)
        .toList();
    final b = PathBuilder();
    var fill = true, stroke = true, open = false;
    var i = 0;
    var cmd = '';
    final nums = <double>[];
    double val(String t) => env.value(t);
    void flushNums() {}
    while (i < tokens.length) {
      final t = tokens[i];
      if (RegExp(r'^[A-Za-z]$').hasMatch(t)) {
        cmd = t;
        i++;
        nums.clear();
        switch (cmd) {
          case 'Z':
            b.close();
            open = false;
          case 'N':
            open = false;
          case 'F':
            fill = false;
          case 'S':
            stroke = false;
          case 'M' || 'L' || 'C' || 'Q':
            break;
          default:
            return null; // arcs and the rest are not drawn
        }
        continue;
      }
      nums.add(val(t));
      i++;
      switch (cmd) {
        case 'M' when nums.length == 2:
          b.moveTo(nums[0], nums[1]);
          open = true;
          nums.clear();
        case 'L' when nums.length == 2:
          if (!open) {
            b.moveTo(nums[0], nums[1]);
            open = true;
          } else {
            b.lineTo(nums[0], nums[1]);
          }
          nums.clear();
        case 'C' when nums.length == 6:
          b.cubicTo(nums[0], nums[1], nums[2], nums[3], nums[4], nums[5]);
          nums.clear();
        case 'Q' when nums.length == 4:
          b.quadTo(nums[0], nums[1], nums[2], nums[3]);
          nums.clear();
      }
    }
    flushNums();
    final data = b.build();
    if (data.isEmpty) return null;
    return PptxCustomGeometry([
      PptxGeomPath(
        path: data,
        width: vb[2],
        height: vb[3],
        fill: fill,
        stroke: stroke,
      ),
    ]);
  }

  ({double x, double y, double w, double h, double rot, bool flipH}) _g(
    XmlElement e,
  ) => _geom(e);

  void _shape(
    XmlElement e,
    OdfStyles styles,
    List<PptxShapeNode> out,
    String preset, {
    PptxCustomGeometry? custom,
  }) {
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
        presetGeometry: custom == null ? preset : null,
        customGeometry: custom,
        fill: _fill(props),
        outline: _outline(props),
        textBody: text,
      ),
    );
  }

  /// `draw:polygon` / `polyline` (`draw:points`) and `draw:path` (`svg:d`
  /// with M, L, H, V, C, Q, Z) as custom geometry in their `svg:viewBox`.
  bool _freeform(XmlElement e, OdfStyles styles, List<PptxShapeNode> out) {
    final g = _geom(e);
    final vb = (oAttr(e, 'viewBox') ?? '')
        .trim()
        .split(RegExp(r'[\s,]+'))
        .map((v) => double.tryParse(v) ?? 0)
        .toList();
    if (vb.length < 4 || vb[2] <= 0 || vb[3] <= 0) return false;
    final b = PathBuilder();
    final closed = e.name.local != 'polyline';
    if (e.name.local == 'path') {
      final d = oAttr(e, 'd');
      if (d == null) return false;
      final t = RegExp(r'[A-Za-z]|[-+]?[0-9]*\.?[0-9]+(?:[eE][-+]?[0-9]+)?')
          .allMatches(d)
          .map((m) => m.group(0)!)
          .toList();
      var i = 0;
      var cmd = '';
      var cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
      double next() => double.tryParse(t[i++]) ?? 0;
      bool more() => i < t.length && !RegExp(r'^[A-Za-z]$').hasMatch(t[i]);
      while (i < t.length) {
        if (RegExp(r'^[A-Za-z]$').hasMatch(t[i])) cmd = t[i++];
        switch (cmd) {
          case 'M' || 'm':
            final x = next(), y = next();
            cx = cmd == 'm' ? cx + x : x;
            cy = cmd == 'm' ? cy + y : y;
            sx = cx;
            sy = cy;
            b.moveTo(cx, cy);
            cmd = cmd == 'm' ? 'l' : 'L';
          case 'L' || 'l':
            while (more()) {
              final x = next(), y = next();
              cx = cmd == 'l' ? cx + x : x;
              cy = cmd == 'l' ? cy + y : y;
              b.lineTo(cx, cy);
            }
          case 'H' || 'h':
            while (more()) {
              final x = next();
              cx = cmd == 'h' ? cx + x : x;
              b.lineTo(cx, cy);
            }
          case 'V' || 'v':
            while (more()) {
              final y = next();
              cy = cmd == 'v' ? cy + y : y;
              b.lineTo(cx, cy);
            }
          case 'C' || 'c':
            while (more()) {
              final r = cmd == 'c';
              final x1 = next() + (r ? cx : 0), y1 = next() + (r ? cy : 0);
              final x2 = next() + (r ? cx : 0), y2 = next() + (r ? cy : 0);
              final x = next() + (r ? cx : 0), y = next() + (r ? cy : 0);
              b.cubicTo(x1, y1, x2, y2, x, y);
              cx = x;
              cy = y;
            }
          case 'Q' || 'q':
            while (more()) {
              final r = cmd == 'q';
              final x1 = next() + (r ? cx : 0), y1 = next() + (r ? cy : 0);
              final x = next() + (r ? cx : 0), y = next() + (r ? cy : 0);
              b.quadTo(x1, y1, x, y);
              cx = x;
              cy = y;
            }
          case 'Z' || 'z':
            b.close();
            cx = sx;
            cy = sy;
          default:
            return false; // arcs and smooth curves are not drawn
        }
      }
    } else {
      final pts = (oAttr(e, 'points') ?? '')
          .trim()
          .split(RegExp(r'[\s,]+'))
          .map((v) => double.tryParse(v) ?? 0)
          .toList();
      if (pts.length < 4) return false;
      b.moveTo(pts[0], pts[1]);
      for (var i = 2; i + 1 < pts.length; i += 2) {
        b.lineTo(pts[i], pts[i + 1]);
      }
      if (closed) b.close();
    }
    final data = b.build();
    if (data.isEmpty) return false;
    final props = _graphic(styles, e);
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
        customGeometry: PptxCustomGeometry([
          PptxGeomPath(path: data, width: vb[2], height: vb[3], fill: closed),
        ]),
        fill: closed ? _fill(props) : null,
        outline: _outline(props),
      ),
    );
    return true;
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

/// Evaluates the `draw:equation` formulas of an enhanced geometry:
/// numbers, `$n` (modifier n), `?name` (earlier equation), `+ - * /`,
/// parentheses, and the functions `abs sqrt sin cos tan atan min max if`
/// plus `width height logwidth logheight left top right bottom pi`.
class _OdfFormulas {
  _OdfFormulas({
    required this.modifiers,
    required this.width,
    required this.height,
    required this.logWidth,
    required this.logHeight,
    required this.left,
    required this.top,
  });

  final List<double> modifiers;
  final double width, height, logWidth, logHeight, left, top;
  final Map<String, double> _named = {};
  var _eq = 0;

  void addFormula(String? name, String? formula) {
    final v = formula == null ? 0.0 : _eval(formula);
    _named[name ?? 'f$_eq'] = v;
    _named['f$_eq'] = v;
    _eq++;
  }

  /// A path token: a number, `$n` or `?name`.
  double value(String t) {
    if (t.startsWith(r'$')) {
      final i = int.tryParse(t.substring(1)) ?? 0;
      return i < modifiers.length ? modifiers[i] : 0;
    }
    if (t.startsWith('?')) return _named[t.substring(1)] ?? 0;
    return double.tryParse(t) ?? 0;
  }

  double _eval(String src) {
    final toks = RegExp(
      r'\?[A-Za-z0-9_]+|\$[0-9]+|[A-Za-z]+|[0-9]*\.?[0-9]+(?:[eE][-+]?[0-9]+)?|[-+*/(),]',
    ).allMatches(src).map((m) => m.group(0)!).toList();
    var i = 0;
    late double Function() expr;
    double atom() {
      if (i >= toks.length) return 0;
      final t = toks[i++];
      if (t == '(') {
        final v = expr();
        if (i < toks.length && toks[i] == ')') i++;
        return v;
      }
      if (t == '-') return -atom();
      if (t == '+') return atom();
      if (RegExp(r'^[A-Za-z]+$').hasMatch(t)) {
        if (i < toks.length && toks[i] == '(') {
          i++;
          final args = <double>[];
          while (i < toks.length && toks[i] != ')') {
            args.add(expr());
            if (i < toks.length && toks[i] == ',') i++;
          }
          if (i < toks.length) i++;
          double a(int k) => k < args.length ? args[k] : 0;
          return switch (t) {
            'abs' => a(0).abs(),
            'sqrt' => a(0) < 0 ? 0 : math.sqrt(a(0)),
            'sin' => math.sin(a(0)),
            'cos' => math.cos(a(0)),
            'tan' => math.tan(a(0)),
            'atan' => math.atan(a(0)),
            'min' => math.min(a(0), a(1)),
            'max' => math.max(a(0), a(1)),
            'if' => a(0) > 0 ? a(1) : a(2),
            _ => 0,
          };
        }
        return switch (t) {
          'pi' => math.pi,
          'width' => width,
          'height' => height,
          'logwidth' => logWidth,
          'logheight' => logHeight,
          'left' => left,
          'top' => top,
          'right' => left + logWidth,
          'bottom' => top + logHeight,
          _ => 0,
        };
      }
      return value(t);
    }

    double term() {
      var v = atom();
      while (i < toks.length && (toks[i] == '*' || toks[i] == '/')) {
        final op = toks[i++];
        final r = atom();
        v = op == '*' ? v * r : (r == 0 ? 0 : v / r);
      }
      return v;
    }

    expr = () {
      var v = term();
      while (i < toks.length && (toks[i] == '+' || toks[i] == '-')) {
        final op = toks[i++];
        final r = term();
        v = op == '+' ? v + r : v - r;
      }
      return v;
    };

    return expr();
  }
}
