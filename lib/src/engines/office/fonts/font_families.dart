/// The bundled font families and the mapping from Office typeface names to
/// them. Pure Dart (no Flutter imports) so the worker isolate can use it.
///
/// The bundled files are subsetted derivatives of Liberation, Carlito and
/// Caladea. Their OFL Reserved Font Names ("Liberation", "Arimo", "Tinos",
/// "Cousine", "Carlito") may not be kept by a modified version, so the
/// families are renamed (`tool/fonts/build_fonts.py`); the Calibri-metric
/// family is "OV Humanist Metric" because "Carlito" is itself reserved.
abstract final class BundledFonts {
  static const String sans = 'OV Sans';
  static const String serif = 'OV Serif';
  static const String mono = 'OV Mono';
  static const String calibriMetric = 'OV Humanist Metric';
  static const String caladea = 'OV Caladea Metric';

  /// Every bundled family.
  static const List<String> families = [
    sans,
    serif,
    mono,
    calibriMetric,
    caladea,
  ];

  /// Asset files of [family] in the order regular, bold, italic, bold italic.
  static List<String> assetsOf(String family) {
    final base = switch (family) {
      sans => 'OVSans',
      serif => 'OVSerif',
      mono => 'OVMono',
      calibriMetric => 'OVHumanistMetric',
      caladea => 'OVCaladeaMetric',
      _ => throw ArgumentError('Not a bundled family: $family'),
    };
    return [
      'assets/fonts/$base-Regular.ttf',
      'assets/fonts/$base-Bold.ttf',
      'assets/fonts/$base-Italic.ttf',
      'assets/fonts/$base-BoldItalic.ttf',
    ];
  }

  static const Map<String, String> _exact = {
    'arial': sans,
    'arial narrow': sans,
    'helvetica': sans,
    'helvetica neue': sans,
    'liberation sans': sans,
    'arimo': sans,
    'verdana': sans,
    'tahoma': sans,
    'segoe ui': sans,
    'trebuchet ms': sans,
    'times new roman': serif,
    'times': serif,
    'liberation serif': serif,
    'tinos': serif,
    'georgia': serif,
    'courier new': mono,
    'courier': mono,
    'liberation mono': mono,
    'cousine': mono,
    'consolas': mono,
    'lucida console': mono,
    'calibri': calibriMetric,
    'calibri light': calibriMetric,
    'carlito': calibriMetric,
    'cambria': caladea,
    'caladea': caladea,
  };

  static const Set<String> _bundled = {
    sans,
    serif,
    mono,
    calibriMetric,
    caladea,
  };

  /// The bundled family that stands in for the Office typeface [name].
  ///
  /// Idempotent for bundled names. Unknown names fall back by heuristics
  /// (monospace / serif / sans keywords), then to [sans].
  static String resolve(String? name) {
    if (name == null) return sans;
    final trimmed = name.trim();
    if (trimmed.isEmpty) return sans;
    if (_bundled.contains(trimmed)) return trimmed;
    final key = trimmed.toLowerCase();
    final exact = _exact[key];
    if (exact != null) return exact;
    if (key.contains('mono') ||
        key.contains('courier') ||
        key.contains('consol') ||
        key.contains('typewriter') ||
        key.contains('code')) {
      return mono;
    }
    if (key.contains('calibri')) return calibriMetric;
    if (key.contains('cambria')) return caladea;
    if (key.contains('sans') || key.contains('gothic')) return sans;
    if (key.contains('serif') ||
        key.contains('times') ||
        key.contains('garamond') ||
        key.contains('palatino') ||
        key.contains('georgia') ||
        key.contains('bookman') ||
        key.contains('roman') ||
        key.contains('minion') ||
        key.contains('book antiqua')) {
      return serif;
    }
    return sans;
  }
}
