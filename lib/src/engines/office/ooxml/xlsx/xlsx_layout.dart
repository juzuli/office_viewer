import 'cell_ref.dart';
import 'xlsx_models.dart';
import 'xlsx_parser.dart';

class XlsxLayout {
  const XlsxLayout();

  /// Calibri 11 max digit width ≈ 7 px @ 96 dpi → points via 72/96.
  static const double maxDigitWidthPt = 7 * (72 / 96);
  static const double colPaddingPt = 5 * (72 / 96);

  /// Width of a default column in points.
  static double get defaultColPt =>
      excelColWidthToPoints(XlsxParser.defaultColWidth);

  static double excelColWidthToPoints(double charWidth) =>
      charWidth * maxDigitWidthPt + colPaddingPt;

  /// Minimum painted grid so fit-width does not blow up tiny convert/used
  /// ranges into a single-cell zoom (phone sheet should still look like a sheet).
  static const int minPaintCols = 10;
  static const int minPaintRows = 25;

  /// Bounding box of the cells and merges that are really present.
  static CellRange? _populatedExtent(XlsxSheet sheet) {
    CellRange? extent;
    for (final cell in sheet.cells.values) {
      extent = CellRange.grow(extent, cell.col, cell.row);
    }
    for (final m in sheet.merges) {
      extent = CellRange.grow(extent, m.minCol, m.minRow);
      extent = CellRange.grow(extent, m.maxCol, m.maxRow);
    }
    return extent;
  }

  static CellRange paintRangeFor(XlsxSheet sheet) {
    // `usedRange` may come from a bogus `<dimension>` (e.g. A1:XFD1048576):
    // never paint beyond what is actually populated.
    final populated = _populatedExtent(sheet);
    var range = populated ?? sheet.usedRange;
    final defaultColPt = excelColWidthToPoints(XlsxParser.defaultColWidth);
    const defaultRowPt = XlsxParser.defaultRowHeightPt;
    for (final chart in sheet.charts) {
      final colsSpanned = ((chart.colOffPt + chart.widthPt) / defaultColPt)
          .ceil()
          .clamp(1, 64);
      final rowsSpanned = ((chart.rowOffPt + chart.heightPt) / defaultRowPt)
          .ceil()
          .clamp(1, 128);
      range = CellRange.grow(range, chart.fromCol, chart.fromRow);
      range = CellRange.grow(
        range,
        chart.fromCol + colsSpanned - 1,
        chart.fromRow + rowsSpanned - 1,
      );
    }
    // Floor to a compact empty grid (Excel-like), then keep one spare margin.
    range = CellRange.grow(
      range,
      range.minCol + minPaintCols - 1,
      range.minRow + minPaintRows - 1,
    );
    range = CellRange.grow(range, range.maxCol + 1, range.maxRow + 1);
    return range;
  }
}
