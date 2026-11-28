import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../../fonts/font_registry.dart';
import '../../model/display_list.dart';
import '../../paint/display_list_painter.dart';
import '../../paint/image_store.dart';
import '../../paint/prepared_part.dart';
import '../../paint/ui_scheduler.dart';
import 'xlsx_sheet_index.dart';
import 'xlsx_styles.dart';

class _CellPara {
  _CellPara(this.paragraph, this.naturalWidth);
  final ui.Paragraph paragraph;
  final double naturalWidth;
}

/// Paints the visible part of a sheet (UI isolate).
///
/// Only the cells in the requested region are touched: the rows/columns are
/// found by binary search in the [XlsxSheetIndex], gridlines are computed from
/// the axes, and paragraphs are built lazily into an LRU (about
/// [paragraphCacheCells] cells). Text overflows into empty neighbours.
class XlsxTilePainter {
  XlsxTilePainter(this.index, this.fonts, {this.paragraphCacheCells = 5000}) {
    if (index.charts.isNotEmpty) {
      _chartList = DisplayList(
        size: index.size,
        ops: [for (final c in index.charts) ChartOp(c.model, c.bounds)],
      );
      chartPart = PreparedPart(_chartList!, fonts);
    }
  }

  final XlsxSheetIndex index;
  final FontRegistry fonts;
  final int paragraphCacheCells;

  DisplayList? _chartList;

  /// Prepared state of the sheet's charts (null without charts).
  PreparedPart? chartPart;

  final LinkedHashMap<int, _CellPara> _paras = LinkedHashMap();

  /// Cells whose paragraph is cached.
  int get cachedParagraphs => _paras.length;

  /// Cells visited by the most recent [paint] (tests: only visible cells).
  int lastPaintedCells = 0;

  static const ui.Color _gridColor = ui.Color(0xFFD4D4D4);

  /// The charts as display-list ops (for image collection).
  List<DisplayOp> get chartOps => _chartList?.ops ?? const [];

  // --- visible-cell iteration ---------------------------------------------

  void _forVisible(
    ui.Rect region,
    void Function(int k, int row, int col, bool left) visit,
  ) {
    final c0 = index.colAt(region.left);
    final c1 = index.colAt(region.right);
    final r0 = index.rowAt(region.top);
    final r1 = index.rowAt(region.bottom);
    var ri = index.firstRowIndex(r0);
    while (ri < index.rowIds.length && index.rowIds[ri] <= r1) {
      final row = index.rowIds[ri];
      if (index.rowHeight(row) > 0) {
        final end = index.rowStart[ri + 1];
        final first = index.firstCellInRow(ri, c0);
        // A few cells to the left may overflow into view.
        var k = math.max(index.rowStart[ri], first - 8);
        for (; k < end && index.cellCols[k] <= c1; k++) {
          final col = index.cellCols[k];
          if (index.colWidth(col) <= 0) continue; // hidden column
          visit(k, row, col, col < c0);
        }
      }
      ri++;
    }
  }

  ui.Rect _rect(int col, int row, {int colSpan = 1, int rowSpan = 1}) {
    final l = index.colLeft(col);
    final t = index.rowTop(row);
    return ui.Rect.fromLTRB(
      l,
      t,
      index.colLeft(col + colSpan),
      index.rowTop(row + rowSpan),
    );
  }

  // --- prepare -------------------------------------------------------------

  /// Builds the paragraphs of the visible cells, yielding when a slice runs
  /// long (so a dense tile never blocks a frame), and prepares charts.
  Future<void> prepare(ui.Rect region, bool Function() cancelled) async {
    final ks = <int>[];
    final rows = <int>[];
    final cols = <int>[];
    _forVisible(region, (k, row, col, left) {
      ks.add(k);
      rows.add(row);
      cols.add(col);
    });
    final sw = Stopwatch()..start();
    for (var i = 0; i < ks.length; i++) {
      if (cancelled()) return;
      final k = ks[i];
      if (index.texts[k].isNotEmpty && index.flags[k] & CellFlag.covered == 0) {
        _paraFor(k, _cellRectFor(k, rows[i], cols[i]));
      }
      await UiScheduler.yieldIfNeeded(sw);
    }
    final part = chartPart;
    if (part != null) await part.prepare(region, cancelled: cancelled);
  }

  ui.Rect _cellRectFor(int k, int row, int col) {
    final m = index.mergeAnchors[XlsxSheetIndex.anchorKey(col, row)];
    if (m == null) return _rect(col, row);
    return _rect(
      col,
      row,
      colSpan: index.mergeMaxCol[m] - col + 1,
      rowSpan: index.mergeMaxRow[m] - row + 1,
    );
  }

  _CellPara _paraFor(int k, ui.Rect cell) {
    final cached = _paras.remove(k);
    if (cached != null) {
      _paras[k] = cached;
      return cached;
    }
    final style = index.styles[index.styleIds[k]];
    final hint = index.colorHints[k];
    final color = hint != null ? ui.Color(hint) : style.color;
    final align = _textAlign(style, index.flags[k]);
    final b =
        ui.ParagraphBuilder(
          ui.ParagraphStyle(
            fontFamily: fonts.familyFor(style.fontFamily),
            fontSize: style.fontSizePt,
            fontWeight: style.bold ? ui.FontWeight.bold : ui.FontWeight.normal,
            fontStyle: style.italic ? ui.FontStyle.italic : ui.FontStyle.normal,
            textAlign: style.wrap ? align : ui.TextAlign.left,
            maxLines: style.wrap ? null : 1,
          ),
        )..pushStyle(
          ui.TextStyle(
            color: color,
            decoration: _decoration(style.underline, style.strike),
          ),
        );
    b.addText(index.texts[k]);
    final p = b.build();
    // Unwrapped text is laid out once at "infinite" width and aligned by
    // hand, so the paragraph does not depend on the column width.
    final inner = math.max(1.0, cell.width - 4);
    p.layout(ui.ParagraphConstraints(width: style.wrap ? inner : 1e6));
    final para = _CellPara(p, p.longestLine);
    _paras[k] = para;
    while (_paras.length > paragraphCacheCells) {
      final key = _paras.keys.first;
      _paras.remove(key)!.paragraph.dispose();
    }
    return para;
  }

  static ui.TextAlign _textAlign(CellStyleSpec s, int flags) {
    switch (s.hAlign) {
      case XlsxHorizontalAlign.center:
        return ui.TextAlign.center;
      case XlsxHorizontalAlign.right:
        return ui.TextAlign.right;
      case XlsxHorizontalAlign.left:
      case XlsxHorizontalAlign.fill:
      case XlsxHorizontalAlign.justify:
        return ui.TextAlign.left;
      case XlsxHorizontalAlign.general:
        if (flags & CellFlag.numeric != 0) return ui.TextAlign.right;
        if (flags & CellFlag.centered != 0) return ui.TextAlign.center;
        return ui.TextAlign.left;
    }
  }

  static ui.TextDecoration _decoration(bool underline, bool strike) {
    if (underline && strike) {
      return ui.TextDecoration.combine([
        ui.TextDecoration.underline,
        ui.TextDecoration.lineThrough,
      ]);
    }
    if (underline) return ui.TextDecoration.underline;
    if (strike) return ui.TextDecoration.lineThrough;
    return ui.TextDecoration.none;
  }

  // --- paint ---------------------------------------------------------------

  /// Paints [region] (sheet points) onto [canvas] (already translated).
  void paint(
    ui.Canvas canvas,
    ui.Rect region,
    Map<ImageRef, ImageLease> images,
  ) {
    var visited = 0;
    final sheetRect = ui.Offset.zero & index.size;
    final bg = region.intersect(sheetRect);
    if (!bg.isEmpty) {
      canvas.drawRect(bg, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
    }

    // Collect work once.
    final cells = <(int, int, int, bool)>[];
    _forVisible(region, (k, row, col, left) {
      cells.add((k, row, col, left));
    });
    visited = cells.length;

    final merges = <int>[];
    for (var m = 0; m < index.mergeCount; m++) {
      final r = _rect(
        index.mergeMinCol[m],
        index.mergeMinRow[m],
        colSpan: index.mergeMaxCol[m] - index.mergeMinCol[m] + 1,
        rowSpan: index.mergeMaxRow[m] - index.mergeMinRow[m] + 1,
      );
      if (r.right >= region.left &&
          r.left <= region.right &&
          r.bottom >= region.top &&
          r.top <= region.bottom) {
        merges.add(m);
      }
    }

    // Pass 1: fills.
    final fill = ui.Paint();
    for (final (k, row, col, left) in cells) {
      if (left || index.flags[k] & CellFlag.covered != 0) continue;
      if (index.mergeAnchors.containsKey(XlsxSheetIndex.anchorKey(col, row))) {
        continue; // drawn with the merges
      }
      final c = index.styles[index.styleIds[k]].fill;
      if (c == null) continue;
      final r = _rect(col, row);
      if (r.width <= 0 || r.height <= 0) continue;
      canvas.drawRect(r, fill..color = c);
    }
    for (final m in merges) {
      final k = index.cellAt(index.mergeMinCol[m], index.mergeMinRow[m]);
      if (k < 0) continue;
      final c = index.styles[index.styleIds[k]].fill;
      if (c == null) continue;
      canvas.drawRect(_mergeRect(m), fill..color = c);
    }

    // Pass 2: computed gridlines over the painted grid.
    if (index.showGridLines) _paintGrid(canvas, region);

    // Pass 3: borders.
    for (final (k, row, col, left) in cells) {
      if (left || index.flags[k] & CellFlag.covered != 0) continue;
      if (index.mergeAnchors.containsKey(XlsxSheetIndex.anchorKey(col, row))) {
        continue;
      }
      final r = _rect(col, row);
      if (r.width <= 0 || r.height <= 0) continue;
      _borders(canvas, r, index.styles[index.styleIds[k]]);
    }
    for (final m in merges) {
      final k = index.cellAt(index.mergeMinCol[m], index.mergeMinRow[m]);
      if (k < 0) continue;
      _borders(canvas, _mergeRect(m), index.styles[index.styleIds[k]]);
    }

    // Pass 4: text.
    for (final (k, row, col, _) in cells) {
      if (index.texts[k].isEmpty ||
          index.flags[k] & CellFlag.covered != 0 ||
          index.mergeAnchors.containsKey(XlsxSheetIndex.anchorKey(col, row))) {
        continue;
      }
      final r = _rect(col, row);
      if (r.width <= 0 || r.height <= 0) continue;
      _text(canvas, k, row, col, r, merged: false);
    }
    for (final m in merges) {
      final col = index.mergeMinCol[m], row = index.mergeMinRow[m];
      final k = index.cellAt(col, row);
      if (k < 0 || index.texts[k].isEmpty) continue;
      _text(canvas, k, row, col, _mergeRect(m), merged: true);
    }

    // Pass 5: charts.
    final part = chartPart;
    if (part != null) {
      DisplayListPainter(
        prepared: part,
        images: images,
      ).paint(canvas, _chartList!.ops, region);
    }
    lastPaintedCells = visited;
  }

  ui.Rect _mergeRect(int m) => _rect(
    index.mergeMinCol[m],
    index.mergeMinRow[m],
    colSpan: index.mergeMaxCol[m] - index.mergeMinCol[m] + 1,
    rowSpan: index.mergeMaxRow[m] - index.mergeMinRow[m] + 1,
  );

  void _paintGrid(ui.Canvas canvas, ui.Rect region) {
    final p = ui.Paint()
      ..color = _gridColor
      ..strokeWidth = 0.5
      ..style = ui.PaintingStyle.stroke;
    final c0 = index.colAt(region.left);
    final c1 = math.min(index.colAt(region.right) + 1, index.lastCol + 1);
    final r0 = index.rowAt(region.top);
    final r1 = math.min(index.rowAt(region.bottom) + 1, index.lastRow + 1);
    final bottom = index.rowTop(index.lastRow + 1);
    final right = index.colLeft(index.lastCol + 1);
    // Gridlines sit on the right/bottom edge of every visible cell.
    for (var c = c0; c <= c1; c++) {
      if (index.colWidth(c) <= 0) continue;
      final x = index.colLeft(c + 1);
      canvas.drawLine(
        ui.Offset(x, index.rowTop(r0)),
        ui.Offset(x, math.min(bottom, index.rowTop(r1 + 1))),
        p,
      );
    }
    for (var r = r0; r <= r1; r++) {
      if (index.rowHeight(r) <= 0) continue;
      final y = index.rowTop(r + 1);
      canvas.drawLine(
        ui.Offset(index.colLeft(c0), y),
        ui.Offset(math.min(right, index.colLeft(c1 + 1)), y),
        p,
      );
    }
  }

  void _borders(ui.Canvas canvas, ui.Rect r, CellStyleSpec s) {
    void side(ui.Offset a, ui.Offset b, (double, ui.Color) spec) {
      if (spec.$1 <= 0) return;
      canvas.drawLine(
        a,
        b,
        ui.Paint()
          ..color = spec.$2
          ..strokeWidth = spec.$1
          ..style = ui.PaintingStyle.stroke,
      );
    }

    side(r.topLeft, r.topRight, s.borderTop);
    side(r.bottomLeft, r.bottomRight, s.borderBottom);
    side(r.topLeft, r.bottomLeft, s.borderLeft);
    side(r.topRight, r.bottomRight, s.borderRight);
  }

  void _text(
    ui.Canvas canvas,
    int k,
    int row,
    int col,
    ui.Rect cell, {
    required bool merged,
  }) {
    final style = index.styles[index.styleIds[k]];
    final flags = index.flags[k];
    final para = _paraFor(k, cell);
    const pad = 2.0;
    final inner = cell.deflate(pad);
    if (inner.width <= 0 || inner.height <= 0) return;
    final natural = para.naturalWidth;
    final align = _textAlign(style, flags);
    final numeric = flags & CellFlag.numeric != 0;

    var clip = cell;
    double x;
    if (style.wrap) {
      x = inner.left;
    } else {
      // Overflow into empty neighbours (never for numbers, never in merges).
      var avail = inner;
      if (!merged && !numeric && natural > inner.width) {
        final rowEnd = _rowEnd(k, row);
        double left = cell.left, right = cell.right;
        if (align != ui.TextAlign.right) {
          right = _extend(k, col, row, rowEnd, natural - inner.width, true);
        }
        if (align != ui.TextAlign.left) {
          left = _extend(k, col, row, rowEnd, natural - inner.width, false);
        }
        avail = ui.Rect.fromLTRB(
          left + pad,
          inner.top,
          right - pad,
          inner.bottom,
        );
        clip = ui.Rect.fromLTRB(left, cell.top, right, cell.bottom);
      }
      switch (align) {
        case ui.TextAlign.right:
          x = avail.right - natural;
        case ui.TextAlign.center:
          x = avail.center.dx - natural / 2;
        default:
          x = avail.left;
      }
    }
    final h = para.paragraph.height;
    final double y;
    switch (style.vAlign) {
      case XlsxVerticalAlign.center:
        y = inner.top + (inner.height - h) / 2;
      case XlsxVerticalAlign.bottom:
        y = inner.bottom - h;
      default:
        y = inner.top;
    }
    canvas.save();
    canvas.clipRect(clip);
    canvas.drawParagraph(para.paragraph, ui.Offset(x, y));
    canvas.restore();
  }

  int _rowEnd(int k, int row) {
    final ri = index.firstRowIndex(row);
    return index.rowStart[ri + 1];
  }

  /// The edge to which text of cell [k] may extend, rightwards or leftwards,
  /// over empty neighbouring cells until [need] points more are available.
  double _extend(int k, int col, int row, int rowEnd, double need, bool right) {
    final ri = index.firstRowIndex(row);
    final rowBegin = index.rowStart[ri];
    var edge = right ? index.colLeft(col + 1) : index.colLeft(col);
    var got = 0.0;
    var c = right ? col + 1 : col - 1;
    var j = right ? k + 1 : k - 1;
    for (var n = 0; n < 64 && got < need; n++) {
      if (!right && c < 0) break;
      // Next stored cell in that direction decides whether `c` is blocked.
      while (right
          ? (j < rowEnd && index.cellCols[j] < c)
          : (j >= rowBegin && index.cellCols[j] > c)) {
        j += right ? 1 : -1;
      }
      final blocked = right
          ? (j < rowEnd && index.cellCols[j] == c && index.texts[j].isNotEmpty)
          : (j >= rowBegin &&
                index.cellCols[j] == c &&
                index.texts[j].isNotEmpty);
      if (blocked) break;
      got += index.colWidth(c);
      edge = right ? index.colLeft(c + 1) : index.colLeft(c);
      c += right ? 1 : -1;
    }
    return edge;
  }

  /// Disposes cached paragraphs and the chart state.
  void dispose() {
    for (final p in _paras.values) {
      p.paragraph.dispose();
    }
    _paras.clear();
    chartPart?.dispose();
  }
}
