import 'package:meta/meta.dart';

import '../view/tiles/thumbnail_cache.dart';
import '../view/tiles/tile_cache.dart';

/// The rendered-tile and base-image caches of one controller.
///
/// The controller owns them (not the view) so they survive the view being
/// remounted; they are cleared when the document changes and disposed with
/// the controller. `@internal`: only the view uses them.
@internal
final class RenderCaches {
  RenderCaches({required int tileBytes}) {
    tiles = TileCache(maxBytes: tileBytes, ledger: ledger);
    thumbnails = ThumbnailCache(
      maxBytes: _thumbBytes(tileBytes),
      ledger: ledger,
    );
  }

  /// Every image the caches (or a scheduler on their behalf) adopt.
  final ImageLedger ledger = ImageLedger();

  late final TileCache tiles;
  late final ThumbnailCache thumbnails;

  /// The document generation: part of every `TileKey`, bumped when the
  /// handle changes so results of the old document can never be used.
  int docId = 0;

  static int _thumbBytes(int tileBytes) => tileBytes ~/ 8;

  /// Applies a new tile budget.
  void setBudget(int tileBytes) {
    tiles.maxBytes = tileBytes;
    thumbnails.maxBytes = _thumbBytes(tileBytes);
    tiles.trimTo(tileBytes);
    thumbnails.trimTo(thumbnails.maxBytes);
  }

  /// Drops everything and starts a new document generation.
  void resetForNewDocument() {
    clear();
    docId++;
  }

  /// Drops the cached pixels of [parts] (their content changed).
  void evictParts(Iterable<int> parts) {
    for (final p in parts) {
      tiles.evictPart(p);
      thumbnails.evictPart(p);
    }
  }

  /// Frees memory on pressure. [aggressive] (the app was paused) drops every
  /// tile that is not on screen; otherwise half the budget is kept.
  void trim({bool aggressive = false}) {
    if (aggressive) {
      tiles.trimTo(0);
      thumbnails.trimTo(thumbnails.maxBytes ~/ 2);
    } else {
      tiles.trimTo(tiles.maxBytes ~/ 2);
      thumbnails.trimTo(thumbnails.maxBytes ~/ 2);
    }
  }

  void clear() {
    tiles.clear();
    thumbnails.clear();
  }

  void dispose() {
    tiles.close();
    thumbnails.close();
  }
}
