import 'dart:ui';

import '../../../support/lru.dart';

/// LRU for decoded [Image] bitmaps (named to avoid Flutter's painting.ImageCache).
///
/// Evicted images are *not* disposed here: the owning `OfficeImageDecoder`
/// disposes everything it decoded when the document closes.
class DecodedImageCache {
  DecodedImageCache({required int maxBytes})
    : _cache = ByteBudgetLru<String, Image>(maxBytes: maxBytes);

  final ByteBudgetLru<String, Image> _cache;

  Image? get(String key) => _cache.get(key);

  void put(String key, Image image) {
    final bytes = image.width * image.height * 4;
    _cache.put(key, image, bytes);
  }

  void clear() => _cache.clear();
}
