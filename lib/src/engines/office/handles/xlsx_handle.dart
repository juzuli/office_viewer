import 'dart:collection';

import '../../../api/cancellation.dart';
import '../../../api/parts.dart';
import '../../../api/tiles.dart';
import '../../../format.dart';
import '../model/part_content.dart';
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
    required this.sheets,
    super.renderer,
    super.format = OfficeFormat.xlsx,
  }) : parts = [
         for (var i = 0; i < sheets.length; i++)
           PartInfo(
             index: i,
             kind: PartKind.sheet,
             size: sheets[i].size,
             name: sheets[i].sheet.name,
           ),
       ];

  final List<SheetContent> sheets;

  @override
  final List<PartInfo> parts;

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
      imageRefs: () =>
          DisplayListPainter.collectImages(painter.chartOps, region),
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
    for (final p in _painters.values) {
      p.dispose();
    }
    _painters.clear();
  }
}
