import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import 'cell_ref.dart';
import 'xlsx_conditional.dart';
import 'xlsx_styles.dart';

/// Single parsed worksheet cell.
class XlsxCell {
  const XlsxCell({
    required this.ref,
    required this.col,
    required this.row,
    this.rawValue,
    this.type,
    this.styleIndex,
    this.formula,
    this.inlineText,
  });

  final CellRef ref;
  final int col;
  final int row;
  final String? rawValue;

  /// OOXML `t` attribute: b, d, e, inlineStr, n, s, str.
  final String? type;
  final int? styleIndex;
  final String? formula;
  final String? inlineText;
}

class XlsxColumnWidth {
  const XlsxColumnWidth({
    required this.minCol,
    required this.maxCol,
    required this.width,
    this.hidden = false,
    this.customWidth = false,
  });

  final int minCol;
  final int maxCol;
  final double width;
  final bool hidden;
  final bool customWidth;
}

class XlsxRowHeight {
  const XlsxRowHeight({
    required this.row,
    required this.heightPt,
    this.hidden = false,
    this.customHeight = false,
  });

  final int row;
  final double heightPt;
  final bool hidden;
  final bool customHeight;
}

/// A hyperlink over a cell range (0-based, inclusive). [target] is an external
/// URL or file path, [location] an in-workbook reference (`Sheet2!A1`);
/// either may be null but not both.
@immutable
class XlsxHyperlink {
  const XlsxHyperlink({
    required this.minCol,
    required this.minRow,
    required this.maxCol,
    required this.maxRow,
    this.target,
    this.location,
    this.display,
  });

  final int minCol;
  final int minRow;
  final int maxCol;
  final int maxRow;
  final String? target;
  final String? location;
  final String? display;
}

/// Chart anchored on a worksheet via `xdr:oneCellAnchor` / `twoCellAnchor`.
@immutable
class XlsxFloatingChart {
  const XlsxFloatingChart({
    required this.fromCol,
    required this.fromRow,
    required this.colOffPt,
    required this.rowOffPt,
    required this.widthPt,
    required this.heightPt,
    required this.chartXml,
    this.toCol,
    this.toRow,
    this.toColOffPt = 0,
    this.toRowOffPt = 0,
  });

  /// `xdr:to` of a two-cell anchor (the size then follows the real column
  /// widths and row heights); null for one-cell anchors.
  final int? toCol;
  final int? toRow;
  final double toColOffPt;
  final double toRowOffPt;

  /// 0-based anchor column / row (`xdr:from`).
  final int fromCol;
  final int fromRow;
  final double colOffPt;
  final double rowOffPt;
  final double widthPt;
  final double heightPt;
  final String chartXml;
}

/// Where a floating object sits on a sheet: a two-cell anchor
/// (`xdr:from`/`xdr:to`), a one-cell anchor (`xdr:from` + size) or an absolute
/// position. Offsets and sizes are in points.
@immutable
class XlsxAnchor {
  const XlsxAnchor({
    this.fromCol = 0,
    this.fromRow = 0,
    this.colOffPt = 0,
    this.rowOffPt = 0,
    this.toCol,
    this.toRow,
    this.toColOffPt = 0,
    this.toRowOffPt = 0,
    this.widthPt = 0,
    this.heightPt = 0,
    this.absolute = false,
    this.fromColFrac = 0,
    this.fromRowFrac = 0,
    this.toColFrac = 0,
    this.toRowFrac = 0,
  });

  /// Offsets as fractions of the cell (legacy XLS anchors: 1/1024 of the
  /// column width, 1/256 of the row height), added to the point offsets.
  final double fromColFrac;
  final double fromRowFrac;
  final double toColFrac;
  final double toRowFrac;

  final int fromCol;
  final int fromRow;
  final double colOffPt;
  final double rowOffPt;
  final int? toCol;
  final int? toRow;
  final double toColOffPt;
  final double toRowOffPt;

  /// Size of one-cell and absolute anchors.
  final double widthPt;
  final double heightPt;

  /// `xdr:absoluteAnchor`: [colOffPt] / [rowOffPt] are the position from the
  /// sheet's top-left corner.
  final bool absolute;
}

/// A picture (`xdr:pic`) on a worksheet.
@immutable
class XlsxPicture {
  const XlsxPicture({required this.anchor, required this.imagePath, this.crop});

  final XlsxAnchor anchor;

  /// The image part inside the package.
  final String imagePath;

  /// `a:srcRect` as fractions of the image (left, top, right, bottom).
  final (double, double, double, double)? crop;
}

/// A shape with optional text (`xdr:sp`) on a worksheet.
@immutable
class XlsxDrawnShape {
  const XlsxDrawnShape({
    required this.anchor,
    this.geometry = 'rect',
    this.fill,
    this.line,
    this.lineWidthPt = 1,
    this.text = '',
    this.textColor,
    this.fontSizePt = 11,
    this.bold = false,
    this.align = 'l',
    this.vAlign = 't',
    this.clipText = false,
  });

  final XlsxAnchor anchor;

  /// `rect`, `roundRect` or `ellipse`; other presets draw as `rect`.
  final String geometry;
  final Color? fill;
  final Color? line;
  final double lineWidthPt;
  final String text;
  final Color? textColor;
  final double fontSizePt;
  final bool bold;

  /// `l`, `ctr` or `r`.
  final String align;

  /// `t`, `ctr` or `b`.
  final String vAlign;

  /// Text past the box is cut off (`vertOverflow` is `clip` or `ellipsis`).
  final bool clipText;
}

@immutable
class XlsxSheet {
  const XlsxSheet({
    required this.index,
    required this.name,
    required this.partPath,
    required this.usedRange,
    required this.cells,
    required this.merges,
    required this.columnWidths,
    required this.rowHeights,
    this.charts = const [],
    this.truncated = false,
    this.hyperlinks = const [],
    this.showGridLines = true,
    this.frozenRows = 0,
    this.frozenCols = 0,
    this.hidden = false,
    this.conditionalFormats = const [],
    this.pictures = const [],
    this.shapes = const [],
  });

  final int index;
  final String name;
  final String partPath;
  final CellRange usedRange;
  final Map<String, XlsxCell> cells;
  final List<MergeRange> merges;
  final List<XlsxColumnWidth> columnWidths;
  final List<XlsxRowHeight> rowHeights;
  final List<XlsxFloatingChart> charts;
  final bool truncated;

  /// Cell hyperlinks (filled by the legacy XLS reader; the OOXML parser does
  /// not read `<hyperlinks>` yet).
  final List<XlsxHyperlink> hyperlinks;

  /// Whether the sheet shows its gridlines.
  final bool showGridLines;

  /// Rows / columns frozen at the top / left (0 = no freeze).
  final int frozenRows;
  final int frozenCols;

  /// A hidden sheet. Readers leave hidden sheets out of
  /// [XlsxWorkbook.sheets] unless asked to keep them.
  final bool hidden;

  /// `conditionalFormatting` blocks (XLSX only).
  final List<XlsxCondFormat> conditionalFormats;

  /// Pictures and text shapes of the sheet's drawing.
  final List<XlsxPicture> pictures;
  final List<XlsxDrawnShape> shapes;

  String cellKey(int col, int row) => '${CellRef.colToLetters(col)}${row + 1}';
}

/// A parsed workbook: the IR every spreadsheet reader produces (OOXML today,
/// the legacy XLS reader in P5; see `DocxDocument` for the seam). The engine
/// turns each sheet into a sendable `XlsxSheetIndex` in the worker.
@immutable
class XlsxWorkbook {
  const XlsxWorkbook({
    required this.sheets,
    required this.styles,
    required this.sharedStrings,
    required this.date1904,
    required this.warnings,
    this.themeXml,
    this.media = const {},
  });

  /// Images of readers whose container is not a zip (legacy XLS), by the
  /// package path the pictures refer to.
  final Map<String, Uint8List> media;

  final List<XlsxSheet> sheets;
  final XlsxStylesheet styles;
  final List<String> sharedStrings;
  final bool date1904;
  final List<String> warnings;
  final String? themeXml;
}
