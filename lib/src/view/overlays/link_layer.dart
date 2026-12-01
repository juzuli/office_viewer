import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart' show Offset;

import '../../api/links.dart';
import '../viewport/viewport_controller.dart';

/// Link lookup for the viewport: loads the links of the visible parts lazily
/// (through the controller's cache), answers "what link is under this
/// point" for taps and the hover cursor, and decides which targets may be
/// followed.
class DocumentLinks {
  DocumentLinks(this.viewport) {
    viewport.addListener(_prefetch);
  }

  final ViewportController viewport;
  final Map<int, List<PartLink>> _loaded = {};
  final Set<int> _loading = {};
  bool _disposed = false;
  int _generation = 0;

  /// The only schemes handed to the host's `onExternalLink`. Everything else
  /// (`javascript:`, `file:`, `data:`, `vbscript:`, custom app schemes,
  /// scheme-less paths) is blocked: a document must not be able to make the
  /// host open arbitrary things.
  static const Set<String> allowedSchemes = {'http', 'https', 'mailto', 'tel'};

  /// Whether [uri] may be passed to the host's `onExternalLink`.
  static bool isAllowed(Uri uri) =>
      allowedSchemes.contains(uri.scheme.toLowerCase());

  /// Forgets everything (the document changed).
  void reset() {
    _generation++;
    _loaded.clear();
    _loading.clear();
    _prefetch();
  }

  void _prefetch() {
    if (_disposed || !viewport.options.linksEnabled) return;
    final geo = viewport.geometry;
    final range = geo?.visibleParts();
    if (range == null) return;
    for (var i = range.$1; i <= range.$2; i++) {
      if (_loaded.containsKey(i) || !_loading.add(i)) continue;
      final generation = _generation;
      unawaited(
        viewport.owner.loadLinks(i).then((links) {
          _loading.remove(i);
          if (_disposed || generation != _generation) return;
          _loaded[i] = links;
        }),
      );
    }
  }

  /// The link at [viewportPosition], or null. Parts whose links have not
  /// loaded yet answer null.
  PartLink? linkAt(Offset viewportPosition) {
    final geo = viewport.geometry;
    final hit = geo?.hitTest(viewportPosition);
    if (hit == null) return null;
    final links = _loaded[hit.part];
    if (links == null) return null;
    for (final link in links) {
      for (final r in link.rects) {
        if (r.contains(hit.position)) return link;
      }
    }
    return null;
  }

  /// Like [linkAt] but waits for the part's links to load.
  Future<PartLink?> linkAtAsync(Offset viewportPosition) async {
    final geo = viewport.geometry;
    final hit = geo?.hitTest(viewportPosition);
    if (hit == null) return null;
    if (!_loaded.containsKey(hit.part)) {
      final generation = _generation;
      final links = await viewport.owner.loadLinks(hit.part);
      if (_disposed || generation != _generation) return null;
      _loaded[hit.part] = links;
    }
    return linkAt(viewportPosition);
  }

  void dispose() {
    _disposed = true;
    viewport.removeListener(_prefetch);
  }

  @visibleForTesting
  int get loadedParts => _loaded.length;
}
