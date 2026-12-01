import 'dart:ui' show Color;

import 'package:xml/xml.dart';

// Small helpers shared by the OpenDocument readers: lengths, colours and
// prefix-agnostic access to elements and attributes (ODF files use the
// standard prefixes, but a reader should go by namespace-free local names).

/// The value of the attribute of [e] whose local name is [local], whatever its
/// prefix (`fo:color`, `style:color` both match `color`; ODF has no element
/// where two such attributes mean different things).
String? oAttr(XmlElement? e, String local) {
  if (e == null) return null;
  for (final a in e.attributes) {
    if (a.name.local == local) return a.value;
  }
  return null;
}

/// Child elements of [e] with local name [local] (all children when null).
Iterable<XmlElement> oKids(XmlElement? e, [String? local]) sync* {
  if (e == null) return;
  for (final c in e.children) {
    if (c is XmlElement && (local == null || c.name.local == local)) yield c;
  }
}

/// The first child of [e] named [local], or null.
XmlElement? oKid(XmlElement? e, String local) {
  for (final c in oKids(e, local)) {
    return c;
  }
  return null;
}

/// A length in points. Accepts `cm`, `mm`, `in`, `pt`, `pc`, `px` (96 dpi),
/// `em`/`ex` (taken as 12 pt) and a bare number (points). Null when it cannot
/// be read (percentages included: use [oPercent]).
double? oLength(String? v) {
  if (v == null) return null;
  final m = RegExp(r'^\s*([+-]?\d*\.?\d+(?:[eE][+-]?\d+)?)\s*([a-z%]*)\s*$')
      .firstMatch(v);
  if (m == null) return null;
  final n = double.tryParse(m.group(1)!);
  if (n == null) return null;
  switch (m.group(2)) {
    case 'cm':
      return n * 72 / 2.54;
    case 'mm':
      return n * 72 / 25.4;
    case 'in':
      return n * 72;
    case 'pt':
    case '':
      return n;
    case 'pc':
      return n * 12;
    case 'px':
      return n * 0.75;
    case 'em':
    case 'ex':
      return n * 12;
    default:
      return null;
  }
}

/// A percentage such as `150%` as a fraction (`1.5`), or null.
double? oPercent(String? v) {
  if (v == null) return null;
  final t = v.trim();
  if (!t.endsWith('%')) return null;
  final n = double.tryParse(t.substring(0, t.length - 1));
  return n == null ? null : n / 100;
}

/// `#rrggbb` as an opaque colour; `transparent` and anything else is null.
Color? oColor(String? v) {
  if (v == null) return null;
  final t = v.trim();
  if (t.length == 7 && t.startsWith('#')) {
    final n = int.tryParse(t.substring(1), radix: 16);
    if (n != null) return Color(0xFF000000 | n);
  }
  return null;
}

/// The first colour of a border value such as `0.5pt solid #333333`, plus its
/// width in points; null for `none`.
({double widthPt, Color color})? oBorder(String? v) {
  if (v == null) return null;
  final t = v.trim();
  if (t.isEmpty || t == 'none' || t.startsWith('none ')) return null;
  double? width;
  Color? color;
  for (final part in t.split(RegExp(r'\s+'))) {
    width ??= part.startsWith('#') ? null : oLength(part);
    color ??= oColor(part);
  }
  return (widthPt: width ?? 0.5, color: color ?? const Color(0xFF000000));
}

/// All text under [e] with ODF whitespace rules: runs of whitespace collapse
/// to one space, `text:s` is [count] spaces, `text:tab` a tab and
/// `text:line-break` a newline. Used for cell and shape text.
String oPlainText(XmlElement e) {
  final sb = StringBuffer();
  var lastSpace = true;
  void walk(XmlElement el) {
    for (final c in el.children) {
      if (c is XmlText) {
        for (final u in c.value.runes) {
          final ws = u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D;
          if (ws) {
            if (!lastSpace) sb.write(' ');
            lastSpace = true;
          } else {
            sb.writeCharCode(u);
            lastSpace = false;
          }
        }
      } else if (c is XmlElement) {
        switch (c.name.local) {
          case 's':
            final n = int.tryParse(oAttr(c, 'c') ?? '1') ?? 1;
            sb.write(' ' * n.clamp(0, 1000));
            lastSpace = true;
          case 'tab':
            sb.write('\t');
            lastSpace = true;
          case 'line-break':
            sb.write('\n');
            lastSpace = true;
          case 'annotation' || 'annotation-end' || 'note':
            break;
          default:
            walk(c);
        }
      }
    }
  }

  walk(e);
  return sb.toString();
}
