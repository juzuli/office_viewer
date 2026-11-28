import 'package:flutter/services.dart';

import 'font_families.dart';

/// Where the bytes of one custom font file come from.
typedef FontBytesSource = Future<ByteData> Function();

/// Registers fonts with the engine, lazily and once per family.
///
/// Office typeface names map to the bundled, renamed families
/// ([BundledFonts]); unknown names fall back by name heuristics. The worker
/// reports which families a document needs and [ensureFamilies] loads only
/// those (the bundled set is 5 families x 4 styles). Loads are memoised
/// futures, so concurrent callers share one load and later calls are free.
///
/// Hosts add their own fonts with [FontRegistry.custom].
class FontRegistry {
  FontRegistry({Future<ByteData> Function(String asset)? assetLoader})
    : _assetLoader = assetLoader ?? _defaultAssetLoader,
      _custom = const {},
      _aliases = const {};

  /// A registry that also knows host fonts.
  ///
  /// [families] maps a family name to the sources of its files (regular, bold,
  /// italic, bold italic: any subset, the engine picks the style from the
  /// font's own metadata). [aliases] maps Office typeface names (any case) to
  /// a family of this registry or a bundled one, e.g. `{'Segoe UI': 'Inter'}`.
  FontRegistry.custom({
    Map<String, List<FontBytesSource>> families = const {},
    Map<String, String> aliases = const {},
    Future<ByteData> Function(String asset)? assetLoader,
  }) : _assetLoader = assetLoader ?? _defaultAssetLoader,
       _custom = {for (final e in families.entries) e.key: e.value},
       _aliases = {
         for (final e in aliases.entries) e.key.trim().toLowerCase(): e.value,
       };

  /// The shared registry used by [OfficeSuiteEngine] unless told otherwise.
  static final FontRegistry instance = FontRegistry();

  final Future<ByteData> Function(String asset) _assetLoader;
  final Map<String, List<FontBytesSource>> _custom;
  final Map<String, String> _aliases;
  final Map<String, Future<void>> _loads = {};
  final Set<String> _registered = {};

  /// Families whose load finished (for tests and diagnostics).
  Set<String> get registeredFamilies => Set.unmodifiable(_registered);

  /// How many families were ever requested for loading.
  int get loadCount => _loads.length;

  /// The registered family that stands in for the Office typeface
  /// [officeName]: an alias, a custom family (case-insensitive), or a bundled
  /// family by name heuristics. Idempotent.
  String familyFor(String? officeName) {
    if (officeName == null || officeName.trim().isEmpty) {
      return BundledFonts.sans;
    }
    final key = officeName.trim();
    final lower = key.toLowerCase();
    final alias = _aliases[lower];
    if (alias != null) return alias;
    for (final name in _custom.keys) {
      if (name.toLowerCase() == lower) return name;
    }
    return BundledFonts.resolve(key);
  }

  /// Loads the families that [officeNames] map to. Safe to call repeatedly and
  /// concurrently.
  Future<void> ensureFamilies(Iterable<String?> officeNames) {
    final wanted = {for (final n in officeNames) familyFor(n)};
    return Future.wait([for (final f in wanted) _load(f)]);
  }

  /// Loads every bundled family (and custom ones).
  Future<void> ensureRegistered() =>
      ensureFamilies([...BundledFonts.families, ..._custom.keys]);

  Future<void> _load(String family) =>
      _loads.putIfAbsent(family, () => _register(family));

  Future<void> _register(String family) async {
    final loader = FontLoader(family);
    final custom = _custom[family];
    final List<FontBytesSource> sources =
        custom ??
        (BundledFonts.families.contains(family)
            ? [
                for (final p in BundledFonts.assetsOf(family))
                  () => _assetLoader(p),
              ]
            : const []);
    // Resolve every file first so one missing style cannot fail the family.
    final files = await Future.wait([
      for (final s in sources)
        Future<ByteData?>(() async {
          try {
            return await s();
          } catch (_) {
            return null;
          }
        }),
    ]);
    var added = 0;
    for (final data in files) {
      if (data == null) continue;
      loader.addFont(Future.value(data));
      added++;
    }
    if (added == 0) return;
    try {
      await loader.load();
      _registered.add(family);
    } catch (_) {
      // Never crash the viewer on a font load failure.
    }
  }

  static const String _packagePrefix = 'packages/office_viewer/';

  /// Loads a bundled font. Inside this package's own tests (and a host that
  /// bundles the files itself) the asset is keyed without the package prefix.
  static Future<ByteData> _defaultAssetLoader(String asset) async {
    try {
      return await rootBundle.load('$_packagePrefix$asset');
    } catch (_) {
      return rootBundle.load(asset);
    }
  }
}
