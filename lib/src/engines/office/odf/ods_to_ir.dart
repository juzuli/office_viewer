import 'dart:ui' show Color;

import 'package:xml/xml.dart';

import '../limits.dart';
import '../ooxml/xml/guarded_parse.dart';
import '../ooxml/xlsx/cell_ref.dart';
import '../ooxml/xlsx/xlsx_layout.dart';
import '../ooxml/xlsx/xlsx_models.dart';
import '../ooxml/xlsx/xlsx_styles.dart';
import 'odf_common.dart';
import 'odf_package.dart';
import 'odf_styles.dart';

/// Maps an OpenDocument spreadsheet (`.ods`) to the [XlsxWorkbook] IR the
/// XLSX pipeline lays out and paints.
///
/// * Each visible `table:table` is a sheet (`table:display="false"` sheets are
///   left out, like hidden XLSX sheets).
/// * A cell shows the **text the file stores** in its `text:p` children (that
///   is what the document displays, already formatted by its number format);
///   when there is none the value attributes are shown (`office:value`,
///   `date-value`, `time-value`, booleans). The value type only picks the
///   default alignment: numbers, percentages, currency, dates and times align
///   right, booleans centre. Formulas are not evaluated; the formula text is
///   kept on the cell.
/// * `table:number-columns-repeated` / `number-rows-repeated` are **clamped to
///   the used extent**: an empty cell, row or column that repeats (an ODS file
///   ends every row with a 1024-fold empty cell and every sheet with a
///   million-fold empty row) is not materialised. A cell with content repeats
///   up to the column limit, a row with content up to [maxRepeatedRows], and all
///   cells together stay under `ResourceLimits.maxSheetCells`: beyond that the
///   sheet is truncated and the workbook gets a warning.
/// * Column widths and row heights, hidden rows and columns (`collapse`,
///   `filter`), merges (`number-columns-spanned` / `rows-spanned`), cell
///   styles (font, colour, fill, borders, wrap, alignment) and hyperlinks.
///
/// Frozen panes and the grid switch come from `settings.xml`.
///
/// Not read: charts and drawings, validation, conditional formats, named ranges, comments.
class OdsConverter {
  OdsConverter(this.package, {ResourceLimits? limits})
    : limits = limits ?? package.limits;

  final OdfPackage package;
  final ResourceLimits limits;

  /// Most copies made of one row that has content.
  static const int maxRepeatedRows = 5000;

  /// Widest sheet (the sheet index packs the column into 15 bits).
  static const int maxColumns = 16384;

  /// Copies kept of a repeated empty cell that only has a visible style.
  static const int maxStyledEmptyRepeat = 64;

  final List<String> _warnings = [];
  final Set<String> _warned = {};
  var _cellBudget = 0;
  var _truncatedAny = false;

  late final OdfStyles _styles = OdfStyles.build(
    common: package.styles,
    auto: package.content,
  );
  final _Xfs _xfs = _Xfs();

  void _warnOnce(String m) {
    if (_warned.add(m)) _warnings.add(m);
  }

  XlsxWorkbook convert() {
    final body = package.bodyElement;
    _cellBudget = limits.maxSheetCells;
    final defaultText = _styles.resolve('table-cell', null).text;
    _xfs.setDefaultFont(_font(defaultText, null));
    final sheets = <XlsxSheet>[];
    if (body != null) {
      for (final t in oKids(body, 'table')) {
        final tableStyle = _styles.find('table', oAttr(t, 'style-name'));
        if (tableStyle?.table['display'] == 'false') continue;
        sheets.add(_sheet(t, sheets.length));
      }
    }
    if (_truncatedAny) {
      _warnings.add(
        'The spreadsheet has more cells than the ${limits.maxSheetCells} cell '
        'limit; the sheets are cut at the limit.',
      );
    }
    return XlsxWorkbook(
      sheets: sheets,
      styles: _xfs.build(),
      sharedStrings: const [],
      date1904: false,
      warnings: _warnings,
    );
  }

  // ---- one sheet ------------------------------------------------------------

  XlsxSheet _sheet(XmlElement table, int index) {
    final name = oAttr(table, 'name');
    final view = _freezes[name] ?? (rows: 0, cols: 0);
    final cells = <String, XlsxCell>{};
    final merges = <MergeRange>[];
    final links = <XlsxHyperlink>[];
    final colWidths = <XlsxColumnWidth>[];
    final rowHeights = <XlsxRowHeight>[];
    final cols = <_Col>[];
    var colCount = 0;

    void readColumns(XmlElement parent) {
      for (final c in oKids(parent)) {
        switch (c.name.local) {
          case 'table-column':
            var rep =
                int.tryParse(oAttr(c, 'number-columns-repeated') ?? '') ?? 1;
            if (rep < 1) rep = 1;
            if (colCount >= maxColumns) return;
            if (colCount + rep > maxColumns) rep = maxColumns - colCount;
            final st = oAttr(c, 'style-name');
            final w = oLength(
              _styles.find('table-column', st)?.column['column-width'],
            );
            final vis = oAttr(c, 'visibility');
            final hidden = vis == 'collapse' || vis == 'filter';
            cols.add(
              _Col(
                colCount,
                colCount + rep - 1,
                oAttr(c, 'default-cell-style-name'),
              ),
            );
            if (w != null || hidden) {
              colWidths.add(
                XlsxColumnWidth(
                  minCol: colCount,
                  maxCol: colCount + rep - 1,
                  width: _ptToChars(w ?? 48),
                  hidden: hidden,
                  customWidth: w != null,
                ),
              );
            }
            colCount += rep;
          case 'table-column-group' ||
              'table-header-columns' ||
              'table-columns':
            readColumns(c);
        }
      }
    }

    readColumns(table);

    var row = 0;
    var truncated = false;
    var maxRow = 0, maxCol = 0;

    void readRows(XmlElement parent) {
      for (final r in oKids(parent)) {
        if (truncated) return;
        switch (r.name.local) {
          case 'table-row':
            var rep = int.tryParse(oAttr(r, 'number-rows-repeated') ?? '') ?? 1;
            if (rep < 1) rep = 1;
            final rowStyle = _styles.find('table-row', oAttr(r, 'style-name'));
            final vis = oAttr(r, 'visibility');
            final hidden = vis == 'collapse' || vis == 'filter';
            final first = row;
            final used = _readRow(r, first, cols, cells, merges, links, 1);
            if (used.truncated) truncated = true;
            if (!used.content) {
              // An empty (possibly million-fold) row: not materialised.
              if (hidden) {
                rowHeights.add(
                  XlsxRowHeight(row: first, heightPt: 0, hidden: true),
                );
              }
              row += rep;
              break;
            }
            final copies = rep > maxRepeatedRows ? maxRepeatedRows : rep;
            if (copies > 1 && !truncated) {
              for (var i = 1; i < copies; i++) {
                final u = _readRow(r, first + i, cols, cells, merges, links, 0);
                if (u.truncated) {
                  truncated = true;
                  break;
                }
              }
            }
            final height = oLength(rowStyle?.row['row-height']);
            final optimal = rowStyle?.row['use-optimal-row-height'] == 'true';
            if (hidden || (height != null && (!optimal || height > 15.5))) {
              for (var i = 0; i < copies; i++) {
                rowHeights.add(
                  XlsxRowHeight(
                    row: first + i,
                    heightPt: hidden ? 0 : height!,
                    hidden: hidden,
                    customHeight: true,
                  ),
                );
              }
            }
            if (first + copies - 1 > maxRow) maxRow = first + copies - 1;
            if (used.maxCol > maxCol) maxCol = used.maxCol;
            row += rep;
          case 'table-header-rows' || 'table-row-group' || 'table-rows':
            readRows(r);
          case 'shapes' || 'forms':
            _warnOnce('Charts and drawings in spreadsheets are not shown.');
        }
      }
    }

    readRows(table);
    if (truncated) _truncatedAny = true;

    return XlsxSheet(
      index: index,
      name: (name == null || name.isEmpty) ? 'Sheet${index + 1}' : name,
      partPath: 'content.xml',
      usedRange: CellRange(
        minCol: 0,
        minRow: 0,
        maxCol: maxCol,
        maxRow: maxRow,
      ),
      cells: cells,
      merges: merges,
      columnWidths: colWidths,
      rowHeights: rowHeights,
      hyperlinks: links,
      truncated: truncated,
      showGridLines: _showGrid,
      frozenRows: view.rows,
      frozenCols: view.cols,
    );
  }

  /// `settings.xml` view settings: the freeze of each sheet by name, and the
  /// document-wide `ShowGrid`. Lazy; an unreadable file means "no settings".
  late final Map<String, ({int rows, int cols})> _freezes = _readSettings();
  bool _showGrid = true;

  Map<String, ({int rows, int cols})> _readSettings() {
    final out = <String, ({int rows, int cols})>{};
    final bytes = package.zip.read('settings.xml');
    if (bytes == null) return out;
    final XmlDocument doc;
    try {
      doc = parseXmlGuarded(bytes, limits, name: 'settings.xml');
    } on Object {
      return out;
    }
    String? item(XmlElement e, String name) {
      for (final c in oKids(e, 'config-item')) {
        if (oAttr(c, 'name') == name) return c.innerText.trim();
      }
      return null;
    }

    for (final e in doc.descendants.whereType<XmlElement>()) {
      if (e.name.local != 'config-item-map-entry') continue;
      final grid = item(e, 'ShowGrid');
      if (grid == 'false') _showGrid = false;
      for (final named in oKids(e, 'config-item-map-named')) {
        if (oAttr(named, 'name') != 'Tables') continue;
        for (final t in oKids(named, 'config-item-map-entry')) {
          final name = oAttr(t, 'name');
          if (name == null) continue;
          // Split mode 2 is "fixed" (frozen); the position is a line count.
          final hMode = int.tryParse(item(t, 'HorizontalSplitMode') ?? '');
          final vMode = int.tryParse(item(t, 'VerticalSplitMode') ?? '');
          final hPos = int.tryParse(item(t, 'HorizontalSplitPosition') ?? '');
          final vPos = int.tryParse(item(t, 'VerticalSplitPosition') ?? '');
          final cols = hMode == 2 && hPos != null && hPos > 0 ? hPos : 0;
          final rows = vMode == 2 && vPos != null && vPos > 0 ? vPos : 0;
          if (cols > 0 || rows > 0) out[name] = (rows: rows, cols: cols);
        }
      }
    }
    return out;
  }

  /// `style:rotation-angle` (degrees counter-clockwise, 0..359) in the XLSX
  /// `textRotation` encoding: 0..90 counter-clockwise, 91..180 clockwise.
  /// Angles that are not quarter-sweeps of that range are left unrotated.
  static int _rotation(String? angle) {
    final a = int.tryParse(angle ?? '');
    if (a == null) return 0;
    if (a >= 0 && a <= 90) return a;
    if (a >= 270 && a < 360) return 90 + (360 - a);
    return 0;
  }

  static double _ptToChars(double pt) =>
      ((pt - XlsxLayout.colPaddingPt) / XlsxLayout.maxDigitWidthPt).clamp(
        0.0,
        255.0,
      );

  String? _columnDefault(List<_Col> cols, int col) {
    for (final c in cols) {
      if (col >= c.min && col <= c.max) return c.defaultStyle;
    }
    return null;
  }

  /// Reads one `table:table-row` as row [rowIndex]. With [primary] 0 the row
  /// is a repeat of one already read (its cells are stored but merges and
  /// links are not duplicated). Returns whether the row has content, the widest
  /// column used and whether the cell budget ran out.
  ({bool content, int maxCol, bool truncated}) _readRow(
    XmlElement row,
    int rowIndex,
    List<_Col> cols,
    Map<String, XlsxCell> cells,
    List<MergeRange> merges,
    List<XlsxHyperlink> links,
    int primary,
  ) {
    var col = 0;
    var content = false;
    var maxCol = 0;
    for (final c in oKids(row)) {
      final kind = c.name.local;
      if (kind != 'table-cell' && kind != 'covered-table-cell') continue;
      var rep = int.tryParse(oAttr(c, 'number-columns-repeated') ?? '') ?? 1;
      if (rep < 1) rep = 1;
      if (col >= maxColumns) break;
      if (col + rep > maxColumns) rep = maxColumns - col;
      if (kind == 'covered-table-cell') {
        col += rep;
        continue;
      }
      final valueType = oAttr(c, 'value-type');
      final text = _cellText(c, valueType);
      final hasContent = text.isNotEmpty || valueType != null;
      final styleName = oAttr(c, 'style-name') ?? _columnDefault(cols, col);
      if (!hasContent) {
        // Only a visible style (fill or border) is worth a cell.
        if (_visibleStyle(styleName)) {
          final copies = rep > maxStyledEmptyRepeat
              ? maxStyledEmptyRepeat
              : rep;
          for (var i = 0; i < copies; i++) {
            if (_cellBudget <= 0) {
              return (content: content, maxCol: maxCol, truncated: true);
            }
            _cellBudget--;
            _put(cells, col + i, rowIndex, null, styleName, null, '');
          }
          if (col + copies - 1 > maxCol) maxCol = col + copies - 1;
          content = true;
        }
        col += rep;
        continue;
      }
      content = true;
      final formula = oAttr(c, 'formula');
      final cs = int.tryParse(oAttr(c, 'number-columns-spanned') ?? '') ?? 1;
      final rs = int.tryParse(oAttr(c, 'number-rows-spanned') ?? '') ?? 1;
      for (var i = 0; i < rep; i++) {
        if (_cellBudget <= 0) {
          return (content: content, maxCol: maxCol, truncated: true);
        }
        _cellBudget--;
        _put(cells, col + i, rowIndex, valueType, styleName, formula, text);
        if (col + i > maxCol) maxCol = col + i;
      }
      if (primary == 1) {
        if ((cs > 1 || rs > 1) && merges.length < limits.maxMergedRanges) {
          merges.add(
            MergeRange(
              minCol: col,
              minRow: rowIndex,
              maxCol: (col + cs - 1).clamp(col, maxColumns - 1),
              maxRow: rowIndex + (rs > 1 ? rs - 1 : 0),
            ),
          );
        }
        for (final a in c.descendants.whereType<XmlElement>()) {
          if (a.name.local != 'a') continue;
          final href = oAttr(a, 'href');
          if (href == null || href.isEmpty) continue;
          links.add(
            XlsxHyperlink(
              minCol: col,
              minRow: rowIndex,
              maxCol: col,
              maxRow: rowIndex,
              target: href.startsWith('#') ? null : href,
              location: href.startsWith('#') ? href.substring(1) : null,
              display: text,
            ),
          );
          break;
        }
      }
      // The covered cells that follow a spanned cell are elements of their
      // own and advance the column themselves.
      col += rep;
    }
    return (content: content, maxCol: maxCol, truncated: false);
  }

  void _put(
    Map<String, XlsxCell> cells,
    int col,
    int row,
    String? valueType,
    String? styleName,
    String? formula,
    String text,
  ) {
    cells['${CellRef.colToLetters(col)}${row + 1}'] = XlsxCell(
      ref: CellRef(col, row),
      col: col,
      row: row,
      type: 'inlineStr',
      inlineText: text,
      formula: formula,
      styleIndex: _xf(styleName, valueType),
    );
  }

  String _cellText(XmlElement c, String? valueType) {
    final paras = <String>[];
    for (final p in oKids(c)) {
      if (p.name.local == 'p' || p.name.local == 'h') paras.add(oPlainText(p));
    }
    var text = paras.join('\n');
    if (text.isNotEmpty || valueType == null) return text;
    switch (valueType) {
      case 'float' || 'currency':
        text = oAttr(c, 'value') ?? '';
      case 'percentage':
        final v = double.tryParse(oAttr(c, 'value') ?? '');
        text = v == null ? '' : '${_trim(v * 100)}%';
      case 'boolean':
        text = oAttr(c, 'boolean-value') == 'true' ? 'TRUE' : 'FALSE';
      case 'date':
        text = oAttr(c, 'date-value') ?? '';
      case 'time':
        text = oAttr(c, 'time-value') ?? '';
      case 'string':
        text = oAttr(c, 'string-value') ?? '';
    }
    return text;
  }

  static String _trim(double v) {
    final s = v.toStringAsFixed(6);
    return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
  }

  // ---- styles ---------------------------------------------------------------

  final Map<String, bool> _visibleCache = {};

  bool _visibleStyle(String? name) {
    if (name == null) return false;
    return _visibleCache.putIfAbsent(name, () {
      final cell = _styles.resolve('table-cell', name).cell;
      if (oColor(cell['background-color']) != null) return true;
      for (final k in const [
        'border',
        'border-top',
        'border-bottom',
        'border-left',
        'border-right',
      ]) {
        if (oBorder(cell[k]) != null) return true;
      }
      return false;
    });
  }

  final Map<String, int> _xfIndex = {};

  int _xf(String? styleName, String? valueType) {
    final numeric =
        valueType == 'float' ||
        valueType == 'percentage' ||
        valueType == 'currency' ||
        valueType == 'date' ||
        valueType == 'time';
    final cls = numeric ? 'n' : (valueType == 'boolean' ? 'b' : 's');
    final key = '${styleName ?? ''}|$cls';
    return _xfIndex.putIfAbsent(key, () {
      final r = _styles.resolve('table-cell', styleName);
      XlsxHorizontalAlign align;
      switch (r.paragraph['text-align']) {
        case 'center':
          align = XlsxHorizontalAlign.center;
        case 'end' || 'right':
          align = XlsxHorizontalAlign.right;
        case 'start' || 'left':
          align = XlsxHorizontalAlign.left;
        case 'justify':
          align = XlsxHorizontalAlign.justify;
        default:
          align = numeric
              ? XlsxHorizontalAlign.right
              : (valueType == 'boolean'
                    ? XlsxHorizontalAlign.center
                    : XlsxHorizontalAlign.general);
      }
      final vAlign = switch (r.cell['vertical-align']) {
        'top' => XlsxVerticalAlign.top,
        'middle' => XlsxVerticalAlign.center,
        _ => XlsxVerticalAlign.bottom,
      };
      XlsxBorderSide side(String s) {
        final raw = r.cell['border-$s'] ?? r.cell['border'];
        final b = oBorder(raw);
        if (b == null) return const XlsxBorderSide();
        // A line style word picks the style; otherwise the width does.
        final words = (raw ?? '').split(RegExp(r'\s+'));
        final XlsxBorderStyle style;
        if (words.contains('double')) {
          style = XlsxBorderStyle.double;
        } else if (words.contains('dotted')) {
          style = XlsxBorderStyle.dotted;
        } else if (words.any((w) => w.contains('dash'))) {
          style = XlsxBorderStyle.dashed;
        } else if (b.widthPt < 1.0) {
          style = XlsxBorderStyle.thin;
        } else if (b.widthPt < 2.0) {
          style = XlsxBorderStyle.medium;
        } else {
          style = XlsxBorderStyle.thick;
        }
        return XlsxBorderSide(style: style, color: b.color);
      }

      final fill = oColor(r.cell['background-color']);
      return _xfs.add(
        font: _font(r.text, styleName),
        fill: fill,
        border: XlsxBorder(
          left: side('left'),
          right: side('right'),
          top: side('top'),
          bottom: side('bottom'),
        ),
        xf: XlsxCellXf(
          hAlign: align,
          vAlign: vAlign,
          wrapText: r.cell['wrap-option'] == 'wrap',
          applyAlignment: true,
          textRotation: _rotation(r.cell['rotation-angle']),
          shrinkToFit: r.cell['shrink-to-fit'] == 'true',
        ),
      );
    });
  }

  XlsxFont _font(Map<String, String> t, String? styleName) {
    final size = oLength(t['font-size']) ?? 10;
    final weight = t['font-weight'];
    final ul = t['text-underline-style'];
    final lt = t['text-line-through-style'];
    return XlsxFont(
      name: _styles.fontFamily(t) ?? 'Liberation Sans',
      sizePt: size,
      bold: weight == 'bold' || (int.tryParse(weight ?? '') ?? 0) >= 600,
      italic: t['font-style'] == 'italic' || t['font-style'] == 'oblique',
      underline: ul != null && ul != 'none',
      strike: lt != null && lt != 'none',
      color: oColor(t['color']) ?? const Color(0xFF000000),
    );
  }
}

class _Col {
  _Col(this.min, this.max, this.defaultStyle);

  final int min;
  final int max;
  final String? defaultStyle;
}

/// Collects fonts, fills, borders and cell formats into an [XlsxStylesheet].
class _Xfs {
  final List<XlsxFont> _fonts = [const XlsxFont()];
  final List<XlsxFill> _fills = [
    const XlsxFill(),
    const XlsxFill(pattern: 'gray125', fgColor: Color(0xFFFFFFFF)),
  ];
  final List<XlsxBorder> _borders = [const XlsxBorder()];
  final List<XlsxCellXf> _xfs = [const XlsxCellXf()];
  final Map<String, int> _fontIdx = {};
  final Map<int, int> _fillIdx = {};

  void setDefaultFont(XlsxFont f) {
    _fonts[0] = f;
  }

  static String _fontKey(XlsxFont f) =>
      '${f.name}|${f.sizePt}|${f.bold}|${f.italic}|${f.underline}|${f.strike}|${f.color.toARGB32()}';

  int add({
    required XlsxFont font,
    required Color? fill,
    required XlsxBorder border,
    required XlsxCellXf xf,
  }) {
    final fk = _fontKey(font);
    final fontId = _fontIdx.putIfAbsent(fk, () {
      if (_fontKey(_fonts[0]) == fk) return 0;
      _fonts.add(font);
      return _fonts.length - 1;
    });
    var fillId = 0;
    if (fill != null) {
      fillId = _fillIdx.putIfAbsent(fill.toARGB32(), () {
        _fills.add(XlsxFill(pattern: 'solid', fgColor: fill, bgColor: fill));
        return _fills.length - 1;
      });
    }
    var borderId = 0;
    if (border.left.style != XlsxBorderStyle.none ||
        border.right.style != XlsxBorderStyle.none ||
        border.top.style != XlsxBorderStyle.none ||
        border.bottom.style != XlsxBorderStyle.none) {
      _borders.add(border);
      borderId = _borders.length - 1;
    }
    _xfs.add(
      XlsxCellXf(
        fontId: fontId,
        fillId: fillId,
        borderId: borderId,
        hAlign: xf.hAlign,
        vAlign: xf.vAlign,
        wrapText: xf.wrapText,
        applyAlignment: true,
        textRotation: xf.textRotation,
        shrinkToFit: xf.shrinkToFit,
      ),
    );
    return _xfs.length - 1;
  }

  XlsxStylesheet build() => XlsxStylesheet(
    fonts: _fonts,
    fills: _fills,
    borders: _borders,
    numFmts: const {},
    cellXfs: _xfs,
  );
}
