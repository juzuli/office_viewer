import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../../fonts/font_registry.dart';
import '../../model/display_list.dart';
import '../../paint/display_list_painter.dart';
import '../../paint/image_store.dart';
import '../../paint/prepared_part.dart';
import '../../paint/ui_scheduler.dart';
import 'cell_ref.dart';
import 'xlsx_conditional.dart';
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
    if (index.charts.isNotEmpty || index.drawingOps.isNotEmpty) {
      _chartList = DisplayList(
        size: index.size,
        ops: [
          ...index.drawingOps,
          for (final c in index.charts) ChartOp(c.model, c.bounds),
        ],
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
    if (part != null) {
      await part.prepare(_contentRegion(region), cancelled: cancelled);
    }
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
            textAlign: style.wrap && !style.rotated ? align : ui.TextAlign.left,
            maxLines: style.wrap || style.stacked ? null : 1,
          ),
        )..pushStyle(
          ui.TextStyle(
            color: color,
            decoration: _decoration(style.underline, style.strike),
          ),
        );
    b.addText(style.stacked ? _stack(index.texts[k]) : index.texts[k]);
    final p = b.build();
    // Unwrapped text is laid out once at "infinite" width and aligned by
    // hand, so the paragraph does not depend on the column width.
    final inner = math.max(1.0, cell.width - 4);
    final wrapWidth = style.wrap && !style.rotated;
    p.layout(ui.ParagraphConstraints(width: wrapWidth ? inner : 1e6));
    final para = _CellPara(p, p.longestLine);
    _paras[k] = para;
    while (_paras.length > paragraphCacheCells) {
      final key = _paras.keys.first;
      _paras.remove(key)!.paragraph.dispose();
    }
    return para;
  }

  /// One letter per line.
  static String _stack(String text) =>
      text.runes.map(String.fromCharCode).join('\n');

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
      final st = index.styles[index.styleIds[k]];
      if (st.fill == null && st.pattern == null) continue;
      final r = _rect(col, row);
      if (r.width <= 0 || r.height <= 0) continue;
      _fillCell(canvas, r, st, fill);
    }
    for (final m in merges) {
      final k = index.cellAt(index.mergeMinCol[m], index.mergeMinRow[m]);
      if (k < 0) continue;
      final st = index.styles[index.styleIds[k]];
      if (st.fill == null && st.pattern == null) continue;
      _fillCell(canvas, _mergeRect(m), st, fill);
    }

    // Data bars of conditional formats, over the fills.
    if (index.cfBars.isNotEmpty) {
      for (final (k, row, col, left) in cells) {
        final bar = index.cfBars[k];
        if (bar == null || left) continue;
        final r = _rect(col, row);
        if (r.width <= 4 || r.height <= 3) continue;
        _dataBar(canvas, r, bar);
      }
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

    // Icons of conditional formats.
    if (index.cfIcons.isNotEmpty) {
      for (final (k, row, col, left) in cells) {
        final icon = index.cfIcons[k];
        if (icon == null || left) continue;
        final r = _rect(col, row);
        if (r.width <= 0 || r.height <= 0) continue;
        _icon(canvas, r, icon);
      }
    }

    // Pass 4: text.
    for (final (k, row, col, _) in cells) {
      if (index.texts[k].isEmpty ||
          index.cfHidden.contains(k) ||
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

    // Pass 5: pictures, shapes and charts (in content coordinates).
    final part = chartPart;
    if (part != null) {
      canvas.save();
      canvas.translate(index.headerW, index.headerH);
      DisplayListPainter(
        prepared: part,
        images: images,
      ).paint(canvas, _chartList!.ops, _contentRegion(region));
      canvas.restore();
    }

    // Pass 6: row and column headers.
    if (index.headerW > 0 || index.headerH > 0) _paintHeaders(canvas, region);
    lastPaintedCells = visited;
  }

  /// [region] (part points) in the coordinates of charts and drawings, which
  /// do not include the header bands.
  ui.Rect _contentRegion(ui.Rect region) =>
      region.shift(ui.Offset(-index.headerW, -index.headerH));

  static const ui.Color _headerFill = ui.Color(0xFFF2F2F2);
  static const ui.Color _headerLine = ui.Color(0xFFC8C8C8);
  static const ui.Color _headerText = ui.Color(0xFF595959);

  final Map<String, ui.Paragraph> _headerParas = {};

  ui.Paragraph _headerPara(String label) => _headerParas.putIfAbsent(label, () {
    final b =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              fontFamily: fonts.familyFor(null),
              fontSize: 9,
              textAlign: ui.TextAlign.left,
              maxLines: 1,
            ),
          )
          ..pushStyle(ui.TextStyle(color: _headerText))
          ..addText(label);
    final p = b.build()..layout(const ui.ParagraphConstraints(width: 1e6));
    return p;
  });

  /// The column letters and row numbers, over the cells (the part's top and
  /// left bands; the viewer keeps them pinned).
  void _paintHeaders(ui.Canvas canvas, ui.Rect region) {
    final hw = index.headerW, hh = index.headerH;
    final fill = ui.Paint()..color = _headerFill;
    final line = ui.Paint()
      ..color = _headerLine
      ..strokeWidth = 0.5
      ..style = ui.PaintingStyle.stroke;
    final width = index.size.width, height = index.size.height;
    // Bands.
    if (hh > 0) {
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, width, hh).intersect(region),
        fill,
      );
    }
    if (hw > 0) {
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, hw, height).intersect(region),
        fill,
      );
    }
    void label(String text, ui.Rect box) {
      final p = _headerPara(text);
      final x = box.center.dx - p.longestLine / 2;
      final y = box.center.dy - p.height / 2;
      canvas.save();
      canvas.clipRect(box);
      canvas.drawParagraph(p, ui.Offset(x, y));
      canvas.restore();
    }

    if (hh > 0) {
      final c0 = index.colAt(region.left);
      final c1 = math.min(index.colAt(region.right), index.lastCol);
      for (var c = c0; c <= c1; c++) {
        final w = index.colWidth(c);
        if (w <= 0) continue;
        final x = index.colLeft(c);
        if (x + w < region.left || x > region.right) continue;
        canvas.drawLine(ui.Offset(x + w, 0), ui.Offset(x + w, hh), line);
        label(CellRef.colToLetters(c), ui.Rect.fromLTWH(x, 0, w, hh));
      }
      canvas.drawLine(ui.Offset(hw, hh), ui.Offset(width, hh), line);
    }
    if (hw > 0) {
      final r0 = index.rowAt(region.top);
      final r1 = math.min(index.rowAt(region.bottom), index.lastRow);
      for (var r = r0; r <= r1; r++) {
        final h = index.rowHeight(r);
        if (h <= 0) continue;
        final y = index.rowTop(r);
        if (y + h < region.top || y > region.bottom) continue;
        canvas.drawLine(ui.Offset(0, y + h), ui.Offset(hw, y + h), line);
        label('${r + 1}', ui.Rect.fromLTWH(0, y, hw, h));
      }
      canvas.drawLine(ui.Offset(hw, hh), ui.Offset(hw, height), line);
    }
    if (hw > 0 && hh > 0) {
      final corner = ui.Rect.fromLTWH(0, 0, hw, hh);
      if (corner.overlaps(region)) {
        canvas.drawRect(corner, fill);
        canvas.drawLine(ui.Offset(hw, 0), ui.Offset(hw, hh), line);
        canvas.drawLine(ui.Offset(0, hh), ui.Offset(hw, hh), line);
      }
    }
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

  void _dataBar(ui.Canvas canvas, ui.Rect cell, CfBar bar) {
    final r = ui.Rect.fromLTWH(
      cell.left + 1,
      cell.top + 1.5,
      math.max(1.0, (cell.width - 2) * bar.fraction),
      cell.height - 3,
    );
    final p = ui.Paint();
    if (bar.gradient) {
      p.shader = ui.Gradient.linear(r.centerLeft, r.centerRight, [
        bar.color,
        bar.color.withValues(alpha: 0.25),
      ]);
    } else {
      p.color = bar.color;
    }
    canvas.drawRect(r, p);
    if (!bar.gradient) return;
    // Excel draws a solid border in the bar colour on gradient bars.
    canvas.drawRect(
      r.deflate(0.25),
      ui.Paint()
        ..color = bar.color
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 0.5,
    );
  }

  static double _iconSize(ui.Rect cell) =>
      math.max(6.0, math.min(11.0, cell.height - 4));

  static const _iconColors = [
    ui.Color(0xFFE15759), // red
    ui.Color(0xFFF28E2B), // orange
    ui.Color(0xFFF2C037), // yellow
    ui.Color(0xFF9BC24E), // light green
    ui.Color(0xFF4EA24A), // green
  ];

  /// The palette of an icon set of [count] icons, lowest first.
  static ui.Color _iconColor(int index, int count) {
    final list = switch (count) {
      3 => const [0, 2, 4],
      4 => const [0, 1, 2, 4],
      _ => const [0, 1, 2, 3, 4],
    };
    return _iconColors[list[index.clamp(0, list.length - 1)]];
  }

  void _icon(ui.Canvas canvas, ui.Rect cell, CfIcon icon) {
    final size = _iconSize(cell);
    final c = ui.Offset(cell.left + 2 + size / 2, cell.center.dy);
    final color = icon.family.contains('Gray')
        ? ui.Color.lerp(
            const ui.Color(0xFFBFBFBF),
            const ui.Color(0xFF595959),
            icon.index / math.max(1, icon.count - 1),
          )!
        : _iconColor(icon.index, icon.count);
    final fill = ui.Paint()..color = color;
    if (icon.family.startsWith('Arrows') ||
        icon.family.startsWith('Triangles')) {
      // Direction by position in the set: down ... up.
      final steps = switch (icon.count) {
        3 => const [180.0, 90.0, 0.0],
        4 => const [180.0, 135.0, 45.0, 0.0],
        _ => const [180.0, 135.0, 90.0, 45.0, 0.0],
      };
      final deg = steps[icon.index.clamp(0, steps.length - 1)];
      final h = size / 2;
      final w = size * 0.32;
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(deg * math.pi / 180);
      canvas.drawPath(
        ui.Path()
          ..moveTo(0, -h)
          ..lineTo(h * 0.95, 0)
          ..lineTo(w, 0)
          ..lineTo(w, h)
          ..lineTo(-w, h)
          ..lineTo(-w, 0)
          ..lineTo(-h * 0.95, 0)
          ..close(),
        fill,
      );
      canvas.restore();
      return;
    }
    // Traffic lights, symbols, flags, ratings...: a coloured disc.
    canvas.drawCircle(c, size / 2 - 0.5, fill);
    if (icon.family.startsWith('TrafficLights2') ||
        icon.family.startsWith('Signs') ||
        icon.family.startsWith('Symbols')) {
      canvas.drawCircle(
        c,
        size / 2 - 0.5,
        ui.Paint()
          ..color = const ui.Color(0x66000000)
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 0.5,
      );
    }
  }

  void _fillCell(ui.Canvas canvas, ui.Rect r, CellStyleSpec s, ui.Paint p) {
    final c = s.fill;
    if (c != null) canvas.drawRect(r, p..color = c);
    final pattern = s.pattern;
    if (pattern == null) return;
    final color = s.patternColor ?? const ui.Color(0xFF000000);
    final dark = pattern.startsWith('dark');
    final hatch = ui.Paint()
      ..color = color
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = dark ? 1.0 : 0.5;
    final step = dark ? 2.0 : 3.0;
    canvas.save();
    canvas.clipRect(r);
    final h = pattern.endsWith('Horizontal');
    final v = pattern.endsWith('Vertical');
    final down = pattern.endsWith('Down');
    final up = pattern.endsWith('Up');
    final grid = pattern.endsWith('Grid');
    final trellis = pattern.endsWith('Trellis');
    if (h || grid) {
      for (var y = r.top + step / 2; y < r.bottom; y += step) {
        canvas.drawLine(ui.Offset(r.left, y), ui.Offset(r.right, y), hatch);
      }
    }
    if (v || grid) {
      for (var x = r.left + step / 2; x < r.right; x += step) {
        canvas.drawLine(ui.Offset(x, r.top), ui.Offset(x, r.bottom), hatch);
      }
    }
    if (down || trellis) {
      for (var d = -r.height; d < r.width; d += step * 1.5) {
        canvas.drawLine(
          ui.Offset(r.left + d, r.top),
          ui.Offset(r.left + d + r.height, r.bottom),
          hatch,
        );
      }
    }
    if (up || trellis) {
      for (var d = 0.0; d < r.width + r.height; d += step * 1.5) {
        canvas.drawLine(
          ui.Offset(r.left + d, r.top),
          ui.Offset(r.left + d - r.height, r.bottom),
          hatch,
        );
      }
    }
    canvas.restore();
  }

  void _borders(ui.Canvas canvas, ui.Rect r, CellStyleSpec s) {
    void side(
      ui.Offset a,
      ui.Offset b,
      (double, ui.Color) spec,
      XlsxBorderStyle style,
    ) {
      if (spec.$1 <= 0) return;
      final paint = ui.Paint()
        ..color = spec.$2
        ..strokeWidth = spec.$1
        ..style = ui.PaintingStyle.stroke;
      _line(canvas, a, b, paint, style);
    }

    final (st, sr, sb, sl) = s.borderStyles;
    side(r.topLeft, r.topRight, s.borderTop, st);
    side(r.bottomLeft, r.bottomRight, s.borderBottom, sb);
    side(r.topLeft, r.bottomLeft, s.borderLeft, sl);
    side(r.topRight, r.bottomRight, s.borderRight, sr);
  }

  /// A border segment: solid, dashed, dotted or double.
  void _line(
    ui.Canvas canvas,
    ui.Offset a,
    ui.Offset b,
    ui.Paint paint,
    XlsxBorderStyle style,
  ) {
    final dx = b.dx - a.dx, dy = b.dy - a.dy;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len <= 0) return;
    final ux = dx / len, uy = dy / len;
    switch (style) {
      case XlsxBorderStyle.double:
        // Two thirds-width lines with a gap, either side of the edge.
        final w = paint.strokeWidth / 3;
        final nx = -uy * w, ny = ux * w;
        final p = ui.Paint()
          ..color = paint.color
          ..strokeWidth = w
          ..style = ui.PaintingStyle.stroke;
        canvas.drawLine(a.translate(nx, ny), b.translate(nx, ny), p);
        canvas.drawLine(a.translate(-nx, -ny), b.translate(-nx, -ny), p);
      case XlsxBorderStyle.dashed:
      case XlsxBorderStyle.dotted:
        final w = math.max(paint.strokeWidth, 0.75);
        final on = style == XlsxBorderStyle.dashed ? w * 3.5 : w;
        final off = style == XlsxBorderStyle.dashed ? w * 2 : w * 1.2;
        var t = 0.0;
        while (t < len) {
          final e = math.min(t + on, len);
          canvas.drawLine(
            ui.Offset(a.dx + ux * t, a.dy + uy * t),
            ui.Offset(a.dx + ux * e, a.dy + uy * e),
            paint,
          );
          t = e + off;
        }
      default:
        canvas.drawLine(a, b, paint);
    }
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
    if (style.rotated) {
      _rotatedText(canvas, style, flags, para, cell, inner);
      return;
    }
    final natural = para.naturalWidth;
    final align = _textAlign(style, flags);
    final numeric = flags & CellFlag.numeric != 0;
    // Indent moves left/right aligned text inwards.
    final iconPad = index.cfIcons.containsKey(k) ? _iconSize(cell) + 3 : 0.0;
    final indent = style.indent * style.fontSizePt * 0.6 + iconPad;
    final indented = align == ui.TextAlign.center ? 0.0 : indent;

    var clip = cell;
    double x;
    var shrink = 1.0;
    if (style.wrap) {
      x = inner.left + (align == ui.TextAlign.right ? 0 : indented);
    } else if (style.shrink && natural > inner.width - indented) {
      shrink = math.max(0.1, (inner.width - indented) / natural);
      x = align == ui.TextAlign.right
          ? inner.right - natural * shrink - indented
          : align == ui.TextAlign.center
          ? inner.center.dx - natural * shrink / 2
          : inner.left + indented;
    } else {
      // Overflow into empty neighbours (never for numbers, never in merges).
      var avail = inner;
      if (!merged && !numeric && natural > inner.width - indented) {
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
          x = avail.right - natural - indented;
        case ui.TextAlign.center:
          x = avail.center.dx - natural / 2;
        default:
          x = avail.left + indented;
      }
    }
    final h = para.paragraph.height * shrink;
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
    if (shrink != 1.0) {
      canvas.translate(x, y);
      canvas.scale(shrink);
      canvas.drawParagraph(para.paragraph, ui.Offset.zero);
    } else {
      canvas.drawParagraph(para.paragraph, ui.Offset(x, y));
    }
    canvas.restore();
  }

  /// Rotated (or letter-stacked) text: the rotated bounding box is placed in
  /// the cell by the alignment, then the paragraph is drawn about its centre.
  void _rotatedText(
    ui.Canvas canvas,
    CellStyleSpec style,
    int flags,
    _CellPara para,
    ui.Rect cell,
    ui.Rect inner,
  ) {
    final w = para.naturalWidth;
    final h = para.paragraph.height;
    final rad = style.stacked ? 0.0 : style.rotation * math.pi / 180;
    final cos = math.cos(rad).abs(), sin = math.sin(rad).abs();
    final bw = w * cos + h * sin;
    final bh = w * sin + h * cos;
    final align = style.hAlign == XlsxHorizontalAlign.general
        ? ui.TextAlign.center
        : _textAlign(style, flags);
    final double cx = switch (align) {
      ui.TextAlign.left => inner.left + bw / 2,
      ui.TextAlign.right => inner.right - bw / 2,
      _ => inner.center.dx,
    };
    final double cy = switch (style.vAlign) {
      // Text longer than the cell starts at the top (and is clipped).
      _ when bh > inner.height => inner.top + bh / 2,
      XlsxVerticalAlign.top => inner.top + bh / 2,
      XlsxVerticalAlign.center => inner.center.dy,
      _ => inner.bottom - bh / 2,
    };
    canvas.save();
    canvas.clipRect(cell);
    canvas.translate(cx, cy);
    canvas.rotate(-rad);
    canvas.drawParagraph(para.paragraph, ui.Offset(-w / 2, -h / 2));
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
    for (final p in _headerParas.values) {
      p.dispose();
    }
    _headerParas.clear();
    chartPart?.dispose();
  }
}
