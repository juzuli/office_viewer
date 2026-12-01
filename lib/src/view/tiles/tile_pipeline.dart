import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../api/handle.dart';
import '../../api/parts.dart';
import '../../controller/render_caches.dart';
import '../viewport/viewport_controller.dart';
import 'lod.dart';
import 'thumbnail_cache.dart';
import 'tile_cache.dart';
import 'tile_key.dart';
import 'tile_scheduler.dart';

/// Connects a viewport to the tile caches: decides which tiles and base
/// images are wanted for what is on screen (plus half a viewport of
/// prefetch, for every part kind) and hands them to the [TileScheduler].
///
/// * The level of detail is **frozen while the scale changes** (a pinch or a
///   zoom animation): existing images are just scaled by the GPU. It commits
///   once the scale has been stable for [stableFor].
/// * During a fling only base images are fetched.
///
/// It is a [ChangeNotifier] that notifies when pixels arrived, so the tile
/// layer repaints.
class TilePipeline extends ChangeNotifier {
  TilePipeline({
    required this.handle,
    required this.viewport,
    required this.caches,
    required this.devicePixelRatio,
    this.stableFor = const Duration(milliseconds: 120),
  }) {
    scheduler = TileScheduler(
      handle: handle,
      tiles: caches.tiles,
      thumbnails: caches.thumbnails,
      ledger: caches.ledger,
      onChanged: _onPixels,
    );
    viewport.addListener(_onViewport);
  }

  final OfficeDocumentHandle handle;
  final ViewportController viewport;
  final RenderCaches caches;
  final Duration stableFor;

  /// Device pixel ratio of the screen showing the view.
  double devicePixelRatio;

  late final TileScheduler scheduler;
  Timer? _stableTimer;
  bool _disposed = false;
  bool _scaleDirty = false;
  double _lodScale = 0;
  int _lastSignature = 0;
  bool _lastOnlyBase = false;

  /// Device pixels per point the current tiles were chosen for; 0 before the
  /// first update.
  double get lodScale => _lodScale;

  /// True while the scale is still changing and the level of detail frozen.
  bool get isScaleFrozen => _scaleDirty;

  TileCache get tiles => caches.tiles;
  ThumbnailCache get thumbnails => caches.thumbnails;

  /// The LOD level used for parts of [kind] right now.
  int levelFor(PartKind kind) {
    final cap = kind == PartKind.sheet
        ? viewport.options.maxSheetDevicePxPerPoint
        : viewport.options.maxPageDevicePxPerPoint;
    return Lod.levelFor(_lodScale <= 0 ? 1 : _lodScale, maxScale: cap);
  }

  /// Whether [key] failed to render (the tile layer paints a hatch).
  bool hasFailed(TileKey key) => scheduler.hasFailed(key);

  void _onPixels() {
    if (!_disposed) notifyListeners();
  }

  void _onViewport() {
    if (_disposed || !viewport.isInitialized) return;
    final scale = viewport.transform.scale * devicePixelRatio;
    if (_lodScale == 0) {
      _lodScale = scale;
    } else if ((scale / _lodScale - 1).abs() > 1e-3) {
      _scaleDirty = true;
      _stableTimer?.cancel();
      _stableTimer = Timer(stableFor, _commit);
    }
    _update();
  }

  void _commit() {
    _stableTimer = null;
    if (_disposed || !viewport.isInitialized) return;
    _lodScale = viewport.transform.scale * devicePixelRatio;
    _scaleDirty = false;
    _update(force: true);
    notifyListeners();
  }

  /// Recomputes the wanted tiles now (for example after the device pixel
  /// ratio changed).
  void refresh() {
    _lodScale = 0;
    _scaleDirty = false;
    _onViewport();
    notifyListeners();
  }

  void _update({bool force = false}) {
    final geo = viewport.geometry;
    if (geo == null || viewport.size.isEmpty) return;
    final layout = geo.layout;
    final t = geo.transform;
    final size = viewport.size;
    final visible = t.visibleDocRect(size);
    final near = visible.inflate(
      math.max(size.width, size.height) / 2 / t.scale,
    );
    final range = layout.visibleRange(near);
    final wanted = <WantedTile>[];
    final pinnedTiles = <TileKey>{};
    final pinnedBases = <TileKey>{};
    if (range != null) {
      final centre = visible.center;
      final parts = viewport.parts;
      for (var i = range.$1; i <= range.$2 && i < parts.length; i++) {
        final part = parts[i];
        final partDoc = layout.partRect(i);
        final isVisible = visible.overlaps(partDoc);
        final origin = partDoc.topLeft;
        final baseScale = Lod.baseScaleFor(part.size);
        if (baseScale != null) {
          final key = TileKey.base(
            docId: caches.docId,
            part: i,
            revision: part.revision,
          );
          if (isVisible) pinnedBases.add(key);
          wanted.add(
            WantedTile(
              key: key,
              region: Offset.zero & part.size,
              scale: baseScale,
              rank: isVisible ? 0 : 2,
              distance: (partDoc.center - centre).distance,
            ),
          );
        }
        if (_scaleDirty) continue;
        final level = levelFor(part.kind);
        final grid = TileGrid(part.size, level);
        final nearInPart = near.intersect(partDoc).shift(-origin);
        final visInPart = visible.intersect(partDoc).shift(-origin);
        // The regions of the part that need tiles: the neighbourhood of the
        // viewport and, for frozen panes, the pinned bands (whatever is
        // scrolled, they are drawn from the top and left of the part).
        final regions = <(Rect near, Rect vis)>[(nearInPart, visInPart)];
        final ext = geo.stickyExtent(i);
        if (ext.rows > 0 && nearInPart.width >= 0) {
          regions.add((
            Rect.fromLTRB(nearInPart.left, 0, nearInPart.right, ext.rows),
            Rect.fromLTRB(visInPart.left, 0, visInPart.right, ext.rows),
          ));
        }
        if (ext.cols > 0 && nearInPart.height >= 0) {
          regions.add((
            Rect.fromLTRB(0, nearInPart.top, ext.cols, nearInPart.bottom),
            Rect.fromLTRB(0, visInPart.top, ext.cols, visInPart.bottom),
          ));
        }
        if (ext.rows > 0 && ext.cols > 0) {
          final corner = Rect.fromLTRB(0, 0, ext.cols, ext.rows);
          regions.add((corner, corner));
        }
        final seen = <TileKey>{};
        for (final (nearRegion, visRegion) in regions) {
          final r = grid.range(nearRegion);
          if (r == null) continue;
          for (var row = r.$3; row <= r.$4; row++) {
            for (var col = r.$1; col <= r.$2; col++) {
              final rect = grid.tileRect(col, row);
              if (rect.isEmpty) continue;
              final key = TileKey(
                docId: caches.docId,
                part: i,
                revision: part.revision,
                level: level,
                col: col,
                row: row,
              );
              if (!seen.add(key)) continue;
              final vis = visRegion.overlaps(rect) && isVisible;
              if (vis) pinnedTiles.add(key);
              wanted.add(
                WantedTile(
                  key: key,
                  region: rect,
                  scale: grid.scale,
                  rank: vis ? 1 : 3,
                  distance: (rect.shift(origin).center - centre).distance,
                ),
              );
            }
          }
        }
      }
    }
    caches.tiles.setPinned(pinnedTiles);
    caches.thumbnails.setPinned(pinnedBases);
    final onlyBase = viewport.isFlinging;
    final signature = Object.hashAll([
      for (final w in wanted) w.key,
      for (final w in wanted) w.rank,
    ]);
    if (!force && signature == _lastSignature && onlyBase == _lastOnlyBase) {
      return;
    }
    _lastSignature = signature;
    _lastOnlyBase = onlyBase;
    scheduler.update(wanted, onlyBase: onlyBase);
  }

  @override
  void dispose() {
    _disposed = true;
    _stableTimer?.cancel();
    viewport.removeListener(_onViewport);
    scheduler.dispose();
    caches.tiles.setPinned(const {});
    caches.thumbnails.setPinned(const {});
    super.dispose();
  }
}
