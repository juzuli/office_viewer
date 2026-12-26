import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color, Rect, Size, TextAlign;

import '../../../../viewer_limits.dart' show clampSheetExtent;
import '../../fonts/font_families.dart';
import '../../model/display_list.dart';
import '../../model/path_data.dart';
import '../../model/text_block.dart';
import '../drawing/charts/chart_model.dart';
import '../theme/theme.dart';
import 'number_format.dart';
import 'xlsx_chart_resolver.dart';
import 'xlsx_conditional.dart';
import 'xlsx_layout.dart';
import 'xlsx_models.dart';
import 'xlsx_parser.dart';
import 'xlsx_styles.dart';

/// One axis (columns or rows) with O(log n) offsets: a default size plus a
/// sorted sparse list of custom sizes (zero for hidden lines).
///
/// Memory is proportional to the number of customised lines, not to the sheet
/// extent, so a million-row sheet costs nothing until rows are customised.
class XlsxAxis {
  XlsxAxis._(this.defaultSize, this._idx, this._size, this._deltaBefore);

  /// [custom] maps a 0-based line index to its size in points (0 = hidden).
  factory XlsxAxis(double defaultSize, Map<int, double> custom) {
    final keys = custom.keys.toList()..sort();
    final idx = Int32List.fromList(keys);
    final size = Float64List(keys.length);
    final delta = Float64List(keys.length + 1);
    var acc = 0.0;
    for (var i = 0; i < keys.length; i++) {
      size[i] = custom[keys[i]]!;
      delta[i] = acc;
      acc += size[i] - defaultSize;
    }
    delta[keys.length] = acc;
    return XlsxAxis._(defaultSize, idx, size, delta);
  }

  final double defaultSize;
  final Int32List _idx;
  final Float64List _size;

  /// `_deltaBefore[k]`: sum over custom entries `< k` of (size - default).
  final Float64List _deltaBefore;

  /// Number of customised lines.
  int get customCount => _idx.length;

  int _lowerBound(int line) {
    var lo = 0, hi = _idx.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_idx[mid] < line) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Size of line [i] in points.
  double size(int i) {
    final k = _lowerBound(i);
    if (k < _idx.length && _idx[k] == i) return _size[k];
    return defaultSize;
  }

  /// Offset of the start of line [i] from line 0, in points.
  double offset(int i) {
    if (i <= 0) return i * defaultSize;
    return i * defaultSize + _deltaBefore[_lowerBound(i)];
  }

  /// The line containing position [pos] (clamped at 0); lines of zero size
  /// are never returned.
  int lineAt(double pos, {int maxLine = 1 << 30}) {
    if (pos <= 0) return 0;
    var lo = 0, hi = maxLine;
    while (lo < hi) {
      final mid = lo + ((hi - lo + 1) >> 1);
      if (offset(mid) <= pos) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }
}

/// A style resolved for painting; plain sendable data.
class CellStyleSpec {
  const CellStyleSpec({
    required this.fontFamily,
    required this.fontSizePt,
    required this.bold,
    required this.italic,
    required this.underline,
    required this.strike,
    required this.color,
    required this.fill,
    required this.borderTop,
    required this.borderRight,
    required this.borderBottom,
    required this.borderLeft,
    required this.hAlign,
    required this.vAlign,
    required this.wrap,
    this.rotation = 0,
    this.stacked = false,
    this.indent = 0,
    this.shrink = false,
    this.borderStyles = const (
      XlsxBorderStyle.none,
      XlsxBorderStyle.none,
      XlsxBorderStyle.none,
      XlsxBorderStyle.none,
    ),
    this.pattern,
    this.patternColor,
  });

  final String fontFamily;
  final double fontSizePt;
  final bool bold, italic, underline, strike;
  final Color color;
  final Color? fill;

  /// `(widthPt, color)`; width 0 = no border.
  final (double, Color) borderTop, borderRight, borderBottom, borderLeft;
  final XlsxHorizontalAlign hAlign;
  final XlsxVerticalAlign vAlign;
  final bool wrap;

  /// Degrees counter-clockwise (-90..90); [stacked] stacks the letters.
  final int rotation;
  final bool stacked;

  /// Indent levels of left/right aligned text.
  final int indent;

  /// Shrink the text to the cell width.
  final bool shrink;

  /// `(top, right, bottom, left)` line styles; the widths are in the tuples
  /// above.
  final (XlsxBorderStyle, XlsxBorderStyle, XlsxBorderStyle, XlsxBorderStyle)
  borderStyles;

  /// A hatch pattern (`darkHorizontal`, `lightGrid`...) drawn over [fill] in
  /// [patternColor]; null for plain and grey-blended fills.
  final String? pattern;
  final Color? patternColor;

  bool get rotated => rotation != 0 || stacked;

  /// This style with a conditional format's changes applied.
  CellStyleSpec withEffect(CfEffect e) => CellStyleSpec(
    fontFamily: fontFamily,
    fontSizePt: fontSizePt,
    bold: e.bold ?? bold,
    italic: e.italic ?? italic,
    underline: e.underline ?? underline,
    strike: e.strike ?? strike,
    color: e.fontColor ?? color,
    fill: e.fill ?? fill,
    borderTop: borderTop,
    borderRight: borderRight,
    borderBottom: borderBottom,
    borderLeft: borderLeft,
    hAlign: hAlign,
    vAlign: vAlign,
    wrap: wrap,
    rotation: rotation,
    stacked: stacked,
    indent: indent,
    shrink: shrink,
    borderStyles: borderStyles,
    // A conditional fill replaces a pattern.
    pattern: e.fill != null ? null : pattern,
    patternColor: e.fill != null ? null : patternColor,
  );
}

/// A chart placed on the sheet, in sheet points.
class SheetChart {
  const SheetChart(this.bounds, this.model);
  final Rect bounds;
  final ChartModel model;
}

/// Cell flag bits.
abstract final class CellFlag {
  /// A number or date: general alignment is right.
  static const int numeric = 1;

  /// A boolean or error: general alignment is centre.
  static const int centered = 2;

  /// Inside a merge but not its anchor: not drawn on its own.
  static const int covered = 4;
}

/// A sheet prepared for tile painting: sendable data, built once in the worker.
///
/// * cells are **row-sorted** in parallel arrays (`rowIds`/`rowStart` index
///   them; columns ascend within a row) so a region is found by binary search;
/// * hidden rows and columns are applied (zero size);
/// * display strings are formatted here (number formats), not at paint time;
/// * column/row offsets are O(log n) through [XlsxAxis].
///
/// The grid starts at ([originCol], [originRow]) (the first populated cell),
/// like the previous painter, so a sheet whose data starts far from A1 is not
/// mostly empty.
class XlsxSheetIndex {
  XlsxSheetIndex({
    required this.index,
    required this.name,
    required this.cols,
    required this.rows,
    required this.originCol,
    required this.originRow,
    required this.lastCol,
    required this.lastRow,
    required this.rowIds,
    required this.rowStart,
    required this.cellCols,
    required this.texts,
    required this.styleIds,
    required this.flags,
    required this.colorHints,
    required this.styles,
    required this.mergeMinCol,
    required this.mergeMinRow,
    required this.mergeMaxCol,
    required this.mergeMaxRow,
    required this.mergeAnchors,
    required this.charts,
    this.showGridLines = true,
    this.hyperlinks = const [],
    this.frozenRows = 0,
    this.frozenCols = 0,
    this.cfBars = const {},
    this.cfIcons = const {},
    this.cfHidden = const {},
    this.drawingOps = const [],
    this.headerW = 0,
    this.headerH = 0,
  });

  final int index;
  final String name;
  final XlsxAxis cols;
  final XlsxAxis rows;
  final int originCol;
  final int originRow;

  /// Last painted column/row (inclusive).
  final int lastCol;
  final int lastRow;

  /// Populated rows ascending; `rowStart[i]..rowStart[i+1]` index the cells of
  /// row `rowIds[i]`.
  final Int32List rowIds;
  final Int32List rowStart;
  final Int32List cellCols;
  final List<String> texts;
  final Int32List styleIds;
  final Uint8List flags;

  /// Cell array index -> ARGB text colour hint from the number format.
  final Map<int, int> colorHints;
  final List<CellStyleSpec> styles;
  final Int32List mergeMinCol, mergeMinRow, mergeMaxCol, mergeMaxRow;

  /// `(row << 15) | col` of a merge anchor -> merge number.
  final Map<int, int> mergeAnchors;

  /// The key of a cell in [mergeAnchors].
  static int anchorKey(int col, int row) => (row << 15) | col;
  final List<SheetChart> charts;

  /// Whether the painter draws the computed gridlines.
  final bool showGridLines;

  /// Cell hyperlinks (URL or in-workbook location), for the link layer.
  final List<XlsxHyperlink> hyperlinks;

  /// Conditional-format data bars and icons by cell array index, and the cells
  /// whose text a rule hides (`showValue="0"`).
  final Map<int, CfBar> cfBars;
  final Map<int, CfIcon> cfIcons;
  final Set<int> cfHidden;

  /// Pictures and text shapes as display ops in sheet points, painted under
  /// the charts.
  final List<DisplayOp> drawingOps;

  /// Width of the row-header band and height of the column-header band
  /// (`OfficeViewOptions.sheetHeaders`); 0 when headers are off. The bands sit
  /// at the top and left of the part, so every coordinate of the index (cell
  /// rects, text, links, size) already includes them.
  final double headerW;
  final double headerH;

  /// Height of the column headers.
  static const double headerHeight = 16;

  /// Width of the row headers for a sheet whose last row is [lastRow].
  static double headerWidthFor(int lastRow) =>
      math.max(24.0, 8 + '${lastRow + 1}'.length * 6.2);

  /// The same sheet with the header bands on or off.
  XlsxSheetIndex withHeaders(bool on) {
    final w = on ? headerWidthFor(lastRow) : 0.0;
    final h = on ? headerHeight : 0.0;
    if (w == headerW && h == headerH) return this;
    return XlsxSheetIndex(
      index: index,
      name: name,
      cols: cols,
      rows: rows,
      originCol: originCol,
      originRow: originRow,
      lastCol: lastCol,
      lastRow: lastRow,
      rowIds: rowIds,
      rowStart: rowStart,
      cellCols: cellCols,
      texts: texts,
      styleIds: styleIds,
      flags: flags,
      colorHints: colorHints,
      styles: styles,
      mergeMinCol: mergeMinCol,
      mergeMinRow: mergeMinRow,
      mergeMaxCol: mergeMaxCol,
      mergeMaxRow: mergeMaxRow,
      mergeAnchors: mergeAnchors,
      charts: charts,
      showGridLines: showGridLines,
      hyperlinks: hyperlinks,
      frozenRows: frozenRows,
      frozenCols: frozenCols,
      cfBars: cfBars,
      cfIcons: cfIcons,
      cfHidden: cfHidden,
      drawingOps: drawingOps,
      headerW: w,
      headerH: h,
    );
  }

  /// Rows / columns frozen at the top / left (0 = none).
  final int frozenRows;
  final int frozenCols;

  /// Height of the pinned top band in sheet points: the column headers plus
  /// the frozen rows (0 when there are neither).
  double get stickyRowsPt => math.max(
    headerH,
    frozenRows > originRow
        ? math.min(rowTop(math.min(frozenRows, lastRow + 1)), size.height)
        : 0,
  );

  /// Width of the pinned left band in sheet points: the row headers plus the
  /// frozen columns.
  double get stickyColsPt => math.max(
    headerW,
    frozenCols > originCol
        ? math.min(colLeft(math.min(frozenCols, lastCol + 1)), size.width)
        : 0,
  );

  int get cellCount => cellCols.length;
  int get mergeCount => mergeMinCol.length;

  /// Left edge of column [c] in sheet points (origin at the first populated
  /// column).
  double colLeft(int c) => cols.offset(c) - cols.offset(originCol) + headerW;
  double colWidth(int c) => cols.size(c);
  double rowTop(int r) => rows.offset(r) - rows.offset(originRow) + headerH;
  double rowHeight(int r) => rows.size(r);

  /// Sheet extent in points (clamped).
  Size get size =>
      clampSheetExtent(Size(colLeft(lastCol + 1), rowTop(lastRow + 1)));

  /// The column containing x (points), clamped to the painted grid.
  int colAt(double x) =>
      math.min(cols.lineAt(x - headerW + cols.offset(originCol)), lastCol + 1);
  int rowAt(double y) =>
      math.min(rows.lineAt(y - headerH + rows.offset(originRow)), lastRow + 1);

  /// Index into the row arrays of the first populated row `>= row` (may be
  /// `rowIds.length`).
  int firstRowIndex(int row) {
    var lo = 0, hi = rowIds.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (rowIds[mid] < row) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Cell array index of (col,row), or -1.
  int cellAt(int col, int row) {
    final ri = firstRowIndex(row);
    if (ri >= rowIds.length || rowIds[ri] != row) return -1;
    var lo = rowStart[ri], hi = rowStart[ri + 1];
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (cellCols[mid] < col) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < rowStart[ri + 1] && cellCols[lo] == col ? lo : -1;
  }

  /// First cell array index in row-array slot [ri] with column `>= col`.
  int firstCellInRow(int ri, int col) {
    var lo = rowStart[ri], hi = rowStart[ri + 1];
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (cellCols[mid] < col) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Rough bytes held, for diagnostics.
  int get estimatedBytes {
    var n = cellCols.lengthInBytes * 3 + rowIds.lengthInBytes * 2;
    for (final t in texts) {
      n += 24 + t.length * 2;
    }
    return n;
  }

  /// Builds the index of [sheet]. Runs in the worker.
  static XlsxSheetIndex build(XlsxSheet sheet, XlsxWorkbook wb) {
    final range = XlsxLayout.paintRangeFor(sheet);
    final defaultColPt = XlsxLayout.defaultColPt;

    // Axes.
    final colCustom = <int, double>{};
    for (final cw in sheet.columnWidths) {
      // Bound the span: `<col min=1 max=16384>` is common and must stay cheap.
      final hi = math.min(cw.maxCol, range.maxCol + 1);
      final lo = math.max(0, cw.minCol);
      final size = cw.hidden ? 0.0 : XlsxLayout.excelColWidthToPoints(cw.width);
      if (size == defaultColPt) continue;
      for (var c = lo; c <= hi; c++) {
        colCustom[c] = size;
      }
    }
    final rowCustom = <int, double>{};
    final explicitRows = <int>{};
    for (final rh in sheet.rowHeights) {
      explicitRows.add(rh.row);
      final size = rh.hidden ? 0.0 : rh.heightPt;
      if (size == XlsxParser.defaultRowHeightPt) continue;
      rowCustom[rh.row] = size;
    }
    final cols = XlsxAxis(defaultColPt, colCustom);

    // Styles actually used, resolved once.
    final styleSlot = <int?, int>{};
    final styles = <CellStyleSpec>[];
    int styleFor(int? xfIndex) => styleSlot.putIfAbsent(xfIndex, () {
      styles.add(_resolveStyle(wb.styles, xfIndex));
      return styles.length - 1;
    });

    // Cells row-sorted.
    final sorted = sheet.cells.values.toList()
      ..sort((a, b) => a.row != b.row ? a.row - b.row : a.col - b.col);
    final rowIds = <int>[];
    final rowStart = <int>[];
    final cellCols = Int32List(sorted.length);
    final texts = List<String>.filled(sorted.length, '');
    final styleIds = Int32List(sorted.length);
    final flags = Uint8List(sorted.length);
    final colorHints = <int, int>{};
    var lastRow = -1;
    for (var i = 0; i < sorted.length; i++) {
      final cell = sorted[i];
      if (cell.row != lastRow) {
        rowIds.add(cell.row);
        rowStart.add(i);
        lastRow = cell.row;
      }
      cellCols[i] = cell.col;
      styleIds[i] = styleFor(cell.styleIndex);
      final shown = _display(cell, wb);
      texts[i] = shown.text.text;
      flags[i] = shown.flags;
      final hint = shown.text.colorHint;
      if (hint != null) colorHints[i] = hint.toARGB32();
    }
    rowStart.add(sorted.length);

    // Rows without a stored height grow to fit wrapped text (Excel autofits
    // them on load). Merged cells never autofit.
    final mergeAnchorCells = <int>{
      for (final m in sheet.merges) anchorKey(m.minCol, m.minRow),
    };
    for (var i = 0; i < sorted.length; i++) {
      final cell = sorted[i];
      if (explicitRows.contains(cell.row)) continue;
      final st = styles[styleIds[i]];
      if (!st.wrap || st.rotated || texts[i].isEmpty) continue;
      if (mergeAnchorCells.contains(anchorKey(cell.col, cell.row))) continue;
      final w = cols.size(cell.col) - 4;
      if (w <= 0) continue;
      final h = estimateWrappedHeight(texts[i], st, w);
      if (h > (rowCustom[cell.row] ?? XlsxParser.defaultRowHeightPt)) {
        rowCustom[cell.row] = h;
      }
    }
    final rows = XlsxAxis(XlsxParser.defaultRowHeightPt, rowCustom);

    // Conditional formats: derived styles, data bars and icons.
    final cfBars = <int, CfBar>{};
    final cfIcons = <int, CfIcon>{};
    final cfHidden = <int>{};
    if (sheet.conditionalFormats.isNotEmpty) {
      final engine = CfEngine(
        formats: sheet.conditionalFormats,
        dxfs: wb.styles.dxfs,
        valueAt: (c, r) => _cfValue(sheet.cells[sheet.cellKey(c, r)], wb),
        storedCells: [for (final cell in sorted) (cell.col, cell.row)],
      );
      final effects = engine.run();
      final derived = <String, int>{};
      for (var i = 0; i < sorted.length; i++) {
        final e = effects[CfEngine.key(sorted[i].col, sorted[i].row)];
        if (e == null) continue;
        if (e.changesStyle) {
          final k =
              '${styleIds[i]}|${e.fontColor?.toARGB32()}|${e.bold}|${e.italic}|'
              '${e.strike}|${e.underline}|${e.fill?.toARGB32()}';
          styleIds[i] = derived.putIfAbsent(k, () {
            styles.add(styles[styleIds[i]].withEffect(e));
            return styles.length - 1;
          });
        }
        if (e.bar != null) cfBars[i] = e.bar!;
        if (e.icon != null) cfIcons[i] = e.icon!;
        if (e.hideText) cfHidden.add(i);
      }
    }

    // Merges, and the covered flag for stored cells inside them.
    final mMinC = Int32List(sheet.merges.length);
    final mMinR = Int32List(sheet.merges.length);
    final mMaxC = Int32List(sheet.merges.length);
    final mMaxR = Int32List(sheet.merges.length);
    final anchors = <int, int>{};
    final idx = XlsxSheetIndex(
      index: sheet.index,
      name: sheet.name,
      cols: cols,
      rows: rows,
      originCol: range.minCol,
      originRow: range.minRow,
      lastCol: range.maxCol,
      lastRow: range.maxRow,
      rowIds: Int32List.fromList(rowIds),
      rowStart: Int32List.fromList(rowStart),
      cellCols: cellCols,
      texts: texts,
      styleIds: styleIds,
      flags: flags,
      colorHints: colorHints,
      styles: styles,
      mergeMinCol: mMinC,
      mergeMinRow: mMinR,
      mergeMaxCol: mMaxC,
      mergeMaxRow: mMaxR,
      mergeAnchors: anchors,
      charts: const [],
      showGridLines: sheet.showGridLines,
      hyperlinks: sheet.hyperlinks,
      frozenRows: sheet.frozenRows,
      frozenCols: sheet.frozenCols,
      cfBars: cfBars,
      cfIcons: cfIcons,
      cfHidden: cfHidden,
    );
    for (var m = 0; m < sheet.merges.length; m++) {
      final mr = sheet.merges[m];
      mMinC[m] = mr.minCol;
      mMinR[m] = mr.minRow;
      mMaxC[m] = mr.maxCol;
      mMaxR[m] = mr.maxRow;
      anchors[anchorKey(mr.minCol, mr.minRow)] = m;
      var ri = idx.firstRowIndex(mr.minRow);
      while (ri < rowIds.length && rowIds[ri] <= mr.maxRow) {
        final end = idx.rowStart[ri + 1];
        var k = idx.firstCellInRow(ri, mr.minCol);
        while (k < end && cellCols[k] <= mr.maxCol) {
          if (!(rowIds[ri] == mr.minRow && cellCols[k] == mr.minCol)) {
            flags[k] |= CellFlag.covered;
          }
          k++;
        }
        ri++;
      }
    }

    // Charts: parsed once here, placed in sheet points.
    final charts = <SheetChart>[];
    if (sheet.charts.isNotEmpty) {
      final resolver = XlsxChartRangeResolver(wb);
      final themeXml = wb.themeXml;
      final theme = themeXml == null ? null : ThemeColorScheme.parse(themeXml);
      for (final c in sheet.charts) {
        final anchor = XlsxAnchor(
          fromCol: c.fromCol,
          fromRow: c.fromRow,
          colOffPt: c.colOffPt,
          rowOffPt: c.rowOffPt,
          toCol: c.toCol,
          toRow: c.toRow,
          toColOffPt: c.toColOffPt,
          toRowOffPt: c.toRowOffPt,
          widthPt: c.widthPt,
          heightPt: c.heightPt,
        );
        charts.add(
          SheetChart(
            idx._anchorRect(anchor),
            ChartModel.parse(c.chartXml, rangeResolver: resolver, theme: theme),
          ),
        );
      }
    }

    // Pictures and text shapes.
    final drawingOps = <DisplayOp>[];
    for (final p in sheet.pictures) {
      final r = idx._anchorRect(p.anchor);
      if (r.width <= 0 || r.height <= 0) continue;
      final crop = p.crop;
      drawingOps.add(
        ImageOp(
          image: ImageRef(p.imagePath),
          dst: r,
          srcCrop: crop == null
              ? null
              : Rect.fromLTRB(crop.$1, crop.$2, 1 - crop.$3, 1 - crop.$4),
        ),
      );
    }
    for (final sh in sheet.shapes) {
      final r = idx._anchorRect(sh.anchor);
      if (r.width <= 0 || r.height <= 0) continue;
      final path = switch (sh.geometry) {
        'ellipse' => PathData.oval(r),
        'roundRect' => PathData.roundRect(r, math.min(r.width, r.height) / 6),
        _ => PathData.rect(r),
      };
      if (sh.fill != null || sh.line != null) {
        drawingOps.add(
          PathOp.of(
            path,
            PaintSpec(
              fill: sh.fill,
              stroke: sh.line,
              strokeWidth: sh.lineWidthPt,
            ),
          ),
        );
      }
      if (sh.text.isNotEmpty) {
        drawingOps.add(
          TextOp(
            TextBlock.simple(
              sh.text,
              sizePt: sh.fontSizePt,
              bold: sh.bold,
              color: sh.textColor ?? const Color(0xFF000000),
              align: switch (sh.align) {
                'ctr' => TextAlign.center,
                'r' => TextAlign.right,
                _ => TextAlign.left,
              },
              vAlign: switch (sh.vAlign) {
                'ctr' => TextVAlign.middle,
                'b' => TextVAlign.bottom,
                _ => TextVAlign.top,
              },
              spill: sh.clipText ? TextSpill.none : TextSpill.anchored,
              clip: sh.clipText,
            ),
            r.deflate(3),
          ),
        );
      }
    }
    return XlsxSheetIndex(
      index: idx.index,
      name: idx.name,
      cols: cols,
      rows: rows,
      originCol: idx.originCol,
      originRow: idx.originRow,
      lastCol: idx.lastCol,
      lastRow: idx.lastRow,
      rowIds: idx.rowIds,
      rowStart: idx.rowStart,
      cellCols: cellCols,
      texts: texts,
      styleIds: styleIds,
      flags: flags,
      colorHints: colorHints,
      styles: styles,
      mergeMinCol: mMinC,
      mergeMinRow: mMinR,
      mergeMaxCol: mMaxC,
      mergeMaxRow: mMaxR,
      mergeAnchors: anchors,
      charts: charts,
      showGridLines: sheet.showGridLines,
      hyperlinks: sheet.hyperlinks,
      frozenRows: sheet.frozenRows,
      frozenCols: sheet.frozenCols,
      cfBars: cfBars,
      cfIcons: cfIcons,
      cfHidden: cfHidden,
      drawingOps: drawingOps,
    );
  }

  /// The rectangle of an [anchor] in sheet points, from the real column
  /// widths and row heights.
  Rect _anchorRect(XlsxAnchor a) {
    if (a.absolute) {
      return Rect.fromLTWH(
        colLeft(0) + a.colOffPt,
        rowTop(0) + a.rowOffPt,
        a.widthPt,
        a.heightPt,
      );
    }
    final x =
        colLeft(a.fromCol) + a.colOffPt + a.fromColFrac * colWidth(a.fromCol);
    final y =
        rowTop(a.fromRow) + a.rowOffPt + a.fromRowFrac * rowHeight(a.fromRow);
    final toCol = a.toCol, toRow = a.toRow;
    if (toCol != null && toRow != null) {
      return Rect.fromLTRB(
        x,
        y,
        math.max(
          x,
          colLeft(toCol) + a.toColOffPt + a.toColFrac * colWidth(toCol),
        ),
        math.max(
          y,
          rowTop(toRow) + a.toRowOffPt + a.toRowFrac * rowHeight(toRow),
        ),
      );
    }
    return Rect.fromLTWH(x, y, a.widthPt, a.heightPt);
  }

  static CellStyleSpec _resolveStyle(XlsxStylesheet styles, int? xfIndex) {
    final xf = styles.xf(xfIndex);
    final font = xf.font(styles);
    final fill = xf.fill(styles);
    final border = xf.border(styles);
    (double, Color) side(XlsxBorderSide s) => (_borderWidth(s.style), s.color);
    final fillSpec = _fillSpec(fill);
    return CellStyleSpec(
      fontFamily: BundledFonts.resolve(font.name),
      fontSizePt: font.sizePt,
      bold: font.bold,
      italic: font.italic,
      underline: font.underline,
      strike: font.strike,
      color: font.color,
      fill: fillSpec.fill,
      pattern: fillSpec.pattern,
      patternColor: fillSpec.color,
      borderTop: side(border.top),
      borderRight: side(border.right),
      borderBottom: side(border.bottom),
      borderLeft: side(border.left),
      borderStyles: (
        border.top.style,
        border.right.style,
        border.bottom.style,
        border.left.style,
      ),
      hAlign: xf.hAlign,
      vAlign: xf.vAlign,
      wrap: xf.wrapText,
      rotation: xf.rotationDegrees,
      stacked: xf.stacked,
      indent: xf.indent,
      shrink: xf.shrinkToFit,
    );
  }

  /// The grey patterns as the share of the foreground colour in the mix.
  static const Map<String, double> _greyCoverage = {
    'gray0625': 0.0625,
    'gray125': 0.125,
    'lightGray': 0.25,
    'mediumGray': 0.5,
    'darkGray': 0.75,
  };

  static ({Color? fill, String? pattern, Color? color}) _fillSpec(
    XlsxFill fill,
  ) {
    final p = fill.pattern;
    if (p == null || p == 'none' || p == 'solid') {
      return (fill: _fillColor(fill), pattern: null, color: null);
    }
    const white = Color(0xFFFFFFFF);
    final fg = fill.fgColor ?? const Color(0xFF000000);
    final bg = fill.bgColor ?? white;
    final cover = _greyCoverage[p];
    if (cover != null) {
      final mixed = Color.lerp(bg, fg, cover)!;
      return (
        fill: mixed == white ? null : mixed.withAlpha(0xFF),
        pattern: null,
        color: null,
      );
    }
    return (fill: bg == white ? null : bg, pattern: p, color: fg);
  }

  static Color? _fillColor(XlsxFill fill) {
    if (!fill.isSolid) return null;
    final fg = fill.fgColor;
    if (fg != null && fg.a > 0 && fg != const Color(0xFFFFFFFF)) return fg;
    final bg = fill.bgColor;
    if (bg != null && bg != const Color(0xFFFFFFFF)) return bg;
    return null;
  }

  static double _borderWidth(XlsxBorderStyle style) {
    switch (style) {
      case XlsxBorderStyle.none:
        return 0;
      case XlsxBorderStyle.hair:
        return 0.5;
      case XlsxBorderStyle.thin:
      case XlsxBorderStyle.dashed:
      case XlsxBorderStyle.dotted:
        return 0.75;
      case XlsxBorderStyle.medium:
        return 1.5;
      case XlsxBorderStyle.thick:
      case XlsxBorderStyle.double:
        return 2.25;
    }
  }

  /// A cell value for conditional formats: number, string, bool or null.
  static Object? _cfValue(XlsxCell? cell, XlsxWorkbook wb) {
    if (cell == null) return null;
    switch (cell.type) {
      case 's':
        final idx = int.tryParse(cell.rawValue ?? '');
        if (idx != null && idx >= 0 && idx < wb.sharedStrings.length) {
          return wb.sharedStrings[idx];
        }
        return cell.rawValue;
      case 'inlineStr':
      case 'str':
        return cell.inlineText ?? cell.rawValue;
      case 'b':
        return cell.rawValue == '1';
      case 'e':
        return null;
      default:
        if (cell.inlineText != null) return cell.inlineText;
        final raw = cell.rawValue;
        if (raw == null || raw.isEmpty) return null;
        return double.tryParse(raw) ?? raw;
    }
  }

  /// Height in points of [text] wrapped to [width] points, estimated from
  /// average glyph widths (the worker has no text layout). One line returns
  /// less than the default row height.
  static double estimateWrappedHeight(
    String text,
    CellStyleSpec style,
    double width,
  ) {
    final fs = style.fontSizePt;
    final narrow = fs * (style.bold ? 0.56 : 0.52);
    double glyph(int unit) => unit >= 0x2E80 ? fs : narrow;
    var lines = 0;
    for (final para in text.split('\n')) {
      var n = 1;
      var cur = 0.0;
      for (final word in para.split(' ')) {
        var w = 0.0;
        for (final u in word.codeUnits) {
          w += glyph(u);
        }
        final space = cur > 0 ? narrow * 0.6 : 0.0;
        if (cur + space + w <= width) {
          cur += space + w;
        } else if (w <= width) {
          n++;
          cur = w;
        } else {
          // A word longer than the line breaks across lines.
          final extra = (w / width).ceil() - 1;
          n += cur > 0 ? extra + 1 : extra;
          cur = w - extra * width;
        }
      }
      lines += n;
    }
    if (lines <= 1) return 0;
    return math.min(409.5, lines * fs * 1.3636);
  }

  static ({FormattedCellValue text, int flags}) _display(
    XlsxCell cell,
    XlsxWorkbook wb,
  ) {
    final styles = wb.styles;
    final xf = styles.xf(cell.styleIndex);
    final fmtCode = xf.numFmtCode(styles);

    Object? value;
    var forceText = false;
    var flags = 0;
    switch (cell.type) {
      case 's':
        final idx = int.tryParse(cell.rawValue ?? '');
        if (idx != null && idx >= 0 && idx < wb.sharedStrings.length) {
          value = wb.sharedStrings[idx];
          forceText = true;
        } else {
          value = cell.rawValue ?? '';
        }
      case 'inlineStr':
      case 'str':
        value = cell.inlineText ?? cell.rawValue ?? '';
        forceText = true;
      case 'b':
        value = cell.rawValue == '1';
        flags |= CellFlag.centered;
      case 'e':
        value = cell.rawValue ?? '#ERROR';
        forceText = true;
        flags |= CellFlag.centered;
      default:
        if (cell.inlineText != null) {
          value = cell.inlineText;
          forceText = true;
        } else {
          final n = double.tryParse(cell.rawValue ?? '');
          value = n ?? cell.rawValue;
          if (n != null) flags |= CellFlag.numeric;
        }
    }
    if (cell.type == 'b') {
      // Excel shows booleans upper-case.
      return (
        text: FormattedCellValue(value == true ? 'TRUE' : 'FALSE'),
        flags: flags,
      );
    }
    return (
      text: NumberFormat.format(
        value: value,
        formatCode: fmtCode,
        date1904: wb.date1904,
        forceText: forceText,
      ),
      flags: flags,
    );
  }
}
