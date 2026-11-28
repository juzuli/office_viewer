import 'package:flutter/services.dart';

/// Maps Office typeface names to bundled OFL families and loads assets.
class FontRegistry {
  FontRegistry._();

  static final FontRegistry instance = FontRegistry._();

  static const Map<String, String> substitution = {
    'Arial': 'Liberation Sans',
    'Helvetica': 'Liberation Sans',
    'Times New Roman': 'Liberation Serif',
    'Times': 'Liberation Serif',
    'Courier New': 'Liberation Mono',
    'Courier': 'Liberation Mono',
    'Calibri': 'Carlito',
    'Cambria': 'Caladea',
  };

  static const _assetFamilies = <String, List<String>>{
    'Liberation Sans': [
      'packages/office_viewer/assets/fonts/LiberationSans-Regular.ttf',
      'packages/office_viewer/assets/fonts/LiberationSans-Bold.ttf',
      'packages/office_viewer/assets/fonts/LiberationSans-Italic.ttf',
      'packages/office_viewer/assets/fonts/LiberationSans-BoldItalic.ttf',
    ],
    'Liberation Serif': [
      'packages/office_viewer/assets/fonts/LiberationSerif-Regular.ttf',
      'packages/office_viewer/assets/fonts/LiberationSerif-Bold.ttf',
      'packages/office_viewer/assets/fonts/LiberationSerif-Italic.ttf',
      'packages/office_viewer/assets/fonts/LiberationSerif-BoldItalic.ttf',
    ],
    'Liberation Mono': [
      'packages/office_viewer/assets/fonts/LiberationMono-Regular.ttf',
      'packages/office_viewer/assets/fonts/LiberationMono-Bold.ttf',
      'packages/office_viewer/assets/fonts/LiberationMono-Italic.ttf',
      'packages/office_viewer/assets/fonts/LiberationMono-BoldItalic.ttf',
    ],
    'Carlito': [
      'packages/office_viewer/assets/fonts/Carlito-Regular.ttf',
      'packages/office_viewer/assets/fonts/Carlito-Bold.ttf',
      'packages/office_viewer/assets/fonts/Carlito-Italic.ttf',
      'packages/office_viewer/assets/fonts/Carlito-BoldItalic.ttf',
    ],
    'Caladea': [
      'packages/office_viewer/assets/fonts/Caladea-Regular.ttf',
      'packages/office_viewer/assets/fonts/Caladea-Bold.ttf',
      'packages/office_viewer/assets/fonts/Caladea-Italic.ttf',
      'packages/office_viewer/assets/fonts/Caladea-BoldItalic.ttf',
    ],
  };

  final Set<String> _loaded = {};

  String familyFor(String? officeName) {
    if (officeName == null || officeName.isEmpty) {
      return 'Liberation Sans';
    }
    final key = officeName.trim();
    return substitution[key] ?? key;
  }

  Future<void> ensureRegistered() async {
    for (final entry in _assetFamilies.entries) {
      if (_loaded.contains(entry.key)) continue;
      await _registerFamily(entry.key, entry.value);
      _loaded.add(entry.key);
    }
  }

  Future<void> _registerFamily(String family, List<String> assets) async {
    final loader = FontLoader(family);
    for (final path in assets) {
      try {
        loader.addFont(Future.value(await _loadAsset(path)));
      } catch (_) {
        // Skip missing glyph files; substitution still works with regular.
      }
    }
    try {
      await loader.load();
    } catch (_) {
      // Never crash view on font load failure.
    }
  }

  static const String _packagePrefix = 'packages/office_viewer/';

  /// Loads a bundled font. Inside this package's own tests (and a host that
  /// bundles the files itself) the asset is keyed without the package prefix.
  Future<ByteData> _loadAsset(String key) async {
    try {
      return await rootBundle.load(key);
    } catch (_) {
      if (key.startsWith(_packagePrefix)) {
        return rootBundle.load(key.substring(_packagePrefix.length));
      }
      rethrow;
    }
  }
}
