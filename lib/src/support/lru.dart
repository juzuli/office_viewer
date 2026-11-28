/// A least-recently-used cache bounded by a byte budget.
///
/// Generalised from the Office engine's image cache so tile caches, image
/// stores and text caches share one implementation. [onEvict] is called for
/// **every entry that leaves the cache**: evicted for budget, replaced by a
/// `put` of the same key, [remove]d or dropped by [clear]. That is where a
/// value that owns native resources (a `ui.Image`) must be disposed.
///
/// A value larger than the whole budget is not stored: [put] returns false,
/// [onEvict] is not called for it and the caller still owns it.
class ByteBudgetLru<K, V> {
  ByteBudgetLru({required this.maxBytes, this._onEvict});

  /// The byte budget. Can be lowered at runtime with [trimTo].
  int maxBytes;

  final void Function(K key, V value)? _onEvict;

  // Insertion order == recency order (re-inserted on every hit).
  final Map<K, _Entry<V>> _map = {};
  int _used = 0;

  /// Bytes currently held.
  int get usedBytes => _used;

  int get length => _map.length;

  bool get isEmpty => _map.isEmpty;

  Iterable<K> get keys => _map.keys;

  bool containsKey(K key) => _map.containsKey(key);

  /// The value for [key] and marks it most recently used.
  V? get(K key) {
    final e = _map.remove(key);
    if (e == null) return null;
    _map[key] = e;
    return e.value;
  }

  /// The value for [key] without touching recency.
  V? peek(K key) => _map[key]?.value;

  /// Stores [value] costing [bytes]. Returns false when [bytes] exceeds
  /// [maxBytes] (nothing stored).
  bool put(K key, V value, int bytes) {
    if (bytes > maxBytes) return false;
    _removeKey(key);
    while (_used + bytes > maxBytes && _map.isNotEmpty) {
      _removeKey(_map.keys.first);
    }
    _map[key] = _Entry(value, bytes);
    _used += bytes;
    return true;
  }

  /// Removes [key]; calls [onEvict]. Returns whether it was present.
  bool remove(K key) => _removeKey(key);

  /// Evicts least recently used entries until at most [bytes] remain.
  void trimTo(int bytes) {
    while (_used > bytes && _map.isNotEmpty) {
      _removeKey(_map.keys.first);
    }
  }

  /// Removes everything; calls [onEvict] for each entry.
  void clear() {
    final entries = _map.entries.toList();
    _map.clear();
    _used = 0;
    final cb = _onEvict;
    if (cb != null) {
      for (final e in entries) {
        cb(e.key, e.value.value);
      }
    }
  }

  bool _removeKey(K key) {
    final old = _map.remove(key);
    if (old == null) return false;
    _used -= old.bytes;
    _onEvict?.call(key, old.value);
    return true;
  }
}

class _Entry<V> {
  _Entry(this.value, this.bytes);
  final V value;
  final int bytes;
}
