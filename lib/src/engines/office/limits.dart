import '../../errors.dart';

/// Hard caps for untrusted office packages (roadmap §5).
///
/// Every field is enforced; a breach throws [ResourceLimitError] with the
/// field name in `limit`, the observed value in `actual` and the cap in `max`
/// (see [limitBreach]). The two cache budgets ([imageCacheBytes],
/// [displayListCacheBytes]) bound memory instead of failing a document: they
/// evict (and degrade, for a single item larger than the whole budget). The
/// metafile limits ([maxMetafileRecords], [maxMetafileObjects],
/// [maxMetafileSaveDepth], [maxMetafilePolyPoints]) never fail a document
/// either: a picture that breaks one is drawn as a placeholder.
class ResourceLimits {
  const ResourceLimits({
    this.maxCompressedBytes = 100 * 1024 * 1024,
    this.maxUncompressedBytes = 500 * 1024 * 1024,
    this.maxCompressionRatio = 100,
    this.maxEntries = 20000,
    this.maxXmlDepth = 256,
    this.maxElementCount = 5000000,
    this.maxMergedRanges = 100000,
    this.maxSlideShapes = 5000,
    this.maxGroupNesting = 64,
    this.maxTableCells = 100000,
    this.maxSheetCells = 2000000,
    this.maxCfbEntries = 4096,
    this.maxMetafileRecords = 1000000,
    this.maxMetafileObjects = 65535,
    this.maxMetafileSaveDepth = 1024,
    this.maxMetafilePolyPoints = 1000000,
    this.imageCacheBytes = 64 * 1024 * 1024,
    this.displayListCacheBytes = 32 * 1024 * 1024,
  });

  /// Size of the package file itself.
  final int maxCompressedBytes;

  /// Sum of the declared uncompressed sizes of all zip entries.
  final int maxUncompressedBytes;

  /// Maximum `uncompressed / compressed` ratio, per entry and for the package.
  final int maxCompressionRatio;

  /// Number of zip entries.
  final int maxEntries;

  /// Element nesting depth of any XML part.
  final int maxXmlDepth;

  /// Number of elements in any one XML part.
  final int maxElementCount;

  /// Merged ranges on one worksheet.
  final int maxMergedRanges;

  /// Shapes on one slide (all nesting levels).
  final int maxSlideShapes;

  /// Group-shape nesting on one slide.
  final int maxGroupNesting;

  /// Table cells: per DOCX document and per XLSX worksheet.
  final int maxTableCells;

  /// Cells stored by a spreadsheet reader across **all** sheets of one
  /// workbook (legacy XLS today; CSV/TXT later). [maxTableCells] still caps a
  /// single sheet.
  final int maxSheetCells;

  /// Directory entries (streams and storages) in a Compound File Binary
  /// container.
  final int maxCfbEntries;

  /// Records read from one EMF / WMF picture.
  final int maxMetafileRecords;

  /// Object-table slots of one EMF / WMF picture (the declared table size
  /// and every object index).
  final int maxMetafileObjects;

  /// `SaveDC` nesting in one EMF / WMF picture.
  final int maxMetafileSaveDepth;

  /// Points in one poly record (polygon, polyline, Bezier, poly-polygon) of
  /// an EMF / WMF picture.
  final int maxMetafilePolyPoints;

  /// Decoded-image memory per open document (UI isolate).
  final int imageCacheBytes;

  /// Prepared (native Path/Paragraph) part memory per open document.
  final int displayListCacheBytes;

  static const ResourceLimits defaults = ResourceLimits();
}

/// The error for a breach of [limit] (a [ResourceLimits] field name).
ResourceLimitError limitBreach(
  String limit,
  num actual,
  num max, [
  String? what,
]) => ResourceLimitError(
  '${what ?? limit} exceeds the $limit limit ($actual > $max).',
  limit: limit,
  actual: actual,
  max: max,
);
