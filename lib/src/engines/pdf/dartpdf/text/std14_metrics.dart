import 'dart:typed_data';

import 'font_tables_data.dart';

/// Advance widths and vertical metrics for the standard 14 fonts.
abstract final class Std14Metrics {
  static final Map<String, Int32List> _base = {};
  static final Map<String, Map<int, int>> _extra = {};
  static Map<int, int>? _symbol, _zapf;

  /// Maps a `/BaseFont` name (subset prefix and style suffixes included) to
  /// one of the standard 14 names, or null when it is not one (or an alias).
  static String? canonicalName(String baseFont) {
    var n = baseFont;
    if (n.length > 7 && n[6] == '+') n = n.substring(7);
    n = n.replaceAll(' ', '');
    final lower = n.toLowerCase();
    final bold = lower.contains('bold') || lower.contains('black');
    final italic = lower.contains('italic') || lower.contains('oblique');
    if (lower.startsWith('symbol')) return 'Symbol';
    if (lower.startsWith('zapfdingbats')) return 'ZapfDingbats';
    if (lower.startsWith('courier')) return 'Courier';
    if (lower.startsWith('helvetica') || lower.startsWith('arial')) {
      return bold ? 'Helvetica-Bold' : 'Helvetica';
    }
    if (lower.startsWith('times') || lower.startsWith('timesnewroman')) {
      if (bold && italic) return 'Times-BoldItalic';
      if (bold) return 'Times-Bold';
      if (italic) return 'Times-Italic';
      return 'Times-Roman';
    }
    return null;
  }

  /// Whether [baseFont] is exactly one of the standard 14 names or an alias
  /// commonly used for them.
  static bool isStandard(String baseFont) => canonicalName(baseFont) != null;

  static Int32List _table(String font) => _base.putIfAbsent(font, () {
    final s = std14Base[font]!;
    final parts = s.split(',');
    final t = Int32List(224);
    if (parts.length == 1) {
      t.fillRange(0, 224, int.parse(parts[0]));
    } else {
      for (var i = 0; i < 224 && i < parts.length; i++) {
        t[i] = int.parse(parts[i]);
      }
    }
    return t;
  });

  static Map<int, int> _extras(String font) => _extra.putIfAbsent(font, () {
    final m = <int, int>{};
    final s = std14Extra[font] ?? '';
    if (s.isEmpty) return m;
    for (final p in s.split(',')) {
      final i = p.indexOf(':');
      m[int.parse(p.substring(0, i), radix: 16)] = int.parse(
        p.substring(i + 1),
      );
    }
    return m;
  });

  static Map<int, int> _byCode(String s) {
    final m = <int, int>{};
    if (s.isEmpty) return m;
    for (final p in s.split(',')) {
      final i = p.indexOf(':');
      m[int.parse(p.substring(0, i), radix: 16)] = int.parse(
        p.substring(i + 1),
      );
    }
    return m;
  }

  /// Width (1/1000 em) of Unicode [cp] in standard font [font], or null.
  static int? widthForUnicode(String font, int cp) {
    if (font == 'Symbol' || font == 'ZapfDingbats') return null;
    if (font == 'Courier') return 600;
    if (cp >= 0x20 && cp < 0x100) {
      final w = _table(font)[cp - 0x20];
      return w == 0 ? null : w;
    }
    return _extras(font)[cp];
  }

  /// Width of byte [code] in Symbol or ZapfDingbats, or null.
  static int? widthForCode(String font, int code) {
    if (font == 'Symbol') {
      return (_symbol ??= _byCode(symbolWidths))[code];
    }
    if (font == 'ZapfDingbats') {
      return (_zapf ??= _byCode(zapfWidths))[code];
    }
    return null;
  }

  /// (ascent, descent) in 1/1000 em from the AFM files.
  static (double, double) vertical(String font) {
    if (font.startsWith('Helvetica')) return (718, -207);
    if (font.startsWith('Times')) return (683, -217);
    if (font == 'Courier') return (629, -157);
    if (font == 'Symbol') return (800, -200);
    return (800, -200);
  }
}
