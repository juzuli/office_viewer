import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../api/cancellation.dart';
import '../api/handle.dart';
import '../api/search.dart';
import 'document_controller.dart';

/// Search state for one [OfficeDocumentController]: start a search, step
/// through hits, clear. Hits stream in per part and listeners are notified as
/// they arrive; [next]/[previous] move the current hit and scroll it into
/// view with `OfficeDocumentController.reveal`.
class OfficeSearchController extends ChangeNotifier {
  @internal
  OfficeSearchController.internal(this._owner);

  final OfficeDocumentController _owner;

  /// At most this many hits are kept; [isTruncated] says when more existed.
  static const int maxHits = 10000;

  SearchQuery? _query;
  final List<SearchHit> _hits = [];
  final Map<int, List<SearchHit>> _byPart = {};
  int _current = -1;
  bool _searching = false;
  bool _truncated = false;
  bool _supported = true;
  CancellationSource? _cancel;
  int _generation = 0;
  bool _disposed = false;

  /// The active query, or null when no search is active.
  SearchQuery? get query => _query;

  /// Hits so far, in search order: from the part that was current when the
  /// search started, wrapping around the document.
  List<SearchHit> get hits => List.unmodifiable(_hits);

  int get hitCount => _hits.length;

  /// The hits grouped by part index, for highlighting visible parts.
  Map<int, List<SearchHit>> get hitsByPart => UnmodifiableMapView(_byPart);

  /// Index of the current hit in [hits], or -1.
  int get currentIndex => _current;

  SearchHit? get currentHit =>
      _current >= 0 && _current < _hits.length ? _hits[_current] : null;

  /// True while hits may still arrive.
  bool get isSearching => _searching;

  /// True when the hit cap ([maxHits]) was reached.
  bool get isTruncated => _truncated;

  /// False when the open document has no searchable text.
  bool get isSupported => _supported;

  bool get hasQuery => _query != null;

  /// Searches for [text] (a literal, never a pattern), cancelling any search
  /// in progress. Completes when the search has finished or was superseded.
  Future<void> start(
    String text, {
    bool caseSensitive = false,
    bool wholeWord = false,
  }) => startQuery(
    SearchQuery(text, caseSensitive: caseSensitive, wholeWord: wholeWord),
  );

  /// Like [start] with a full [SearchQuery].
  Future<void> startQuery(SearchQuery query) async {
    _cancelRunning();
    final generation = ++_generation;
    _hits.clear();
    _byPart.clear();
    _current = -1;
    _truncated = false;
    final handle = _owner.handle;
    _supported =
        handle != null && handle.capabilities.contains(OfficeCapability.text);
    if (query.text.isEmpty || handle == null || !_supported) {
      _query = query.text.isEmpty ? null : query;
      _searching = false;
      _notify();
      return;
    }
    _query = query;
    _searching = true;
    final source = CancellationSource();
    _cancel = source;
    _notify();
    try {
      await for (final hit in handle.search(
        query,
        startPart: _owner.currentPart,
        cancel: source.token,
      )) {
        if (generation != _generation || _disposed) return;
        if (_hits.length >= maxHits) {
          _truncated = true;
          break;
        }
        _hits.add(hit);
        (_byPart[hit.partIndex] ??= []).add(hit);
        if (_hits.length == 1) {
          _current = 0;
          _owner.reveal(
            hit.partIndex,
            hit.rects.isEmpty ? null : hit.rects.first,
          );
        }
        _notify();
      }
    } on OperationCancelledException {
      // superseded or cleared
    } catch (e, st) {
      debugPrint('OfficeSearchController: search failed: $e\n$st');
    } finally {
      if (generation == _generation) {
        if (_truncated) source.cancel();
        _searching = false;
        _notify();
      }
    }
  }

  /// Moves to the next hit (wrapping) and reveals it.
  void next() => _step(1);

  /// Moves to the previous hit (wrapping) and reveals it.
  void previous() => _step(-1);

  /// Makes hit [index] (0-based, as [currentIndex]) the current one and
  /// reveals it; out-of-range indices are ignored. Useful to mirror another
  /// device's search: same document and query give the same hits.
  void goToHit(int index) {
    if (index < 0 || index >= _hits.length) return;
    _step(index - _current);
  }

  void _step(int delta) {
    if (_hits.isEmpty) return;
    _current = (_current + delta) % _hits.length;
    if (_current < 0) _current += _hits.length;
    final hit = _hits[_current];
    _owner.reveal(hit.partIndex, hit.rects.isEmpty ? null : hit.rects.first);
    _notify();
  }

  /// Cancels the search and forgets the query and hits.
  void clear() {
    _cancelRunning();
    _generation++;
    final changed = _query != null || _hits.isNotEmpty || _searching;
    _query = null;
    _hits.clear();
    _byPart.clear();
    _current = -1;
    _searching = false;
    _truncated = false;
    _supported = true;
    if (changed) _notify();
  }

  void _cancelRunning() {
    _cancel?.cancel();
    _cancel = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelRunning();
    _generation++;
    super.dispose();
  }
}
