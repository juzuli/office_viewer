import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../paint/cache.dart';

/// Decodes embedded image parts with LRU caching.
///
/// One decoder belongs to exactly one open document: cache keys are in-package
/// part paths (e.g. `ppt/media/image1.png`) which are only unique per document.
/// Every image it decodes is owned by the decoder and released by [dispose].
class OfficeImageDecoder {
  OfficeImageDecoder({DecodedImageCache? cache})
    : _cache = cache ?? DecodedImageCache(maxBytes: 64 << 20);

  final DecodedImageCache _cache;
  final List<ui.Image> _owned = [];
  bool _disposed = false;

  DecodedImageCache get cache => _cache;

  Future<ui.Image?> decode(String cacheKey, Uint8List bytes) async {
    final cached = _cache.get(cacheKey);
    if (cached != null) return cached;

    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      final image = frame.image;
      if (_disposed) {
        image.dispose();
        return null;
      }
      _owned.add(image);
      _cache.put(cacheKey, image);
      return image;
    } catch (_) {
      return null;
    }
  }

  ui.Image? getCached(String cacheKey) => _cache.get(cacheKey);

  void clear() => _cache.clear();

  /// Drops the cache and disposes every image this decoder produced.
  void dispose() {
    _disposed = true;
    _cache.clear();
    for (final image in _owned) {
      image.dispose();
    }
    _owned.clear();
  }
}
