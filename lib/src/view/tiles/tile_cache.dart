import 'dart:collection';
import 'dart:ui' as ui;

import 'tile_key.dart';

/// Counts every `ui.Image` the viewer takes ownership of and every one it
/// disposes, so tests (and diagnostics) can prove nothing leaks.
final class ImageLedger {
  int _created = 0;
  int _disposed = 0;

  /// Images adopted so far.
  int get created => _created;

  /// Images disposed so far.
  int get disposed => _disposed;

  /// Images adopted and not yet disposed.
  int get live => _created - _disposed;

  /// Starts tracking [image]; the ledger's owner must [release] it later.
  ui.Image adopt(ui.Image image) {
    _created++;
    return image;
  }

  /// Disposes [image] and counts it.
  void release(ui.Image image) {
    _disposed++;
    image.dispose();
  }
}

class _Entry {
  _Entry(this.image, this.bytes);
  final ui.Image image;
  final int bytes;
}

/// A byte-budget LRU of decoded tile images.
///
/// * Evicted, replaced and cleared images are **disposed** (through the
///   [ledger]).
/// * Keys in the pinned set (the visible tiles) are never evicted; the cache
///   may exceed its budget by the pinned bytes.
/// * Lookups of tiles of other levels support the "nearest cached level"
///   fallback while the exact tile is still being rendered.
class TileCache {
  TileCache({required this.maxBytes, required this.ledger});

  /// The byte budget; lowering it takes effect on the next [put] or [trimTo].
  int maxBytes;

  final ImageLedger ledger;

  // Insertion order == recency order.
  final LinkedHashMap<TileKey, _Entry> _map = LinkedHashMap();
  Set<TileKey> _pinned = const {};
  int _used = 0;
  bool _closed = false;

  /// True after [close]: nothing more is accepted.
  bool get isClosed => _closed;

  int get usedBytes => _used;
  int get length => _map.length;
  Iterable<TileKey> get keys => _map.keys;

  bool contains(TileKey key) => _map.containsKey(key);

  /// The image for [key], marking it recently used.
  ui.Image? get(TileKey key) {
    final e = _map.remove(key);
    if (e == null) return null;
    _map[key] = e;
    return e.image;
  }

  /// The image for [key] without touching recency.
  ui.Image? peek(TileKey key) => _map[key]?.image;

  /// Stores [image] (already adopted by the [ledger]) under [key]; the cache
  /// owns it from here. Returns false, leaving ownership with the caller,
  /// when one image exceeds the whole budget.
  bool put(TileKey key, ui.Image image) {
    final bytes = image.width * image.height * 4;
    if (_closed || bytes > maxBytes) return false;
    _remove(key);
    _map[key] = _Entry(image, bytes);
    _used += bytes;
    _evictToBudget();
    return true;
  }

  /// The tiles that must not be evicted now.
  void setPinned(Set<TileKey> keys) => _pinned = keys;

  bool isPinned(TileKey key) => _pinned.contains(key);

  /// Removes (and disposes) [key].
  bool remove(TileKey key) => _remove(key);

  /// Removes every entry of [part].
  void evictPart(int part) => evictWhere((k) => k.part == part);

  /// Removes every entry matching [test], pinned or not.
  void evictWhere(bool Function(TileKey key) test) {
    for (final k in _map.keys.where(test).toList()) {
      _remove(k);
    }
  }

  /// Evicts unpinned least recently used entries until at most [bytes] are
  /// held (pinned ones may keep it higher).
  void trimTo(int bytes) {
    for (final k in _map.keys.toList()) {
      if (_used <= bytes) break;
      if (_pinned.contains(k)) continue;
      _remove(k);
    }
  }

  /// Disposes everything.
  void clear() {
    for (final e in _map.values) {
      ledger.release(e.image);
    }
    _map.clear();
    _used = 0;
  }

  /// Disposes everything and refuses further images (the owner is gone), so a
  /// render that finishes late cannot leak into a dead cache.
  void close() {
    _closed = true;
    clear();
  }

  void _evictToBudget() => trimTo(maxBytes);

  bool _remove(TileKey key) {
    final e = _map.remove(key);
    if (e == null) return false;
    _used -= e.bytes;
    ledger.release(e.image);
    return true;
  }
}
