import 'tile_cache.dart';

/// The low-resolution whole-part images drawn under the tiles, so a part is
/// never blank while its sharp tiles render. Keys are `TileKey.base`; the
/// eviction rules are those of [TileCache].
class ThumbnailCache extends TileCache {
  ThumbnailCache({required super.maxBytes, required super.ledger});
}
