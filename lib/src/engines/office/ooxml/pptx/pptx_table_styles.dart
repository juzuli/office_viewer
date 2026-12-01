import 'dart:ui';

import 'package:xml/xml.dart';

import '../drawing/shapes.dart';
import '../theme/color.dart';
import 'pptx_format_scheme.dart';
import 'pptx_ir.dart';
import 'pptx_text_props.dart';

/// Table styles: the definitions of `ppt/tableStyles.xml` plus the built-in
/// PowerPoint styles those files usually leave out (the default Medium Style
/// 2 family, and the two "No Style" ids).
class PptxTableStyles {
  PptxTableStyles(this._defined, this._colors);

  final Map<String, PptxTableStyle> _defined;
  final ThemeColorResolver _colors;

  /// `a:tblStyleLst` of [xml], with colours and style references resolved.
  static PptxTableStyles parse(
    String? xml,
    ThemeColorResolver colors,
    PptxFormatScheme? fmt,
  ) {
    final defined = <String, PptxTableStyle>{};
    if (xml != null && xml.isNotEmpty) {
      try {
        final doc = XmlDocument.parse(xml);
        for (final st in doc.descendants.whereType<XmlElement>()) {
          if (st.name.local != 'tblStyle') continue;
          final id = st.getAttribute('styleId');
          if (id == null) continue;
          defined[id] = _parseStyle(st, colors, fmt);
        }
      } catch (_) {}
    }
    return PptxTableStyles(defined, colors);
  }

  /// Medium Style 2 for [accent] (`accent1` …) over [colors], for tables
  /// that ask for a header / banding but name no style.
  static PptxTableStyle defaultStyle(
    ThemeColorResolver colors, [
    String accent = 'accent1',
  ]) => PptxTableStyles(const {}, colors)._medium2(accent);

  /// The style for [styleId], or null when it is unknown and no table
  /// flag asks for the default look.
  PptxTableStyle? resolve(String? styleId, {required bool wantsDefault}) {
    if (styleId != null) {
      final d = _defined[styleId];
      if (d != null) return d;
      final b = _builtin(styleId);
      if (b != null) return b;
      if (_noStyleIds.contains(styleId)) return null;
    }
    return wantsDefault ? _medium2('accent1') : null;
  }

  static const _noStyleIds = {
    '{2D5ABB26-0587-4C30-8999-92F81FD0307C}', // No Style, No Grid
    '{5940675A-B579-460E-94D1-54222C63F5DA}', // No Style, Table Grid
  };

  static const _medium2Ids = <String, String>{
    '{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}': 'accent1',
    '{21E4AEA4-8DFA-4A89-87EB-49C32662AFE0}': 'accent2',
    '{F5AB1C69-6EDB-4FF4-983F-18BD219EF322}': 'accent3',
    '{00A15C55-8517-42AA-B614-E9B94910E393}': 'accent4',
    '{7DF18680-E054-41AD-8BC1-D1AEF772440D}': 'accent5',
    '{93296810-A885-4BE3-A3E7-6D5BEEA58F35}': 'accent6',
    '{073A0DAA-6AF3-43AB-8588-CEC1D06C72B9}': 'dk1',
  };

  PptxTableStyle? _builtin(String id) {
    final accent = _medium2Ids[id];
    if (accent != null) return _medium2(accent);
    if (id == '{5940675A-B579-460E-94D1-54222C63F5DA}') {
      const black = ShapeOutline(
        widthPt: 1,
        fill: SolidShapeFill(Color(0xFF000000)),
      );
      return const PptxTableStyle({
        'wholeTbl': PptxTableStylePart(
          left: black,
          right: black,
          top: black,
          bottom: black,
          insideH: black,
          insideV: black,
        ),
      });
    }
    return null;
  }

  Color _scheme(String name, {int? tint}) =>
      _colors.resolveColorElement(const {}, [
        XmlColorChild(
          name: 'schemeClr',
          attrs: {'val': name},
          children: [
            if (tint != null)
              XmlColorChild(name: 'tint', attrs: {'val': '$tint'}),
          ],
        ),
      ]);

  /// Medium Style 2 for [accent] (an `accentN` / `dk1` scheme name).
  PptxTableStyle _medium2(String accent) {
    final light = _scheme('lt1');
    final dark = _scheme('dk1');
    final base = _scheme(accent);
    ShapeOutline line(double w) =>
        ShapeOutline(widthPt: w, fill: SolidShapeFill(light));
    final thin = line(1);
    return PptxTableStyle({
      'wholeTbl': PptxTableStylePart(
        fill: _scheme(accent, tint: 20000),
        textColor: dark,
        left: thin,
        right: thin,
        top: thin,
        bottom: thin,
        insideH: thin,
        insideV: thin,
      ),
      'band1H': PptxTableStylePart(fill: _scheme(accent, tint: 40000)),
      'band1V': PptxTableStylePart(fill: _scheme(accent, tint: 40000)),
      'firstCol': PptxTableStylePart(bold: true, textColor: light, fill: base),
      'lastCol': PptxTableStylePart(bold: true, textColor: light, fill: base),
      'lastRow': PptxTableStylePart(
        bold: true,
        textColor: light,
        fill: base,
        top: line(3),
      ),
      'firstRow': PptxTableStylePart(
        bold: true,
        textColor: light,
        fill: base,
        bottom: line(3),
      ),
    });
  }
}

const _partNames = [
  'wholeTbl',
  'band1H',
  'band2H',
  'band1V',
  'band2V',
  'lastCol',
  'firstCol',
  'lastRow',
  'seCell',
  'swCell',
  'firstRow',
  'neCell',
  'nwCell',
];

PptxTableStyle _parseStyle(
  XmlElement st,
  ThemeColorResolver colors,
  PptxFormatScheme? fmt,
) {
  final parts = <String, PptxTableStylePart>{};
  for (final part in st.childElements) {
    final name = part.name.local;
    if (!_partNames.contains(name)) continue;
    Color? fill, text;
    bool? bold;
    ShapeOutline? l, r, t, b, ih, iv;
    for (final c in part.childElements) {
      if (c.name.local == 'tcTxStyle') {
        final bAttr = c.getAttribute('b');
        if (bAttr != null) bold = bAttr == 'on';
        for (final cc in c.childElements) {
          final col = _colorOf(cc, colors);
          if (col != null && cc.name.local != 'fontRef') text = col;
          if (cc.name.local == 'fontRef') {
            for (final fc in cc.childElements) {
              text ??= _colorOf(fc, colors);
            }
          }
        }
      } else if (c.name.local == 'tcStyle') {
        for (final cc in c.childElements) {
          if (cc.name.local == 'fill') {
            for (final f in cc.childElements) {
              if (f.name.local == 'solidFill') {
                fill = parseSolidFillColor(f, colors);
              } else if (f.name.local == 'fillRef') {
                final idx = int.tryParse(f.getAttribute('idx') ?? '') ?? 0;
                final ph = _firstColor(f, colors);
                final sf = ph == null || fmt == null
                    ? null
                    : fmt.fill(idx, colors, ph);
                if (sf is SolidShapeFill) fill = sf.color;
              }
            }
          } else if (cc.name.local == 'tcBdr') {
            for (final side in cc.childElements) {
              final o = _border(side, colors, fmt);
              switch (side.name.local) {
                case 'left':
                  l = o;
                case 'right':
                  r = o;
                case 'top':
                  t = o;
                case 'bottom':
                  b = o;
                case 'insideH':
                  ih = o;
                case 'insideV':
                  iv = o;
              }
            }
          }
        }
      }
    }
    parts[name] = PptxTableStylePart(
      fill: fill,
      bold: bold,
      textColor: text,
      left: l,
      right: r,
      top: t,
      bottom: b,
      insideH: ih,
      insideV: iv,
    );
  }
  return PptxTableStyle(parts);
}

Color? _colorOf(XmlElement el, ThemeColorResolver colors) {
  switch (el.name.local) {
    case 'srgbClr':
    case 'schemeClr':
    case 'sysClr':
    case 'prstClr':
      return colors.resolveColorElement(const {}, [_child(el)]);
  }
  return null;
}

XmlColorChild _child(XmlElement el) => XmlColorChild(
  name: el.name.local,
  attrs: {for (final a in el.attributes) a.name.local: a.value},
  children: [for (final c in el.childElements) _child(c)],
);

Color? _firstColor(XmlElement parent, ThemeColorResolver colors) {
  for (final c in parent.childElements) {
    final col = _colorOf(c, colors);
    if (col != null) return col;
  }
  return null;
}

ShapeOutline? _border(
  XmlElement side,
  ThemeColorResolver colors,
  PptxFormatScheme? fmt,
) {
  for (final c in side.childElements) {
    if (c.name.local == 'ln') {
      final o = parseLineElement(c, colors);
      return o ?? const ShapeOutline(widthPt: 0);
    }
    if (c.name.local == 'lnRef') {
      final idx = int.tryParse(c.getAttribute('idx') ?? '') ?? 0;
      final ph = _firstColor(c, colors);
      if (idx == 0) return const ShapeOutline(widthPt: 0);
      if (fmt != null && ph != null) return fmt.line(idx, colors, ph);
    }
  }
  return null;
}
