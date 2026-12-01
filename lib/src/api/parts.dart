import 'dart:ui';

/// What a "part" of a document is. Maps to the user-facing concept:
/// Writer = pages, Calc = sheets, Impress = slides.
enum PartKind { page, sheet, slide }

/// One addressable unit of a document: a page, a sheet or a slide.
///
/// All geometry in the API is expressed in **part points**: 1/72 inch, origin
/// top-left, after the part's rotation has been applied.
final class PartInfo {
  const PartInfo({
    required this.index,
    required this.kind,
    required this.size,
    this.name,
    this.label,
    this.revision = 0,
    this.stickyRows = 0,
    this.stickyCols = 0,
  });

  /// Zero-based position in [OfficeDocumentHandle.parts].
  final int index;

  final PartKind kind;

  /// Size in part points at scale 1.0, after rotation. For sheets this is the
  /// used-area size, which can be very large; that is why rendering is tiled.
  final Size size;

  /// Display name, e.g. the sheet tab name. Null for pages.
  final String? name;

  /// Page label such as the PDF `/PageLabels` value ("iv", "A-3"). Null when
  /// the format has none; use `index + 1` then.
  final String? label;

  /// Bumped by the engine when the part's content changes after it was first
  /// published (for example a `PAGE`/`NUMPAGES` field settled). Tile requests
  /// carry it so stale tiles are never reused.
  final int revision;

  /// Height in part points of the band at the top of the part that stays
  /// pinned to the top of the viewport while the part is scrolled vertically
  /// (frozen rows of a sheet). 0 = nothing is pinned.
  ///
  /// The viewer only pins it while it is small enough to leave room to scroll:
  /// a band taller than 60% of the viewport is shown unpinned.
  final double stickyRows;

  /// Width in part points of the band at the left of the part that stays
  /// pinned to the left of the viewport while the part is scrolled
  /// horizontally (frozen columns of a sheet). 0 = nothing is pinned.
  final double stickyCols;

  @override
  bool operator ==(Object other) =>
      other is PartInfo &&
      other.index == index &&
      other.kind == kind &&
      other.size == size &&
      other.name == name &&
      other.label == label &&
      other.revision == revision &&
      other.stickyRows == stickyRows &&
      other.stickyCols == stickyCols;

  @override
  int get hashCode => Object.hash(
    index,
    kind,
    size,
    name,
    label,
    revision,
    stickyRows,
    stickyCols,
  );

  @override
  String toString() => 'PartInfo($index, ${kind.name}, $size)';
}

/// An update of the part list, published by engines that discover parts
/// progressively (a DOCX that is still being paginated).
final class PartsUpdate {
  const PartsUpdate({
    required this.parts,
    required this.isFinal,
    this.changed = const {},
  });

  /// The complete part list as of this update. Existing parts keep their
  /// index; parts are only appended or have their [PartInfo.revision] bumped.
  final List<PartInfo> parts;

  /// True when no further updates will follow.
  final bool isFinal;

  /// Indices of parts that are new or whose content changed.
  final Set<int> changed;
}
