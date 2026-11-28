import 'dart:async';

import '../support/default_search.dart';
import 'cancellation.dart';
import '../format.dart';
import 'links.dart';
import 'outline.dart';
import 'parts.dart';
import 'search.dart';
import 'text.dart';
import 'tiles.dart';

/// Optional features a handle may offer. The controller checks capabilities,
/// never concrete types.
enum OfficeCapability {
  /// [OfficeDocumentHandle.loadText] returns text (and so search works).
  text,

  /// [OfficeDocumentHandle.loadLinks] can return links.
  links,

  /// [OfficeDocumentHandle.loadOutline] can return an outline.
  outline,

  /// [OfficeDocumentHandle.partsUpdates] publishes parts progressively.
  progressiveParts,

  /// `renderTile`/`loadText` honour their [CancellationToken].
  cancellation,

  /// `renderTile` honours [TileRequest.priority].
  renderPriority,
}

/// An opened document.
///
/// Extend this class (do not implement it) so that members added in later
/// 0.1.x releases get defaults. Host tests may `implements` it when they must.
///
/// Several handles can be open at once (tabs, thumbnails); a handle must not
/// assume it is the only one. The controller closes a replaced handle in the
/// background, so [close] may run while a newer handle is already in use.
abstract class OfficeDocumentHandle {
  /// The format this handle actually holds (may differ from the extension).
  OfficeFormat get format;

  /// Optional features of this handle.
  Set<OfficeCapability> get capabilities => const {};

  /// The parts known so far. For progressive documents this grows; read
  /// [partsUpdates] to follow it.
  List<PartInfo> get parts;

  /// False while more parts may still be discovered.
  bool get partsFinal => true;

  /// A best-effort total, while [partsFinal] is false.
  int? get estimatedPartCount => null;

  /// Updates of [parts]. Single-subscription engines should use a broadcast
  /// stream so late listeners do not miss the final update.
  Stream<PartsUpdate> get partsUpdates => const Stream.empty();

  /// How many `renderTile` calls the caller may have in flight.
  int get maxConcurrentRenders => 2;

  /// Renders one tile. The caller owns (and disposes) the result.
  ///
  /// Throws [OperationCancelledException] when [cancel] fires first.
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  });

  /// The text of part [part], or null when this handle has no text.
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async =>
      null;

  /// Streams hits for [query] starting at [startPart] and wrapping around.
  ///
  /// The default searches [loadText] with the shared `TextMatcher`.
  Stream<SearchHit> search(
    SearchQuery query, {
    int startPart = 0,
    CancellationToken? cancel,
  }) => defaultSearch(this, query, startPart: startPart, cancel: cancel);

  /// False when the document forbids copying its text (a PDF with the
  /// no-copy permission). Text is still extracted, so search and highlighting
  /// work; the viewer's copy action honours this flag.
  bool get canCopyText => true;

  /// The links of part [part].
  Future<List<PartLink>> loadLinks(int part) async => const [];

  /// The document outline (table of contents).
  Future<List<OutlineNode>> loadOutline() async => const [];

  /// Resolves a named destination or bookmark to a position, or null when
  /// unknown.
  Future<PartTarget?> resolveNamedTarget(String name) async => null;

  /// Shows or hides the row and column headers (A, B, ... / 1, 2, ...) of
  /// sheet parts. A handle that shows them grows the sheet parts by the header
  /// bands, pins the bands through [PartInfo.stickyRows] / [PartInfo.stickyCols]
  /// and publishes the new parts through [partsUpdates]. The default ignores
  /// the request (documents without sheets).
  void setSheetHeaders(bool show) {}

  /// Drops caches. Called on memory pressure; [aggressive] on app pause.
  void trimMemory({bool aggressive = false}) {}

  /// True once [close] was called.
  bool get isClosed;

  /// Releases every resource: ui objects, native handles, temp files.
  /// Idempotent. Renders still in flight may fail or return benign tiles.
  Future<void> close();
}
