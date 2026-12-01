import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:xml/xml.dart';

import '../theme/color.dart';
import '../xml/units.dart';

/// Shape transform from `a:xfrm` (points, degrees).
class ShapeTransform {
  const ShapeTransform({
    this.x = 0,
    this.y = 0,
    this.width = 0,
    this.height = 0,
    this.rotationDeg = 0,
    this.flipH = false,
    this.flipV = false,
    this.childOffsetX = 0,
    this.childOffsetY = 0,
    this.childExtentW = 0,
    this.childExtentH = 0,
  });

  final double x;
  final double y;
  final double width;
  final double height;
  final double rotationDeg;
  final bool flipH;
  final bool flipV;
  final double childOffsetX;
  final double childOffsetY;
  final double childExtentW;
  final double childExtentH;

  Rect get boundsRect => Rect.fromLTWH(x, y, width, height);

  ShapeTransform copyWith({
    double? x,
    double? y,
    double? width,
    double? height,
    double? rotationDeg,
    bool? flipH,
    bool? flipV,
    double? childOffsetX,
    double? childOffsetY,
    double? childExtentW,
    double? childExtentH,
  }) {
    return ShapeTransform(
      x: x ?? this.x,
      y: y ?? this.y,
      width: width ?? this.width,
      height: height ?? this.height,
      rotationDeg: rotationDeg ?? this.rotationDeg,
      flipH: flipH ?? this.flipH,
      flipV: flipV ?? this.flipV,
      childOffsetX: childOffsetX ?? this.childOffsetX,
      childOffsetY: childOffsetY ?? this.childOffsetY,
      childExtentW: childExtentW ?? this.childExtentW,
      childExtentH: childExtentH ?? this.childExtentH,
    );
  }
}

sealed class ShapeFill {
  const ShapeFill();
}

class SolidShapeFill extends ShapeFill {
  const SolidShapeFill(this.color);
  final Color color;
}

class GradientStop {
  const GradientStop({required this.position, required this.color});
  final double position;
  final Color color;
}

/// A gradient fill. Linear when [path] is null (angle [angleDeg] clockwise
/// from the +x axis, as `a:lin/@ang`); otherwise a `a:path` gradient
/// (`circle`, `rect` or `shape`) radiating from the [focus] rectangle (the
/// `a:fillToRect` insets as fractions `l, t, r, b`).
class GradientShapeFill extends ShapeFill {
  const GradientShapeFill({
    required this.stops,
    this.angleDeg = 0,
    this.path,
    this.focus,
    this.scaled = false,
  });

  final List<GradientStop> stops;
  final double angleDeg;
  final String? path;
  final ({double l, double t, double r, double b})? focus;

  /// `a:lin/@scaled`: the angle is scaled with the shape's aspect ratio.
  final bool scaled;
}

/// A tiled picture fill (`a:tile`).
class PictureTile {
  const PictureTile({
    this.offsetXPt = 0,
    this.offsetYPt = 0,
    this.scaleX = 1,
    this.scaleY = 1,
    this.align = 'tl',
  });

  final double offsetXPt;
  final double offsetYPt;
  final double scaleX;
  final double scaleY;
  final String align;
}

/// A picture fill (`a:blipFill` on a shape or background). The picture is
/// stretched over the shape unless [tile] is set; [srcRect] crops it first
/// (fractions `l, t, r, b`, may be negative = padding).
class PictureShapeFill extends ShapeFill {
  const PictureShapeFill({
    required this.imagePartPath,
    this.srcRect,
    this.tile,
    this.alpha = 1.0,
  });

  final String imagePartPath;
  final ({double l, double t, double r, double b})? srcRect;
  final PictureTile? tile;
  final double alpha;
}

/// A two-colour pattern fill (`a:pattFill`).
class PatternShapeFill extends ShapeFill {
  const PatternShapeFill({
    required this.preset,
    required this.foreground,
    required this.background,
  });

  final String preset;
  final Color foreground;
  final Color background;
}

/// An arrowhead on a line end (`a:headEnd` / `a:tailEnd`).
class LineEnd {
  const LineEnd({this.type = 'none', this.width = 'med', this.length = 'med'});

  final String type;
  final String width;
  final String length;

  bool get isNone => type == 'none';
}

class ShapeOutline {
  const ShapeOutline({
    this.widthPt = 0.75,
    this.fill,
    this.dash,
    this.cap,
    this.join,
    this.head,
    this.tail,
  });

  final double widthPt;
  final SolidShapeFill? fill;

  /// Dash pattern as multiples of the line width (`on, off, on, off…`), or
  /// null for a solid line.
  final List<double>? dash;

  /// `rnd`, `sq` or `flat`.
  final String? cap;

  /// `round`, `bevel` or `miter`.
  final String? join;
  final LineEnd? head;
  final LineEnd? tail;

  /// This outline's stated parts over [base] (the style reference).
  ShapeOutline over(ShapeOutline? base, {required bool statesWidth}) {
    if (base == null) return this;
    return ShapeOutline(
      widthPt: statesWidth ? widthPt : base.widthPt,
      fill: fill ?? base.fill,
      dash: dash ?? base.dash,
      cap: cap ?? base.cap,
      join: join ?? base.join,
      head: head ?? base.head,
      tail: tail ?? base.tail,
    );
  }
}

/// Resolves a `r:embed` relationship id to the image part path (or null).
typedef BlipResolver = String? Function(String relId);

/// Parse `a:xfrm` under spPr / grpSpPr.
ShapeTransform? parseXfrm(XmlElement? parent) {
  if (parent == null) return null;
  XmlElement? xfrm;
  for (final el in parent.descendants.whereType<XmlElement>()) {
    if (el.name.local == 'xfrm' && el.parent == parent) {
      xfrm = el;
      break;
    }
  }
  xfrm ??= _firstDescendant(parent, 'xfrm');
  if (xfrm == null) return null;

  double offX = 0, offY = 0, extW = 0, extH = 0;
  double chOffX = 0, chOffY = 0, chExtW = 0, chExtH = 0;
  var rot = 0.0;
  var flipH = false;
  var flipV = false;

  for (final child in xfrm.childElements) {
    final local = child.name.local;
    if (local == 'off') {
      offX = emuToPt(int.tryParse(child.getAttribute('x') ?? '0') ?? 0);
      offY = emuToPt(int.tryParse(child.getAttribute('y') ?? '0') ?? 0);
    } else if (local == 'ext') {
      extW = emuToPt(int.tryParse(child.getAttribute('cx') ?? '0') ?? 0);
      extH = emuToPt(int.tryParse(child.getAttribute('cy') ?? '0') ?? 0);
    } else if (local == 'chOff') {
      chOffX = emuToPt(int.tryParse(child.getAttribute('x') ?? '0') ?? 0);
      chOffY = emuToPt(int.tryParse(child.getAttribute('y') ?? '0') ?? 0);
    } else if (local == 'chExt') {
      chExtW = emuToPt(int.tryParse(child.getAttribute('cx') ?? '0') ?? 0);
      chExtH = emuToPt(int.tryParse(child.getAttribute('cy') ?? '0') ?? 0);
    }
  }

  final rotRaw = xfrm.getAttribute('rot');
  if (rotRaw != null) {
    rot = angle60000(int.tryParse(rotRaw) ?? 0);
  }
  flipH = xfrm.getAttribute('flipH') == '1';
  flipV = xfrm.getAttribute('flipV') == '1';

  return ShapeTransform(
    x: offX,
    y: offY,
    width: extW,
    height: extH,
    rotationDeg: rot,
    flipH: flipH,
    flipV: flipV,
    childOffsetX: chOffX,
    childOffsetY: chOffY,
    childExtentW: chExtW,
    childExtentH: chExtH,
  );
}

/// True when [spPrOrSimilar] states a fill itself (`noFill`, `solidFill`,
/// `gradFill`, `blipFill` or `pattFill`), as opposed to leaving it to a style
/// reference or the layout.
bool statesFill(XmlElement spPrOrSimilar) {
  for (final child in spPrOrSimilar.childElements) {
    switch (child.name.local) {
      case 'noFill':
      case 'solidFill':
      case 'gradFill':
      case 'blipFill':
      case 'pattFill':
      case 'grpFill':
        return true;
    }
  }
  return false;
}

/// The first fill child of [spPrOrSimilar] (null for `noFill` or none).
ShapeFill? parseShapeFill(
  XmlElement spPrOrSimilar,
  ThemeColorResolver colors, {
  BlipResolver? blip,
}) {
  for (final child in spPrOrSimilar.childElements) {
    final f = parseFillElement(child, colors, blip: blip);
    if (f != null) return f;
    if (child.name.local == 'noFill') return null;
  }
  return null;
}

/// One fill element (`solidFill`, `gradFill`, `blipFill`, `pattFill`), or
/// null when [el] is not a (drawable) fill.
ShapeFill? parseFillElement(
  XmlElement el,
  ThemeColorResolver colors, {
  BlipResolver? blip,
}) {
  switch (el.name.local) {
    case 'solidFill':
      final c = _parseColorContainer(el, colors);
      return c == null ? null : SolidShapeFill(c);
    case 'gradFill':
      return _parseGradFill(el, colors);
    case 'blipFill':
      return _parseBlipFill(el, blip);
    case 'pattFill':
      final prst = el.getAttribute('prst') ?? 'pct50';
      Color? fg, bg;
      for (final c in el.childElements) {
        if (c.name.local == 'fgClr') fg = _parseColorContainer(c, colors);
        if (c.name.local == 'bgClr') bg = _parseColorContainer(c, colors);
      }
      return PatternShapeFill(
        preset: prst,
        foreground: fg ?? const Color(0xFF000000),
        background: bg ?? const Color(0xFFFFFFFF),
      );
  }
  return null;
}

({double l, double t, double r, double b})? _rectFractions(XmlElement? el) {
  if (el == null) return null;
  double v(String a) =>
      (int.tryParse(el.getAttribute(a) ?? '') ?? 0) / 100000.0;
  final l = v('l'), t = v('t'), r = v('r'), b = v('b');
  if (l == 0 && t == 0 && r == 0 && b == 0) return null;
  return (l: l, t: t, r: r, b: b);
}

/// `a:srcRect` / `a:fillToRect` of [parent] as fractions, or null.
({double l, double t, double r, double b})? parseRectFractions(
  XmlElement parent,
  String child,
) {
  for (final c in parent.childElements) {
    if (c.name.local == child) return _rectFractions(c);
  }
  return null;
}

ShapeFill? _parseBlipFill(XmlElement blipFill, BlipResolver? resolve) {
  if (resolve == null) return null;
  String? path;
  var alpha = 1.0;
  for (final b in blipFill.childElements) {
    if (b.name.local != 'blip') continue;
    for (final a in b.attributes) {
      if (a.name.local == 'embed') path = resolve(a.value);
    }
    for (final m in b.childElements) {
      if (m.name.local == 'alphaModFix') {
        alpha = (int.tryParse(m.getAttribute('amt') ?? '') ?? 100000) / 100000;
      }
    }
  }
  if (path == null) return null;
  PictureTile? tile;
  for (final c in blipFill.childElements) {
    if (c.name.local != 'tile') continue;
    tile = PictureTile(
      offsetXPt: emuToPt(int.tryParse(c.getAttribute('tx') ?? '') ?? 0),
      offsetYPt: emuToPt(int.tryParse(c.getAttribute('ty') ?? '') ?? 0),
      scaleX: (int.tryParse(c.getAttribute('sx') ?? '') ?? 100000) / 100000,
      scaleY: (int.tryParse(c.getAttribute('sy') ?? '') ?? 100000) / 100000,
      align: c.getAttribute('algn') ?? 'tl',
    );
  }
  return PictureShapeFill(
    imagePartPath: path,
    srcRect: parseRectFractions(blipFill, 'srcRect'),
    tile: tile,
    alpha: alpha,
  );
}

/// Dash patterns of `a:prstDash`, as multiples of the line width.
const _presetDashes = <String, List<double>>{
  'dot': [1, 3],
  'dash': [4, 3],
  'lgDash': [8, 3],
  'dashDot': [4, 3, 1, 3],
  'lgDashDot': [8, 3, 1, 3],
  'lgDashDotDot': [8, 3, 1, 3, 1, 3],
  'sysDash': [3, 1],
  'sysDot': [1, 1],
  'sysDashDot': [3, 1, 1, 1],
  'sysDashDotDot': [3, 1, 1, 1, 1, 1],
};

/// The outline stated by the `a:ln` child of [spPrOrSimilar]; null when
/// there is none or it is `noFill`.
ShapeOutline? parseShapeOutline(
  XmlElement spPrOrSimilar,
  ThemeColorResolver colors,
) {
  XmlElement? ln;
  for (final child in spPrOrSimilar.childElements) {
    if (child.name.local == 'ln') {
      ln = child;
      break;
    }
  }
  if (ln == null) return null;
  return parseLineElement(ln, colors);
}

/// True when [spPrOrSimilar]'s `a:ln` is `noFill` (no line at all).
bool lineIsNoFill(XmlElement spPrOrSimilar) {
  for (final child in spPrOrSimilar.childElements) {
    if (child.name.local != 'ln') continue;
    for (final c in child.childElements) {
      if (c.name.local == 'noFill') return true;
      if (c.name.local == 'solidFill' || c.name.local == 'gradFill') {
        return false;
      }
    }
  }
  return false;
}

/// True when [spPrOrSimilar]'s `a:ln` states a width (`w`).
bool lineStatesWidth(XmlElement spPrOrSimilar) {
  for (final child in spPrOrSimilar.childElements) {
    if (child.name.local == 'ln') return child.getAttribute('w') != null;
  }
  return false;
}

/// An `a:ln` element; null for `noFill`.
ShapeOutline? parseLineElement(XmlElement ln, ThemeColorResolver colors) {
  var wPt = 0.75;
  final wEmu = ln.getAttribute('w');
  if (wEmu != null) {
    wPt = emuToPt(int.tryParse(wEmu) ?? 9525);
  }
  final capRaw = ln.getAttribute('cap');
  final cap = switch (capRaw) {
    'rnd' => 'rnd',
    'sq' => 'sq',
    'flat' => 'flat',
    _ => null,
  };

  SolidShapeFill? fill;
  List<double>? dash;
  String? join;
  LineEnd? head, tail;
  for (final child in ln.childElements) {
    switch (child.name.local) {
      case 'noFill':
        return null;
      case 'solidFill':
        final c = _parseColorContainer(child, colors);
        if (c != null) fill = SolidShapeFill(c);
      case 'gradFill':
        final g = _parseGradFill(child, colors);
        if (g != null && g.stops.isNotEmpty) {
          fill = SolidShapeFill(g.stops[g.stops.length ~/ 2].color);
        }
      case 'pattFill':
        final p = parseFillElement(child, colors);
        if (p is PatternShapeFill) fill = SolidShapeFill(p.foreground);
      case 'prstDash':
        final v = child.getAttribute('val');
        dash = _presetDashes[v];
      case 'custDash':
        final d = <double>[];
        for (final ds in child.childElements) {
          if (ds.name.local != 'ds') continue;
          d
            ..add((int.tryParse(ds.getAttribute('d') ?? '') ?? 100000) / 100000)
            ..add(
              (int.tryParse(ds.getAttribute('sp') ?? '') ?? 100000) / 100000,
            );
        }
        if (d.isNotEmpty) dash = d;
      case 'round':
        join = 'round';
      case 'bevel':
        join = 'bevel';
      case 'miter':
        join = 'miter';
      case 'headEnd':
        head = _lineEnd(child);
      case 'tailEnd':
        tail = _lineEnd(child);
    }
  }
  return ShapeOutline(
    widthPt: wPt,
    fill: fill,
    dash: dash,
    cap: cap,
    join: join,
    head: head,
    tail: tail,
  );
}

LineEnd _lineEnd(XmlElement e) => LineEnd(
  type: e.getAttribute('type') ?? 'none',
  width: e.getAttribute('w') ?? 'med',
  length: e.getAttribute('len') ?? 'med',
);

String? parsePresetGeometryName(XmlElement spPr) {
  for (final child in spPr.childElements) {
    if (child.name.local == 'prstGeom') {
      return child.getAttribute('prst');
    }
  }
  return null;
}

Map<String, double> parseAdjustValues(XmlElement spPr) {
  final out = <String, double>{};
  for (final child in spPr.childElements) {
    if (child.name.local != 'prstGeom') continue;
    for (final av in child.descendants.whereType<XmlElement>()) {
      if (av.name.local == 'gd' &&
          av.parent is XmlElement &&
          (av.parent as XmlElement).name.local == 'avLst') {
        final name = av.getAttribute('name');
        final fmla = av.getAttribute('fmla');
        if (name != null && fmla != null && fmla.startsWith('val ')) {
          final v = double.tryParse(fmla.substring(4).trim());
          if (v != null) out[name] = v;
        }
      }
    }
  }
  return out;
}

Color? _parseColorContainer(XmlElement container, ThemeColorResolver colors) {
  return colors.resolveColorElement(
    Map.fromEntries(
      container.attributes.map((a) => MapEntry(a.name.local, a.value)),
    ),
    _colorChildren(container),
  );
}

GradientShapeFill? _parseGradFill(
  XmlElement gradFill,
  ThemeColorResolver colors,
) {
  XmlElement? gsLst;
  for (final child in gradFill.childElements) {
    if (child.name.local == 'gsLst') gsLst = child;
  }
  if (gsLst == null) return null;

  final stops = <GradientStop>[];
  for (final gs in gsLst.childElements) {
    if (gs.name.local != 'gs') continue;
    final posRaw = gs.getAttribute('pos');
    final pos = posRaw != null ? (int.tryParse(posRaw) ?? 0) / 100000.0 : 0.0;
    // The colour element (`srgbClr`, `schemeClr`, ...) is a direct child of
    // the stop; its modifiers (alpha, lumMod, ...) are its children.
    Color? c;
    for (final inner in gs.childElements) {
      if (inner.name.local == 'solidFill') {
        c = _parseColorContainer(inner, colors);
      } else {
        c = colors.resolveColorElement(const {}, [
          XmlColorChild(
            name: inner.name.local,
            attrs: {for (final a in inner.attributes) a.name.local: a.value},
            children: _colorChildren(inner),
          ),
        ]);
      }
      break;
    }
    if (c != null) stops.add(GradientStop(position: pos, color: c));
  }
  if (stops.isEmpty) return null;
  stops.sort((a, b) => a.position.compareTo(b.position));

  var angle = 0.0;
  var scaled = false;
  String? path;
  ({double l, double t, double r, double b})? focus;
  for (final child in gradFill.childElements) {
    if (child.name.local == 'lin') {
      final ang = child.getAttribute('ang');
      if (ang != null) angle = angle60000(int.tryParse(ang) ?? 0);
      scaled = child.getAttribute('scaled') == '1';
    } else if (child.name.local == 'path') {
      path = child.getAttribute('path') ?? 'circle';
      focus = parseRectFractions(child, 'fillToRect');
    }
  }

  return GradientShapeFill(
    stops: stops,
    angleDeg: angle,
    path: path,
    focus: focus,
    scaled: scaled,
  );
}

List<XmlColorChild> _colorChildren(XmlElement parent) {
  return [
    for (final el in parent.childElements)
      XmlColorChild(
        name: el.name.local,
        attrs: {for (final a in el.attributes) a.name.local: a.value},
        children: _colorChildren(el),
      ),
  ];
}

XmlElement? _firstDescendant(XmlElement root, String local) {
  for (final el in root.descendants.whereType<XmlElement>()) {
    if (el.name.local == local) return el;
  }
  return null;
}

/// Maps shape-local coordinates (`0..width`, `0..height`) into the parent
/// space: flip and rotate about the shape centre, then translate to `(x, y)`.
/// Column-major 4×4 for [Canvas.transform].
Float64List transformMatrixFor(ShapeTransform t) {
  // Pivot in local coordinates (the translation to x/y is applied afterwards).
  final cx = t.width / 2;
  final cy = t.height / 2;
  final rad = t.rotationDeg * math.pi / 180;
  final c = math.cos(rad);
  final s = math.sin(rad);
  final sx = t.flipH ? -1.0 : 1.0;
  final sy = t.flipV ? -1.0 : 1.0;

  final a = c * sx;
  final b = s * sx;
  final d = -s * sy;
  final e = c * sy;
  final tx = t.x + cx - (a * cx + d * cy);
  final ty = t.y + cy - (b * cx + e * cy);

  return Float64List.fromList([
    a,
    b,
    0,
    0,
    d,
    e,
    0,
    0,
    0,
    0,
    1,
    0,
    tx,
    ty,
    0,
    1,
  ]);
}
