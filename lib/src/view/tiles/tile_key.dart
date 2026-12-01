import 'package:flutter/foundation.dart';

/// Identity of one cached tile (or of a part's low-resolution base image).
///
/// [docId] is the document generation of the render caches, so a result that
/// arrives after the handle changed can never be mistaken for a current one.
@immutable
final class TileKey {
  const TileKey({
    required this.docId,
    required this.part,
    required this.revision,
    required this.level,
    required this.col,
    required this.row,
  });

  /// A part's whole-part, low-resolution underlay.
  const TileKey.base({
    required this.docId,
    required this.part,
    required this.revision,
  }) : level = baseLevel,
       col = 0,
       row = 0;

  /// The pseudo-level of base images.
  static const int baseLevel = -1000;

  final int docId;
  final int part;
  final int revision;

  /// LOD level: the tile is rendered at `2^(level/2)` device px per point.
  final int level;
  final int col;
  final int row;

  bool get isBase => level == baseLevel;

  @override
  bool operator ==(Object other) =>
      other is TileKey &&
      other.docId == docId &&
      other.part == part &&
      other.revision == revision &&
      other.level == level &&
      other.col == col &&
      other.row == row;

  @override
  int get hashCode => Object.hash(docId, part, revision, level, col, row);

  @override
  String toString() => isBase
      ? 'TileKey(base part $part)'
      : 'TileKey(part $part L$level [$col,$row])';
}
