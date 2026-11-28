import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../api/cancellation.dart';
import '../../api/handle.dart';
import '../../api/tiles.dart';
import 'thumbnail_cache.dart';
import 'tile_cache.dart';
import 'tile_key.dart';

/// One tile the view wants right now.
@immutable
final class WantedTile {
  const WantedTile({
    required this.key,
    required this.region,
    required this.scale,
    required this.rank,
    this.distance = 0,
  });

  final TileKey key;

  /// The region to render, in part points (already clipped to the part).
  final ui.Rect region;

  /// Device pixels per point.
  final double scale;

  /// Scheduling class, lower first: 0 base of a visible part, 1 visible tile,
  /// 2 base of a nearby part, 3 nearby tile.
  final int rank;

  /// Distance of the tile from the viewport centre; nearer first within a
  /// [rank].
  final double distance;

  TilePriority get priority => switch (rank) {
    0 || 2 => TilePriority.thumbnail,
    1 => TilePriority.visible,
    _ => TilePriority.nearby,
  };
}

class _Job {
  _Job(this.want) : cancel = CancellationSource();
  final WantedTile want;
  final CancellationSource cancel;
  bool cancelled = false;
}

class _Failure {
  int attempts = 0;
  bool waiting = false;
}

/// Renders the wanted tiles through the handle and files the results in the
/// caches.
///
/// * A priority queue ordered by (rank, distance) with up to
///   `handle.maxConcurrentRenders` renders in flight.
/// * Every render has its own [CancellationSource]; tiles that leave the
///   wanted set are cancelled, and a result that arrives late is disposed.
/// * A tile that fails goes to a negative cache: it is retried with a growing
///   delay, then given up on ([maxAttempts]); the view paints a hatch pattern
///   for it meanwhile.
/// * With `onlyBase` (during a fling) only base images are started.
class TileScheduler {
  TileScheduler({
    required this.handle,
    required this.tiles,
    required this.thumbnails,
    required this.ledger,
    this.onChanged,
    this.baseBackoff = const Duration(milliseconds: 250),
    this.maxAttempts = 3,
  });

  final OfficeDocumentHandle handle;
  final TileCache tiles;
  final ThumbnailCache thumbnails;
  final ImageLedger ledger;

  /// Called when a tile arrived or a failure became visible.
  final VoidCallback? onChanged;

  final Duration baseBackoff;
  final int maxAttempts;

  Map<TileKey, WantedTile> _wanted = const {};
  final Map<TileKey, _Job> _inflight = {};
  final Set<_Job> _zombies = {};
  final Map<TileKey, _Failure> _failures = {};
  final List<Timer> _timers = [];
  bool _onlyBase = false;
  bool _disposed = false;

  /// Renders currently running for wanted tiles.
  int get inflightCount => _inflight.length;

  /// Wanted tiles not yet cached, running or given up on.
  int get queuedCount => _wanted.values.where(_startable).length;

  /// Whether [key] failed at least once and has not rendered since.
  bool hasFailed(TileKey key) => (_failures[key]?.attempts ?? 0) > 0;

  /// Whether [key] was given up on.
  bool hasGivenUp(TileKey key) =>
      (_failures[key]?.attempts ?? 0) >= maxAttempts;

  bool _cached(TileKey key) =>
      key.isBase ? thumbnails.contains(key) : tiles.contains(key);

  bool _startable(WantedTile w) {
    if (_cached(w.key) || _inflight.containsKey(w.key)) return false;
    final f = _failures[w.key];
    if (f != null && (f.waiting || f.attempts >= maxAttempts)) return false;
    return true;
  }

  /// Replaces the wanted set. Renders of tiles no longer wanted are
  /// cancelled; new work starts as slots free up.
  void update(Iterable<WantedTile> wanted, {bool onlyBase = false}) {
    if (_disposed) return;
    _onlyBase = onlyBase;
    _wanted = {for (final w in wanted) w.key: w};
    for (final key in _inflight.keys.toList()) {
      if (!_wanted.containsKey(key)) {
        final job = _inflight.remove(key)!;
        job.cancelled = true;
        _zombies.add(job);
        job.cancel.cancel('left the visible set');
      }
    }
    _failures.removeWhere((k, _) => !_wanted.containsKey(k));
    _pump();
  }

  void _pump() {
    if (_disposed) return;
    final slots = handle.maxConcurrentRenders < 1
        ? 1
        : handle.maxConcurrentRenders;
    while (_inflight.length + _zombies.length < slots) {
      WantedTile? best;
      for (final w in _wanted.values) {
        if (!_startable(w)) continue;
        if (_onlyBase && !w.key.isBase) continue;
        if (best == null ||
            w.rank < best.rank ||
            (w.rank == best.rank && w.distance < best.distance)) {
          best = w;
        }
      }
      if (best == null) return;
      final job = _Job(best);
      _inflight[best.key] = job;
      unawaited(_run(job));
    }
  }

  Future<void> _run(_Job job) async {
    final w = job.want;
    RenderedTile? tile;
    ui.Image? image;
    try {
      final request = TileRequest(
        partIndex: w.key.part,
        region: w.region,
        scale: w.scale,
        partRevision: w.key.revision,
        priority: w.priority,
        background: w.priority != TilePriority.visible,
      );
      tile = await handle.renderTile(request, cancel: job.cancel.token);
      if (job.cancelled || _disposed) {
        tile.dispose();
        return;
      }
      switch (tile) {
        case ImageTile(image: final i):
          image = i; // ownership moves to the caches
        case PixelTile():
          image = await tile.toImage();
          tile.dispose();
      }
      ledger.adopt(image);
      if (job.cancelled || _disposed) {
        ledger.release(image);
        return;
      }
      final cache = w.key.isBase ? thumbnails : tiles;
      if (!cache.put(w.key, image)) ledger.release(image);
      _failures.remove(w.key);
      onChanged?.call();
    } on OperationCancelledException {
      // Superseded: nothing to store.
    } catch (e) {
      if (!job.cancelled && !_disposed) {
        debugPrint('office_viewer: tile ${w.key} failed: $e');
        _noteFailure(w.key);
      }
    } finally {
      if (identical(_inflight[w.key], job)) _inflight.remove(w.key);
      _zombies.remove(job);
      _pump();
    }
  }

  void _noteFailure(TileKey key) {
    final f = _failures.putIfAbsent(key, _Failure.new);
    f.attempts++;
    if (f.attempts >= maxAttempts) {
      onChanged?.call();
      return;
    }
    f.waiting = true;
    final delay = baseBackoff * (1 << (f.attempts - 1));
    late final Timer timer;
    timer = Timer(delay, () {
      _timers.remove(timer);
      f.waiting = false;
      _pump();
    });
    _timers.add(timer);
    onChanged?.call();
  }

  /// Forgets failures so tiles are tried again (e.g. after memory was freed).
  void clearFailures() {
    _failures.clear();
    _pump();
  }

  /// Cancels everything; late results are disposed.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    for (final job in _inflight.values) {
      job.cancelled = true;
      job.cancel.cancel('disposed');
    }
    _zombies.addAll(_inflight.values);
    _inflight.clear();
    _wanted = const {};
  }
}
