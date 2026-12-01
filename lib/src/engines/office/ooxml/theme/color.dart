import 'dart:math' as math;
import 'dart:ui';

import 'theme.dart';

/// OOXML color spec → [Color] (straight alpha).
class ThemeColorResolver {
  ThemeColorResolver(this.scheme, {this.placeholderColor, this.clrMap});

  final ThemeColorScheme scheme;

  /// The slide master's `p:clrMap` (`bg1` -> `lt1`, `tx1` -> `dk1`, ...):
  /// applied to the colour names a slide uses, so dark masters resolve.
  final Map<String, String>? clrMap;

  /// What `schemeClr val="phClr"` (a style-matrix placeholder colour)
  /// stands for; null falls back to the theme's dark colour.
  final Color? placeholderColor;

  /// A resolver in which `phClr` means [color] (theme format-scheme styles).
  ThemeColorResolver withPlaceholder(Color color) =>
      ThemeColorResolver(scheme, placeholderColor: color, clrMap: clrMap);

  /// This resolver with [map] as the colour map.
  ThemeColorResolver withClrMap(Map<String, String> map) => ThemeColorResolver(
    scheme,
    placeholderColor: placeholderColor,
    clrMap: map,
  );

  Color _scheme(String name) {
    if (name == 'phClr' && placeholderColor != null) return placeholderColor!;
    final mapped = clrMap?[name];
    return scheme.resolveScheme(mapped ?? name);
  }

  Color resolveColorElement(
    Map<String, String> attrs,
    List<XmlColorChild> children,
  ) {
    // Word theme colors: prefer themeColor (+ themeShade/themeTint) over the
    // cached sRGB `val` so shaded accents match the active theme.
    final themeColor = attrs['themeColor'];
    if (themeColor != null && themeColor.isNotEmpty && themeColor != 'auto') {
      final base = _scheme(_mapThemeColorName(themeColor));
      return _applyThemeAttrs(base, attrs);
    }

    if (attrs.containsKey('val')) {
      final val = attrs['val']!;
      if (val == 'auto') {
        return const Color(0xFF000000);
      }
      if (_isHexRgb(val)) {
        return _applyModifiers(_fromSrgb(val), children);
      }
      if (_schemeNames.contains(val) || _wordThemeNames.contains(val)) {
        return _applyModifiers(
          _applyThemeAttrs(_scheme(_mapThemeColorName(val)), attrs),
          children,
        );
      }
      if (_prstNames.contains(val)) {
        return _applyModifiers(_prstColor(val), children);
      }
    }
    for (final c in children) {
      if (c.name == 'srgbClr' && c.attrs['val'] != null) {
        return _applyModifiers(_fromSrgb(c.attrs['val']!), c.children);
      }
      if (c.name == 'schemeClr' && c.attrs['val'] != null) {
        return _applyModifiers(_scheme(c.attrs['val']!), c.children);
      }
      if (c.name == 'sysClr') {
        final last = c.attrs['lastClr'];
        final base = last != null
            ? _fromSrgb(last)
            : scheme.resolveScheme(c.attrs['val'] ?? 'lt1');
        return _applyModifiers(base, c.children);
      }
      if (c.name == 'prstClr' && c.attrs['val'] != null) {
        return _applyModifiers(_prstColor(c.attrs['val']!), c.children);
      }
    }
    return const Color(0xFF000000);
  }

  /// Applies Word `themeShade` / `themeTint` attributes (hex 00–FF).
  Color _applyThemeAttrs(Color base, Map<String, String> attrs) {
    var color = base;
    final shade = attrs['themeShade'];
    if (shade != null) {
      final f = (int.tryParse(shade, radix: 16) ?? 255) / 255.0;
      color = Color.fromARGB(
        (color.a * 255).round(),
        (color.r * 255 * f).round().clamp(0, 255),
        (color.g * 255 * f).round().clamp(0, 255),
        (color.b * 255 * f).round().clamp(0, 255),
      );
    }
    final tint = attrs['themeTint'];
    if (tint != null) {
      final f = (int.tryParse(tint, radix: 16) ?? 255) / 255.0;
      color = Color.fromARGB(
        (color.a * 255).round(),
        (color.r * 255 + (255 - color.r * 255) * (1 - f)).round().clamp(0, 255),
        (color.g * 255 + (255 - color.g * 255) * (1 - f)).round().clamp(0, 255),
        (color.b * 255 + (255 - color.b * 255) * (1 - f)).round().clamp(0, 255),
      );
    }
    return color;
  }

  Color _applyModifiers(Color base, List<XmlColorChild> mods) {
    var r = base.r;
    var g = base.g;
    var b = base.b;
    var a = base.a;

    void viaHsl(double Function(double h, double s, double l) f, int which) {
      final (h, s, l) = _rgbToHsl(r, g, b);
      var nh = h, ns = s, nl = l;
      final v = f(
        which == 0
            ? h
            : which == 1
            ? s
            : l,
        0,
        0,
      );
      if (which == 0) nh = v;
      if (which == 1) ns = v;
      if (which == 2) nl = v;
      (r, g, b) = _hslToRgb(nh, ns.clamp(0.0, 1.0), nl.clamp(0.0, 1.0));
    }

    for (final m in mods) {
      final local = m.name;
      final val = _parseModifierValue(m.attrs['val']);
      final f = val / 100000;
      switch (local) {
        case 'alpha':
          a = f;
        case 'alphaMod':
          a *= f;
        case 'alphaOff':
          a = (a + f).clamp(0.0, 1.0);
        case 'lumMod':
          viaHsl((v, _, _) => v * f, 2);
        case 'lumOff':
          viaHsl((v, _, _) => v + f, 2);
        case 'lum':
          viaHsl((v, _, _) => f, 2);
        case 'satMod':
          viaHsl((v, _, _) => v * f, 1);
        case 'satOff':
          viaHsl((v, _, _) => v + f, 1);
        case 'sat':
          viaHsl((v, _, _) => f, 1);
        case 'hueMod':
          viaHsl((v, _, _) => (v * f) % 360, 0);
        case 'hueOff':
          viaHsl((v, _, _) => (v + val / 60000) % 360, 0);
        case 'hue':
          viaHsl((v, _, _) => val / 60000, 0);
        case 'tint':
          // A lighter version: [f] of the colour mixed with the rest white,
          // in linear light (as Office does): black at 75% is mid grey.
          r = _toSrgb(_toLinear(r) * f + (1 - f));
          g = _toSrgb(_toLinear(g) * f + (1 - f));
          b = _toSrgb(_toLinear(b) * f + (1 - f));
        case 'shade':
          // A darker version: [f] of the colour mixed with the rest black,
          // in linear light.
          r = _toSrgb(_toLinear(r) * f);
          g = _toSrgb(_toLinear(g) * f);
          b = _toSrgb(_toLinear(b) * f);
        case 'inv':
          r = 1 - r;
          g = 1 - g;
          b = 1 - b;
        case 'gray':
          final y = 0.299 * r + 0.587 * g + 0.114 * b;
          r = g = b = y;
        case 'comp':
          final (h, s, l) = _rgbToHsl(r, g, b);
          (r, g, b) = _hslToRgb((h + 180) % 360, s, l);
      }
    }

    return Color.fromARGB(
      (a * 255).round().clamp(0, 255),
      (r * 255).round().clamp(0, 255),
      (g * 255).round().clamp(0, 255),
      (b * 255).round().clamp(0, 255),
    );
  }

  static double _toLinear(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

  static double _toSrgb(double c) {
    final v = c.clamp(0.0, 1.0);
    return v <= 0.0031308
        ? v * 12.92
        : 1.055 * math.pow(v, 1 / 2.4).toDouble() - 0.055;
  }

  /// Hue in degrees, saturation and lightness in `0..1`.
  static (double, double, double) _rgbToHsl(double r, double g, double b) {
    final mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
    final l = (mx + mn) / 2;
    final d = mx - mn;
    if (d == 0) return (0, 0, l);
    final s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
    double h;
    if (mx == r) {
      h = (g - b) / d + (g < b ? 6 : 0);
    } else if (mx == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    return (h * 60, s, l);
  }

  static (double, double, double) _hslToRgb(double h, double s, double l) {
    if (s == 0) return (l, l, l);
    final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final p = 2 * l - q;
    double hue(double t) {
      var x = t;
      if (x < 0) x += 1;
      if (x > 1) x -= 1;
      if (x < 1 / 6) return p + (q - p) * 6 * x;
      if (x < 1 / 2) return q;
      if (x < 2 / 3) return p + (q - p) * (2 / 3 - x) * 6;
      return p;
    }

    final hh = h / 360;
    return (hue(hh + 1 / 3), hue(hh), hue(hh - 1 / 3));
  }

  static String _mapThemeColorName(String name) {
    switch (name) {
      case 'text1':
        return 'dk1';
      case 'text2':
        return 'dk2';
      case 'background1':
        return 'lt1';
      case 'background2':
        return 'lt2';
      default:
        return name;
    }
  }

  static int _parseModifierValue(String? raw) {
    if (raw == null) return 100000;
    return int.tryParse(raw) ?? 100000;
  }

  static bool _isHexRgb(String val) =>
      val.length == 6 && int.tryParse(val, radix: 16) != null;

  static Color _fromSrgb(String hex) {
    final v = int.parse(hex, radix: 16);
    return Color(0xFF000000 | v);
  }

  static const _schemeNames = {
    'dk1',
    'lt1',
    'dk2',
    'lt2',
    'tx1',
    'tx2',
    'bg1',
    'bg2',
    'accent1',
    'accent2',
    'accent3',
    'accent4',
    'accent5',
    'accent6',
    'hlink',
    'folHlink',
  };

  static const _wordThemeNames = {
    'text1',
    'text2',
    'background1',
    'background2',
  };

  static Color _prstColor(String name) =>
      Color(0xFF000000 | (_prstColors[name] ?? 0x808080));

  static const _prstColors = <String, int>{
    'black': 0x000000,
    'white': 0xFFFFFF,
    'red': 0xFF0000,
    'green': 0x008000,
    'lime': 0x00FF00,
    'blue': 0x0000FF,
    'yellow': 0xFFFF00,
    'cyan': 0x00FFFF,
    'magenta': 0xFF00FF,
    'gray': 0x808080,
    'grey': 0x808080,
    'darkGray': 0xA9A9A9,
    'lightGray': 0xD3D3D3,
    'orange': 0xFFA500,
    'purple': 0x800080,
    'brown': 0xA52A2A,
    'pink': 0xFFC0CB,
    'navy': 0x000080,
    'maroon': 0x800000,
    'olive': 0x808000,
    'teal': 0x008080,
    'silver': 0xC0C0C0,
    'gold': 0xFFD700,
    'darkBlue': 0x00008B,
    'darkRed': 0x8B0000,
    'darkGreen': 0x006400,
    'lightBlue': 0xADD8E6,
    'lightGreen': 0x90EE90,
    'lightYellow': 0xFFFFE0,
  };

  static final _prstNames = _prstColors.keys.toSet();
}

class XmlColorChild {
  const XmlColorChild({
    required this.name,
    required this.attrs,
    this.children = const [],
  });

  final String name;
  final Map<String, String> attrs;
  final List<XmlColorChild> children;
}
