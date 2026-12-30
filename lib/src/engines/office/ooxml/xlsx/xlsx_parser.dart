import 'dart:ui' show Color;

import 'package:xml/xml.dart';

import '../../../../errors.dart';
import '../../limits.dart';
import '../opc/package_reader.dart';
import '../opc/relationships.dart';
import '../theme/color.dart';
import '../theme/theme.dart';
import 'cell_ref.dart';
import 'xlsx_conditional.dart';
import 'xlsx_models.dart';
import 'xlsx_styles.dart';

const _officeDocumentRel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument';
const _stylesRel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles';
const _sharedStringsRel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings';
const _themeRel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme';
const _drawingRel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/drawing';
const _chartRel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart';

/// Parse an XLSX package into a [XlsxWorkbook] (visible sheets only).
class XlsxParser {
  const XlsxParser();

  static const double defaultColWidth = 8.43;
  static const double defaultRowHeightPt = 15.0;
  static const double _emuPerPt = 12700;

  XlsxWorkbook parse(PackageReader package) {
    final warnings = List<String>.from(package.warnings);
    final rootRels = package.rootRelationships();
    final officeRel = rootRels.items
        .where((r) => r.type == _officeDocumentRel)
        .firstOrNull;
    if (officeRel == null) {
      warnings.add('Missing officeDocument relationship');
      return XlsxWorkbook(
        sheets: const [],
        styles: XlsxStylesheet.empty,
        sharedStrings: const [],
        date1904: false,
        warnings: warnings,
      );
    }

    final workbookPath = _resolveTarget('', officeRel.target);
    final workbookXml = package.readPartUtf8(workbookPath);
    if (workbookXml == null) {
      warnings.add('Missing workbook part: $workbookPath');
      return XlsxWorkbook(
        sheets: const [],
        styles: XlsxStylesheet.empty,
        sharedStrings: const [],
        date1904: false,
        warnings: warnings,
      );
    }

    final wbRels = package.relationshipsForPart(workbookPath);
    var date1904 = false;
    final sheetEntries = <_SheetEntry>[];

    try {
      final doc = XmlDocument.parse(workbookXml);
      XmlElement? workbook;
      for (final el in doc.descendants.whereType<XmlElement>()) {
        if (el.name.local == 'workbook') {
          workbook = el;
          break;
        }
      }
      if (workbook != null) {
        for (final child in workbook.childElements) {
          if (child.name.local == 'workbookPr') {
            date1904 =
                child.getAttribute('date1904') == '1' ||
                child.getAttribute('date1904') == 'true';
          }
          if (child.name.local == 'sheets') {
            var idx = 0;
            for (final sheet in child.childElements) {
              if (sheet.name.local != 'sheet') continue;
              final state = sheet.getAttribute('state');
              if (state == 'hidden' || state == 'veryHidden') continue;
              final name = sheet.getAttribute('name') ?? 'Sheet${idx + 1}';
              final rid = _relationshipId(sheet);
              if (rid == null) {
                warnings.add('Sheet missing relationship id: $name');
                continue;
              }
              final rel = wbRels.byId(rid);
              if (rel == null) {
                warnings.add('Unresolved sheet rel $rid for $name');
                continue;
              }
              final part = _resolveTarget(workbookPath, rel.target);
              sheetEntries.add(
                _SheetEntry(index: idx, name: name, partPath: part),
              );
              idx++;
            }
          }
        }
      }
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('workbook.xml parse failed: $e');
    }

    String? themeXml;
    ThemeColorScheme theme = ThemeColorScheme.defaults;
    ThemeFontScheme fonts = ThemeFontScheme.defaults;
    for (final rel in wbRels.items) {
      if (rel.type == _themeRel) {
        final themePath = _resolveTarget(workbookPath, rel.target);
        themeXml = package.readPartUtf8(themePath);
        if (themeXml != null) {
          theme = ThemeColorScheme.parse(themeXml);
          fonts = ThemeFontScheme.parse(themeXml);
        }
        break;
      }
    }

    XlsxStylesheet styles = XlsxStylesheet.empty;
    for (final rel in wbRels.items) {
      if (rel.type == _stylesRel) {
        final path = _resolveTarget(workbookPath, rel.target);
        styles = XlsxStylesheet.parse(
          package.readPartUtf8(path),
          theme: theme,
          warnings: warnings,
        );
        break;
      }
    }
    styles = _applyThemeFonts(styles, fonts);

    List<String> sharedStrings = const [];
    for (final rel in wbRels.items) {
      if (rel.type == _sharedStringsRel) {
        final path = _resolveTarget(workbookPath, rel.target);
        sharedStrings = _parseSharedStrings(
          package.readPartUtf8(path),
          warnings,
        );
        break;
      }
    }

    final limits = package.limits;
    final sheets = <XlsxSheet>[];
    for (final entry in sheetEntries) {
      final sheet = _parseSheet(
        package,
        entry,
        limits,
        warnings,
        ThemeColorResolver(theme),
      );
      if (sheet != null) sheets.add(sheet);
    }

    if (sheets.isEmpty && sheetEntries.isEmpty) {
      warnings.add('No visible worksheets found');
    }

    return XlsxWorkbook(
      sheets: sheets,
      styles: styles,
      sharedStrings: sharedStrings,
      date1904: date1904,
      warnings: warnings,
      themeXml: themeXml,
    );
  }

  static XlsxStylesheet _applyThemeFonts(
    XlsxStylesheet styles,
    ThemeFontScheme fonts,
  ) {
    if (styles.fonts.isEmpty) return styles;
    final updated = [
      for (final f in styles.fonts)
        f.name == 'Calibri' || f.name.isEmpty
            ? XlsxFont(
                name: fonts.minorLatin,
                sizePt: f.sizePt,
                bold: f.bold,
                italic: f.italic,
                underline: f.underline,
                strike: f.strike,
                color: f.color,
              )
            : f,
    ];
    return styles.copyWith(fonts: updated);
  }

  static List<String> _parseSharedStrings(String? xml, List<String> warnings) {
    if (xml == null || xml.isEmpty) return const [];
    final out = <String>[];
    try {
      final doc = XmlDocument.parse(xml);
      for (final si in doc.descendants.whereType<XmlElement>()) {
        if (si.name.local != 'si') continue;
        final buf = StringBuffer();
        for (final t in si.descendants.whereType<XmlElement>()) {
          if (t.name.local == 't') {
            buf.write(t.innerText);
          }
        }
        out.add(buf.toString());
      }
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('sharedStrings parse failed: $e');
    }
    return out;
  }

  static XlsxSheet? _parseSheet(
    PackageReader package,
    _SheetEntry entry,
    ResourceLimits limits,
    List<String> warnings,
    ThemeColorResolver colors,
  ) {
    final xml = package.readPartUtf8(entry.partPath);
    if (xml == null) {
      warnings.add('Missing worksheet: ${entry.partPath}');
      return null;
    }

    var usedRange = const CellRange(minCol: 0, minRow: 0, maxCol: 0, maxRow: 0);
    CellRange? populated;
    final cells = <String, XlsxCell>{};
    final merges = <MergeRange>[];
    final colWidths = <XlsxColumnWidth>[];
    final rowHeights = <XlsxRowHeight>[];
    var cellCount = 0;
    var truncated = false;
    String? drawingRid;
    final hyperlinks = <XlsxHyperlink>[];
    var showGridLines = true;
    var frozenRows = 0;
    var frozenCols = 0;
    final cfBlocks = <XmlElement>[];

    try {
      final doc = XmlDocument.parse(xml);
      XmlElement? sheetData;
      XmlElement? mergeCellsEl;
      XmlElement? colsEl;
      XmlElement? hyperlinksEl;
      XmlElement? sheetViewsEl;

      for (final el in doc.descendants.whereType<XmlElement>()) {
        switch (el.name.local) {
          case 'sheetData':
            sheetData = el;
          case 'mergeCells':
            mergeCellsEl = el;
          case 'cols':
            colsEl ??= el;
          case 'drawing':
            drawingRid ??= _relationshipId(el);
          case 'hyperlinks':
            hyperlinksEl ??= el;
          case 'sheetViews':
            sheetViewsEl ??= el;
          case 'conditionalFormatting':
            cfBlocks.add(el);
        }
      }

      // The first view decides: gridlines and frozen panes.
      final view = sheetViewsEl?.childElements
          .where((e) => e.name.local == 'sheetView')
          .firstOrNull;
      if (view != null) {
        final grid = view.getAttribute('showGridLines');
        if (grid == '0' || grid == 'false') showGridLines = false;
        for (final pane in view.childElements) {
          if (pane.name.local != 'pane') continue;
          final state = pane.getAttribute('state');
          if (state == 'frozen' || state == 'frozenSplit') {
            frozenCols = _splitCount(pane.getAttribute('xSplit'));
            frozenRows = _splitCount(pane.getAttribute('ySplit'));
          }
          break;
        }
      }

      if (hyperlinksEl != null) {
        _parseHyperlinks(package, entry.partPath, hyperlinksEl, hyperlinks);
      }

      // `dimension` is advisory and often bogus (e.g. A1:XFD1048576), so the
      // used range is derived from the cells and merges actually present.

      if (colsEl != null) {
        for (final col in colsEl.childElements) {
          if (col.name.local != 'col') continue;
          final min = (int.tryParse(col.getAttribute('min') ?? '') ?? 1) - 1;
          final max =
              (int.tryParse(col.getAttribute('max') ?? '') ?? min + 1) - 1;
          final width =
              double.tryParse(col.getAttribute('width') ?? '') ??
              defaultColWidth;
          colWidths.add(
            XlsxColumnWidth(
              minCol: min,
              maxCol: max,
              width: width,
              hidden: _isTrue(col.getAttribute('hidden')),
              customWidth: col.getAttribute('customWidth') == '1',
            ),
          );
        }
      }

      if (mergeCellsEl != null) {
        for (final mc in mergeCellsEl.childElements) {
          if (mc.name.local != 'mergeCell') continue;
          if (merges.length >= limits.maxMergedRanges) {
            throw limitBreach(
              'maxMergedRanges',
              merges.length + 1,
              limits.maxMergedRanges,
              'Worksheet "${entry.name}" merged ranges',
            );
          }
          final range = CellRange.parseRef(mc.getAttribute('ref'));
          if (range == null) continue;
          populated = _growRange(populated, range.minCol, range.minRow);
          populated = _growRange(populated, range.maxCol, range.maxRow);
          merges.add(
            MergeRange(
              minCol: range.minCol,
              minRow: range.minRow,
              maxCol: range.maxCol,
              maxRow: range.maxRow,
            ),
          );
        }
      }

      if (sheetData != null) {
        // Rows without `r` follow the previous row; cells without `r` follow
        // the previous cell in the row.
        var nextRowIdx = 0;
        for (final row in sheetData.childElements) {
          if (row.name.local != 'row') continue;
          final rowAttr = int.tryParse(row.getAttribute('r') ?? '');
          final rowIdx = rowAttr != null ? rowAttr - 1 : nextRowIdx;
          if (rowIdx < 0) continue;
          nextRowIdx = rowIdx + 1;

          final ht = double.tryParse(row.getAttribute('ht') ?? '');
          final rowHidden = _isTrue(row.getAttribute('hidden'));
          if (ht != null || rowHidden) {
            rowHeights.add(
              XlsxRowHeight(
                row: rowIdx,
                heightPt: ht ?? defaultRowHeightPt,
                hidden: rowHidden,
                customHeight: row.getAttribute('customHeight') == '1',
              ),
            );
          }

          var nextColIdx = 0;

          for (final c in row.childElements) {
            if (c.name.local != 'c') continue;

            if (cellCount >= limits.maxTableCells) {
              throw limitBreach(
                'maxTableCells',
                cellCount + 1,
                limits.maxTableCells,
                'Worksheet "${entry.name}" cells',
              );
            }

            final refStr = c.getAttribute('r');
            CellRef ref;
            int col;
            int rowNum;
            if (refStr != null) {
              final parsed = CellRef.parse(refStr);
              if (parsed == null) continue;
              ref = parsed;
              col = parsed.col;
              rowNum = parsed.row;
            } else {
              col = nextColIdx;
              rowNum = rowIdx;
              ref = CellRef(col, rowNum);
            }
            nextColIdx = col + 1;

            populated = _growRange(populated, col, rowNum);

            String? v;
            String? formula;
            String? inlineText;
            for (final child in c.childElements) {
              switch (child.name.local) {
                case 'v':
                  v = child.innerText;
                case 'f':
                  formula = child.innerText;
                case 'is':
                  for (final t in child.descendants.whereType<XmlElement>()) {
                    if (t.name.local == 't') inlineText = t.innerText;
                  }
              }
            }

            final styleIndex = int.tryParse(c.getAttribute('s') ?? '');
            final type = c.getAttribute('t');

            final cell = XlsxCell(
              ref: ref,
              col: col,
              row: rowNum,
              rawValue: v,
              type: type,
              styleIndex: styleIndex,
              formula: formula,
              inlineText: inlineText,
            );
            cells[refStr ?? '${CellRef.colToLetters(col)}${rowNum + 1}'] = cell;
            cellCount++;
          }
        }
      }
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('Sheet ${entry.name} parse failed: $e');
    }
    usedRange = populated ?? usedRange;

    final drawing = drawingRid == null
        ? null
        : _parseSheetDrawing(
            package,
            entry.partPath,
            drawingRid,
            colors,
            warnings,
          );
    final charts = drawing?.charts ?? const <XlsxFloatingChart>[];

    return XlsxSheet(
      index: entry.index,
      name: entry.name,
      partPath: entry.partPath,
      usedRange: usedRange,
      cells: cells,
      merges: merges,
      columnWidths: colWidths,
      rowHeights: rowHeights,
      charts: charts,
      truncated: truncated,
      hyperlinks: hyperlinks,
      showGridLines: showGridLines,
      frozenRows: frozenRows,
      frozenCols: frozenCols,
      pictures: drawing?.pictures ?? const [],
      shapes: drawing?.shapes ?? const [],
      conditionalFormats: parseConditionalFormats(
        cfBlocks,
        (el) => XlsxStylesheet.colorOf(el, colors, const Color(0xFF000000)),
      ),
    );
  }

  /// A pane split as a line count (frozen panes split at whole rows/columns).
  static int _splitCount(String? raw) {
    final v = double.tryParse(raw ?? '');
    if (v == null || v.isNaN || v < 0) return 0;
    return v.floor().clamp(0, 1 << 20);
  }

  /// `<hyperlinks>`: an external target through the sheet's relationships
  /// (`r:id`) and/or an in-workbook `location` (`Sheet2!A1`).
  static void _parseHyperlinks(
    PackageReader package,
    String sheetPath,
    XmlElement el,
    List<XlsxHyperlink> out,
  ) {
    Relationships? rels;
    for (final h in el.childElements) {
      if (h.name.local != 'hyperlink') continue;
      if (out.length >= 10000) break;
      final range = CellRange.parseRef(h.getAttribute('ref'));
      if (range == null) continue;
      String? target;
      final rid = _relationshipId(h);
      if (rid != null) {
        rels ??= package.relationshipsForPart(sheetPath);
        final r = rels.byId(rid);
        if (r != null && r.external) target = r.target;
      }
      final location = h.getAttribute('location');
      if (target == null && (location == null || location.isEmpty)) continue;
      out.add(
        XlsxHyperlink(
          minCol: range.minCol,
          minRow: range.minRow,
          maxCol: range.maxCol,
          maxRow: range.maxRow,
          target: target,
          location: location == null || location.isEmpty ? null : location,
          display: h.getAttribute('display'),
        ),
      );
    }
  }

  static CellRange _growRange(CellRange? current, int col, int row) =>
      CellRange.grow(current, col, row);

  static bool _isTrue(String? v) => v == '1' || v == 'true';

  /// The drawing of a sheet: charts, pictures and text shapes.
  static ({
    List<XlsxFloatingChart> charts,
    List<XlsxPicture> pictures,
    List<XlsxDrawnShape> shapes,
  })
  _parseSheetDrawing(
    PackageReader package,
    String sheetPath,
    String drawingRid,
    ThemeColorResolver colors,
    List<String> warnings,
  ) {
    const none = (
      charts: <XlsxFloatingChart>[],
      pictures: <XlsxPicture>[],
      shapes: <XlsxDrawnShape>[],
    );
    final sheetRels = package.relationshipsForPart(sheetPath);
    final drawingRel = sheetRels.byId(drawingRid);
    if (drawingRel == null || drawingRel.type != _drawingRel) {
      warnings.add('Unresolved drawing $drawingRid on $sheetPath');
      return none;
    }
    final drawingPath = _resolveTarget(sheetPath, drawingRel.target);
    final drawingXml = package.readPartUtf8(drawingPath);
    if (drawingXml == null) {
      warnings.add('Missing drawing part $drawingPath');
      return none;
    }

    final drawingRels = package.relationshipsForPart(drawingPath);
    final charts = <XlsxFloatingChart>[];
    final pictures = <XlsxPicture>[];
    final shapes = <XlsxDrawnShape>[];
    try {
      final doc = XmlDocument.parse(drawingXml);
      for (final el in doc.descendants.whereType<XmlElement>()) {
        final local = el.name.local;
        if (local != 'oneCellAnchor' &&
            local != 'twoCellAnchor' &&
            local != 'absoluteAnchor') {
          continue;
        }
        // `mc:AlternateContent` repeats the anchor in its Fallback.
        if (el.ancestors.whereType<XmlElement>().any(
          (a) => a.name.local == 'Fallback',
        )) {
          continue;
        }
        final anchor = _parseAnchor(el);
        if (anchor == null) continue;
        XmlElement? content;
        for (final c in el.childElements) {
          switch (c.name.local) {
            case 'graphicFrame' || 'pic' || 'sp':
              content = c;
          }
        }
        if (content == null) continue;
        switch (content.name.local) {
          case 'graphicFrame':
            final chart = _parseChartFrame(
              el,
              anchor,
              package,
              drawingPath,
              drawingRels,
              warnings,
            );
            if (chart != null) charts.add(chart);
          case 'pic':
            final pic = _parsePicture(
              content,
              anchor,
              drawingPath,
              drawingRels,
            );
            if (pic != null && pictures.length < 2000) pictures.add(pic);
          case 'sp':
            final shape = _parseShape(content, anchor, colors);
            if (shape != null && shapes.length < 2000) shapes.add(shape);
        }
      }
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('Drawing parse failed ($drawingPath): $e');
    }
    return (charts: charts, pictures: pictures, shapes: shapes);
  }

  static double _emu(XmlElement? e, String name) =>
      (double.tryParse(
            e?.childElements
                    .where((n) => n.name.local == name)
                    .firstOrNull
                    ?.innerText
                    .trim() ??
                '',
          ) ??
          0) /
      _emuPerPt;

  /// `from`/`to`/`ext`/`pos` of an anchor element.
  static XlsxAnchor? _parseAnchor(XmlElement el) {
    XmlElement? from, to, ext, pos;
    for (final c in el.childElements) {
      switch (c.name.local) {
        case 'from':
          from = c;
        case 'to':
          to = c;
        case 'ext':
          ext = c;
        case 'pos':
          pos = c;
      }
    }
    double extent(String a) =>
        (double.tryParse(ext?.getAttribute(a) ?? '') ?? 0) / _emuPerPt;
    int? idx(XmlElement? e, String n) => int.tryParse(
      e?.childElements
              .where((x) => x.name.local == n)
              .firstOrNull
              ?.innerText
              .trim() ??
          '',
    );
    if (el.name.local == 'absoluteAnchor') {
      return XlsxAnchor(
        absolute: true,
        colOffPt:
            (double.tryParse(pos?.getAttribute('x') ?? '') ?? 0) / _emuPerPt,
        rowOffPt:
            (double.tryParse(pos?.getAttribute('y') ?? '') ?? 0) / _emuPerPt,
        widthPt: extent('cx'),
        heightPt: extent('cy'),
      );
    }
    final fromCol = idx(from, 'col'), fromRow = idx(from, 'row');
    if (fromCol == null || fromRow == null) return null;
    return XlsxAnchor(
      fromCol: fromCol,
      fromRow: fromRow,
      colOffPt: _emu(from, 'colOff'),
      rowOffPt: _emu(from, 'rowOff'),
      toCol: to == null ? null : idx(to, 'col'),
      toRow: to == null ? null : idx(to, 'row'),
      toColOffPt: _emu(to, 'colOff'),
      toRowOffPt: _emu(to, 'rowOff'),
      widthPt: extent('cx'),
      heightPt: extent('cy'),
    );
  }

  static XlsxFloatingChart? _parseChartFrame(
    XmlElement anchorEl,
    XlsxAnchor anchor,
    PackageReader package,
    String drawingPath,
    Relationships drawingRels,
    List<String> warnings,
  ) {
    String? chartRid;
    for (final el in anchorEl.descendants.whereType<XmlElement>()) {
      if (el.name.local != 'chart') continue;
      chartRid = _relationshipId(el);
      if (chartRid != null) break;
    }
    if (chartRid == null) return null;
    final rel = drawingRels.byId(chartRid);
    if (rel == null || rel.type != _chartRel) {
      warnings.add('Unresolved chart $chartRid in $drawingPath');
      return null;
    }
    final chartPath = _resolveTarget(drawingPath, rel.target);
    final chartXml = package.readPartUtf8(chartPath);
    if (chartXml == null) {
      warnings.add('Missing chart part $chartPath');
      return null;
    }
    // Sizes of anchors without an extent use the default cell sizes; the
    // sheet index re-resolves two-cell anchors against the real axes.
    const maxDigitWidthPt = 7 * (72 / 96);
    const colPaddingPt = 5 * (72 / 96);
    const colPt = defaultColWidth * maxDigitWidthPt + colPaddingPt;
    const rowPt = defaultRowHeightPt;
    var w = anchor.widthPt, h = anchor.heightPt;
    final toCol = anchor.toCol, toRow = anchor.toRow;
    if ((w <= 0 || h <= 0) && toCol != null && toRow != null) {
      w =
          (toCol - anchor.fromCol) * colPt -
          anchor.colOffPt +
          anchor.toColOffPt;
      h =
          (toRow - anchor.fromRow) * rowPt -
          anchor.rowOffPt +
          anchor.toRowOffPt;
    }
    if (w <= 0) w = colPt * 6;
    if (h <= 0) h = rowPt * 10;
    return XlsxFloatingChart(
      fromCol: anchor.fromCol,
      fromRow: anchor.fromRow,
      colOffPt: anchor.colOffPt,
      rowOffPt: anchor.rowOffPt,
      widthPt: w,
      heightPt: h,
      chartXml: chartXml,
      toCol: toCol,
      toRow: toRow,
      toColOffPt: anchor.toColOffPt,
      toRowOffPt: anchor.toRowOffPt,
    );
  }

  static XlsxPicture? _parsePicture(
    XmlElement pic,
    XlsxAnchor anchor,
    String drawingPath,
    Relationships drawingRels,
  ) {
    XmlElement? blip, srcRect;
    for (final el in pic.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'blip') blip ??= el;
      if (el.name.local == 'srcRect') srcRect ??= el;
    }
    if (blip == null) return null;
    String? embed;
    for (final a in blip.attributes) {
      if (a.name.local == 'embed') embed = a.value;
    }
    if (embed == null) return null;
    final rel = drawingRels.byId(embed);
    if (rel == null || rel.external) return null;
    double frac(String n) =>
        ((double.tryParse(srcRect?.getAttribute(n) ?? '') ?? 0) / 100000).clamp(
          0.0,
          0.95,
        );
    final l = frac('l'), t = frac('t'), r = frac('r'), b = frac('b');
    return XlsxPicture(
      anchor: anchor,
      imagePath: _resolveTarget(drawingPath, rel.target),
      crop: l + t + r + b > 0 ? (l, t, r, b) : null,
    );
  }

  static XlsxDrawnShape? _parseShape(
    XmlElement sp,
    XlsxAnchor anchor,
    ThemeColorResolver colors,
  ) {
    XmlElement? spPr, txBody;
    for (final c in sp.childElements) {
      if (c.name.local == 'spPr') spPr = c;
      if (c.name.local == 'txBody') txBody = c;
    }
    Color? colorIn(XmlElement? holder) {
      if (holder == null) return null;
      for (final c in holder.childElements) {
        if (c.name.local != 'solidFill') continue;
        return colors.resolveColorElement(const {}, [
          for (final k in c.childElements)
            XmlColorChild(
              name: k.name.local,
              attrs: {for (final a in k.attributes) a.name.local: a.value},
              children: [
                for (final m in k.childElements)
                  XmlColorChild(
                    name: m.name.local,
                    attrs: {
                      for (final a in m.attributes) a.name.local: a.value,
                    },
                  ),
              ],
            ),
        ]);
      }
      return null;
    }

    final fill = colorIn(spPr);
    XmlElement? ln;
    for (final c in spPr?.childElements ?? const <XmlElement>[]) {
      if (c.name.local == 'ln') ln = c;
    }
    final line = colorIn(ln);
    final lw = double.tryParse(ln?.getAttribute('w') ?? '');
    final prst = spPr?.childElements
        .where((e) => e.name.local == 'prstGeom')
        .firstOrNull
        ?.getAttribute('prst');

    final text = StringBuffer();
    Color? textColor;
    var size = 11.0;
    var bold = false;
    var align = 'l';
    if (txBody != null) {
      var firstPara = true;
      for (final p in txBody.childElements) {
        if (p.name.local != 'p') continue;
        if (!firstPara) text.write('\n');
        firstPara = false;
        for (final el in p.childElements) {
          if (el.name.local == 'pPr') {
            align = el.getAttribute('algn') ?? align;
          }
          if (el.name.local == 'r' || el.name.local == 'fld') {
            for (final k in el.childElements) {
              if (k.name.local == 't') text.write(k.innerText);
              if (k.name.local == 'rPr') {
                final sz = double.tryParse(k.getAttribute('sz') ?? '');
                if (sz != null) size = sz / 100;
                if (k.getAttribute('b') == '1') bold = true;
                textColor ??= colorIn(k);
              }
            }
          }
        }
      }
    }
    var vAlign = 't';
    final body = txBody?.childElements
        .where((e) => e.name.local == 'bodyPr')
        .firstOrNull;
    switch (body?.getAttribute('anchor')) {
      case 'ctr':
        vAlign = 'ctr';
      case 'b':
        vAlign = 'b';
    }
    // A shape that neither fills, strokes nor says anything draws nothing.
    if (fill == null && line == null && text.isEmpty) return null;
    return XlsxDrawnShape(
      anchor: anchor,
      geometry: switch (prst) {
        'ellipse' => 'ellipse',
        'roundRect' => 'roundRect',
        _ => 'rect',
      },
      fill: fill,
      line: line,
      lineWidthPt: lw == null ? 1 : lw / _emuPerPt,
      text: text.toString(),
      textColor: textColor,
      fontSizePt: size,
      bold: bold,
      align: align,
      vAlign: vAlign,
      clipText: const {
        'clip',
        'ellipsis',
      }.contains(body?.getAttribute('vertOverflow')),
    );
  }

  /// Resolve an OPC relationship [target] relative to [sourcePart].
  ///
  /// Targets that begin with `/` are package-absolute (ECMA-376).
  static String _resolveTarget(String sourcePart, String target) {
    var t = target.replaceAll('\\', '/');
    if (t.startsWith('/')) {
      while (t.startsWith('/')) {
        t = t.substring(1);
      }
      return t.toLowerCase();
    }
    final baseDir = sourcePart.contains('/')
        ? sourcePart.substring(0, sourcePart.lastIndexOf('/'))
        : '';
    final parts = <String>[];
    if (baseDir.isNotEmpty) parts.addAll(baseDir.split('/'));
    for (final seg in t.split('/')) {
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else if (seg != '.' && seg.isNotEmpty) {
        parts.add(seg);
      }
    }
    return parts.join('/').toLowerCase();
  }
}

class _SheetEntry {
  const _SheetEntry({
    required this.index,
    required this.name,
    required this.partPath,
  });

  final int index;
  final String name;
  final String partPath;
}

String? _relationshipId(XmlElement el) {
  for (final attr in el.attributes) {
    if (attr.name.local == 'id' && attr.name.prefix == 'r') {
      return attr.value;
    }
    if (attr.name.qualified == 'r:id') return attr.value;
  }
  return el.getAttribute('r:id');
}

extension _FirstOrNull<E> on Iterable<E> {
  E? get firstOrNull {
    final it = iterator;
    if (!it.moveNext()) return null;
    return it.current;
  }
}
