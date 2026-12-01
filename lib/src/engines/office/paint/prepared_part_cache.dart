import 'dart:collection';

import 'prepared_part.dart';

/// An LRU of [PreparedPart]s bounded by their **estimated native cost**
/// (`ResourceLimits.displayListCacheBytes`).
///
/// Parts grow as tiles prepare more of them, so the cost is re-measured with
/// [recharge] after each render. An evicted part that a render still uses is
/// disposed when that render unpins it.
class PreparedPartCache {
  PreparedPartCache({required this.maxBytes});

  int maxBytes;
  final LinkedHashMap<int, PreparedPart> _parts = LinkedHashMap();

  int get length => _parts.length;

  /// Estimated bytes of everything held.
  int get usedBytes {
    var n = 0;
    for (final p in _parts.values) {
      n += p.estimatedBytes;
    }
    return n;
  }

  /// The part for [key] (most recently used), created by [create] on a miss.
  PreparedPart obtain(int key, PreparedPart Function() create) {
    var part = _parts.remove(key);
    part ??= create();
    _parts[key] = part;
    return part;
  }

  PreparedPart? peek(int key) => _parts[key];

  /// Evicts least recently used parts until the estimate fits [maxBytes]. The
  /// most recent part always stays (a single part larger than the budget is
  /// still rendered, just alone).
  void recharge() {
    var used = usedBytes;
    while (used > maxBytes && _parts.length > 1) {
      final key = _parts.keys.first;
      final part = _parts.remove(key)!;
      used -= part.estimatedBytes;
      part.retire();
    }
  }

  void remove(int key) => _parts.remove(key)?.retire();

  void clear() {
    final all = _parts.values.toList();
    _parts.clear();
    for (final p in all) {
      p.retire();
    }
  }
}
