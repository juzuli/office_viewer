import 'dart:async';
import 'dart:collection';

import 'dart:ui' show Offset;

import '../../../api/cancellation.dart';
import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/parts.dart';
import '../../../api/tiles.dart';
import '../../../format.dart';
import '../extract/sheet_extractor.dart';
import '../extract/text_extractor.dart';
import '../model/part_content.dart';
import '../ooxml/xlsx/cell_ref.dart';
import '../ooxml/xlsx/xlsx_tile_painter.dart';
import '../paint/display_list_painter.dart';
import 'handle_base.dart';

/// An XLSX workbook: one part per visible sheet. A tile paints only the
/// visible cells of the sheet's [XlsxSheetIndex] through an
/// [XlsxTilePainter] (kept for the few most recent sheets).
class XlsxHandle extends OfficeSuiteHandle {
  XlsxHandle({
    required super.zip,
    required super.limits,
    required super.fonts,
    super.warnings,
    required List<SheetContent> sheets,
    super.renderer,
    super.format = OfficeFormat.xlsx,
  }) : sheets = List.of(sheets),
       parts = _partsOf(sheets, 0);

  /// The sheets; replaced element by element when headers are toggled.
  final List<SheetContent> sheets;

  @override
  List<PartInfo> parts;

  static List<PartInfo> _partsOf(List<SheetContent> sheets, int revision) => [
    for (var i = 0; i < sheets.length; i++)
      PartInfo(
        index: i,
        kind: PartKind.sheet,
        size: sheets[i].size,
        name: sheets[i].sheet.name,
        revision: revision,
        stickyRows: sheets[i].sheet.stickyRowsPt,
        stickyCols: sheets[i].sheet.stickyColsPt,
      ),
  ];

  final StreamController<PartsUpdate> _updates = StreamController.broadcast();
  bool _headers = false;
  int _revision = 0;

  @override
  Stream<PartsUpdate> get partsUpdates => _updates.stream;

  @override
  void setSheetHeaders(bool show) {
    if (show == _headers || isClosed) return;
    _headers = show;
    _revision++;
    for (var i = 0; i < sheets.length; i++) {
      sheets[i] = SheetContent(sheets[i].sheet.withHeaders(show));
      invalidateExtracted(i);
    }
    // The painters hold the old index.
    for (final p in _painters.values) {
      p.dispose();
    }
    _painters.clear();
    preparedParts.clear();
    parts = _partsOf(sheets, _revision);
    _updates.add(
      PartsUpdate(
        parts: parts,
        isFinal: true,
        changed: {for (var i = 0; i < parts.length; i++) i},
      ),
    );
  }

  @override
  Future<ExtractedPart?> extractPart(int index) async {
    final sheet = sheets[index].sheet;
    final base = await SheetExtractor.extract(index, sheet);
    final links = <RawLink>[];
    for (var k = 0; k < sheet.hyperlinks.length; k++) {
      final h = sheet.hyperlinks[k];
      final rect = SheetExtractor.rangeRect(
        sheet,
        h.minCol,
        h.minRow,
        h.maxCol,
        h.maxRow,
      );
      if (rect == null) continue;
      // The raw string is the hyperlink's index: [resolveLink] decodes it.
      links.add(RawLink([rect], '#xl:$k'));
    }
    return ExtractedPart(base.text, links);
  }

  @override
  LinkTarget? resolveLink(String raw, int index) {
    if (!raw.startsWith('#xl:')) return super.resolveLink(raw, index);
    final k = int.tryParse(raw.substring(4));
    final links = sheets[index].sheet.hyperlinks;
    if (k == null || k < 0 || k >= links.length) return null;
    final h = links[k];
    final target = h.target;
    if (target != null && target.isNotEmpty) {
      final uri = Uri.tryParse(target);
      return uri == null ? null : UriTarget(uri);
    }
    return _location(h.location, index);
  }

  /// `Sheet2!B3`, `'My Sheet'!A1:B2` or a bare `B3` (this sheet); anything
  /// else is a defined name the viewer cannot resolve.
  LinkTarget? _location(String? location, int from) {
    if (location == null || location.isEmpty) return null;
    var sheetName = '';
    var ref = location;
    final bang = location.lastIndexOf('!');
    if (bang >= 0) {
      sheetName = location.substring(0, bang);
      ref = location.substring(bang + 1);
      if (sheetName.length >= 2 &&
          sheetName.startsWith("'") &&
          sheetName.endsWith("'")) {
        sheetName = sheetName
            .substring(1, sheetName.length - 1)
            .replaceAll("''", "'");
      }
    }
    var index = from;
    if (sheetName.isNotEmpty) {
      index = sheets.indexWhere(
        (s) => s.sheet.name.toLowerCase() == sheetName.toLowerCase(),
      );
      if (index < 0) return null;
    }
    final range = CellRange.parseRef(ref.replaceAll(r'$', ''));
    if (range == null) {
      return sheetName.isEmpty ? NamedTarget(location) : PartTarget(index);
    }
    final rect = SheetExtractor.rangeRect(
      sheets[index].sheet,
      range.minCol,
      range.minRow,
      range.maxCol,
      range.maxRow,
    );
    return PartTarget(
      index,
      position: rect == null ? null : Offset(rect.left, rect.top),
    );
  }

  /// One entry per visible sheet.
  @override
  Future<List<OutlineNode>> loadOutline() async => [
    for (var i = 0; i < sheets.length; i++)
      OutlineNode(title: sheets[i].sheet.name, target: PartTarget(i)),
  ];

  static const int _livePainters = 4;
  final LinkedHashMap<int, XlsxTilePainter> _painters = LinkedHashMap();

  /// Sheet painters currently alive (tests: none exist until a tile is drawn).
  int get livePainterCount => _painters.length;

  /// The painter of sheet [index], created on first use (tests read
  /// `lastPaintedCells` and `cachedParagraphs`).
  XlsxTilePainter painterFor(int index) {
    var p = _painters.remove(index);
    p ??= XlsxTilePainter(sheets[index].sheet, fonts);
    _painters[index] = p;
    while (_painters.length > _livePainters) {
      final key = _painters.keys.first;
      _painters.remove(key)!.dispose();
    }
    return p;
  }

  @override
  Future<ImageTile> renderPart(TileRequest request, CancellationToken? cancel) {
    final painter = painterFor(request.partIndex);
    final region = request.region;
    return renderer.renderCustom(
      region: region,
      scale: request.scale,
      images: images,
      cancel: cancel,
      imageRefs: () => DisplayListPainter.collectImages(
        painter.chartOps,
        region.shift(Offset(-painter.index.headerW, -painter.index.headerH)),
      ),
      prepare: (cancelled) => painter.prepare(region, cancelled),
      paint: (canvas, leases) => painter.paint(canvas, region, leases),
      pin: painter.chartPart?.pin,
      unpin: painter.chartPart?.unpin,
    );
  }

  @override
  void trimMemory({bool aggressive = false}) {
    super.trimMemory(aggressive: aggressive);
    if (aggressive) {
      for (final p in _painters.values) {
        p.dispose();
      }
      _painters.clear();
    }
  }

  @override
  void disposeContent() {
    unawaited(_updates.close());
    for (final p in _painters.values) {
      p.dispose();
    }
    _painters.clear();
  }
}
