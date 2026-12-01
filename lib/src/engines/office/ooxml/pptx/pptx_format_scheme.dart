import 'dart:ui';

import 'package:xml/xml.dart';

import '../drawing/shapes.dart';
import '../theme/color.dart';

/// The theme's format scheme (`a:fmtScheme`): the fill, line and background
/// fill styles a shape's `p:style` references by index, with the style's own
/// colour standing in for `phClr`.
class PptxFormatScheme {
  PptxFormatScheme._(this._fills, this._lines, this._bgFills);

  final List<XmlElement> _fills;
  final List<XmlElement> _lines;
  final List<XmlElement> _bgFills;

  static PptxFormatScheme? parse(String? themeXml) {
    if (themeXml == null || themeXml.isEmpty) return null;
    try {
      final doc = XmlDocument.parse(themeXml);
      List<XmlElement> listOf(String name) {
        for (final el in doc.descendants.whereType<XmlElement>()) {
          if (el.name.local == name) return el.childElements.toList();
        }
        return const [];
      }

      return PptxFormatScheme._(
        listOf('fillStyleLst'),
        listOf('lnStyleLst'),
        listOf('bgFillStyleLst'),
      );
    } catch (_) {
      return null;
    }
  }

  /// The fill of style [idx] (1-3 fill styles, 1001-1003 background fill
  /// styles; 0 = none) with [phClr] for the placeholder colour.
  ShapeFill? fill(
    int idx,
    ThemeColorResolver colors,
    Color phClr, {
    BlipResolver? blip,
  }) {
    if (idx <= 0) return null;
    final list = idx >= 1001 ? _bgFills : _fills;
    final i = (idx >= 1001 ? idx - 1001 : idx - 1);
    if (i < 0 || i >= list.length) return null;
    return parseFillElement(list[i], colors.withPlaceholder(phClr), blip: blip);
  }

  /// The line style [idx] (1-3; 0 = none) with [phClr].
  ShapeOutline? line(int idx, ThemeColorResolver colors, Color phClr) {
    if (idx <= 0 || idx > _lines.length) return null;
    return parseLineElement(_lines[idx - 1], colors.withPlaceholder(phClr));
  }
}
