import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../../api/text.dart';
import '../ooxml/xlsx/xlsx_sheet_index.dart';
import '../paint/ui_scheduler.dart';
import 'text_extractor.dart';

/// Text and links of a worksheet, straight from its [XlsxSheetIndex]: one
/// fragment per non-empty cell (**every** cell, not only the painted ones),
/// cells of a row joined by a tab and rows by a newline.
abstract final class SheetExtractor {
  /// Cells with at most this many characters get a per-character box (the
  /// whole cell), so any hit inside highlights the cell.
  static const int _boxedLength = 256;

  static Future<ExtractedPart> extract(
    int partIndex,
    XlsxSheetIndex sheet, {
    bool Function()? cancelled,
  }) async {
    final text = StringBuffer();
    final fragments = <TextFragment>[];
    var paragraph = 0;
    final sw = Stopwatch()..start();
    var wroteRow = false;
    for (var ri = 0; ri < sheet.rowIds.length; ri++) {
      if (cancelled?.call() ?? false) break;
      final row = sheet.rowIds[ri];
      final height = sheet.rowHeight(row);
      var wroteCell = false;
      for (var k = sheet.rowStart[ri]; k < sheet.rowStart[ri + 1]; k++) {
        final t = sheet.texts[k];
        if (t.isEmpty) continue;
        if ((sheet.flags[k] & CellFlag.covered) != 0) continue;
        final col = sheet.cellCols[k];
        var w = sheet.colWidth(col);
        var h = height;
        final merge = sheet.mergeAnchors[XlsxSheetIndex.anchorKey(col, row)];
        if (merge != null) {
          w =
              sheet.colLeft(sheet.mergeMaxCol[merge] + 1) -
              sheet.colLeft(sheet.mergeMinCol[merge]);
          h =
              sheet.rowTop(sheet.mergeMaxRow[merge] + 1) -
              sheet.rowTop(sheet.mergeMinRow[merge]);
        }
        if (w <= 0 || h <= 0) continue;
        if (!wroteCell) {
          if (wroteRow) text.write('\n');
          wroteRow = true;
          wroteCell = true;
          paragraph = row;
        } else {
          text.write('\t');
        }
        final rect = ui.Rect.fromLTWH(
          sheet.colLeft(col),
          sheet.rowTop(row),
          w,
          h,
        );
        final start = text.length;
        text.write(t);
        Float32List? boxes;
        if (t.length <= _boxedLength) {
          boxes = Float32List(t.length * 4);
          for (var i = 0; i < t.length; i++) {
            boxes[i * 4] = rect.left;
            boxes[i * 4 + 1] = rect.top;
            boxes[i * 4 + 2] = rect.right;
            boxes[i * 4 + 3] = rect.bottom;
          }
        }
        fragments.add(
          TextFragment(
            start: start,
            end: text.length,
            bounds: rect,
            charBoxes: boxes,
            paragraph: paragraph,
          ),
        );
      }
      await UiScheduler.yieldIfNeeded(sw);
    }
    return ExtractedPart(
      PartText(
        partIndex: partIndex,
        text: text.toString(),
        fragments: fragments,
      ),
      const [],
    );
  }

  /// The rectangle (sheet points) of the cell range, clipped to the painted
  /// grid, or null when it lies outside it.
  static ui.Rect? rangeRect(
    XlsxSheetIndex sheet,
    int minCol,
    int minRow,
    int maxCol,
    int maxRow,
  ) {
    final c0 = minCol < sheet.originCol ? sheet.originCol : minCol;
    final r0 = minRow < sheet.originRow ? sheet.originRow : minRow;
    final c1 = maxCol > sheet.lastCol ? sheet.lastCol : maxCol;
    final r1 = maxRow > sheet.lastRow ? sheet.lastRow : maxRow;
    if (c1 < c0 || r1 < r0) return null;
    final rect = ui.Rect.fromLTRB(
      sheet.colLeft(c0),
      sheet.rowTop(r0),
      sheet.colLeft(c1 + 1),
      sheet.rowTop(r1 + 1),
    );
    return rect.isEmpty ? null : rect;
  }
}
