import 'dart:ui';

import '../../model/style.dart';
import '../drawing/charts/chart_model.dart';
import '../theme/theme.dart';
import 'docx_numbering.dart';
import 'docx_styles.dart';

/// Parsed DOCX document (logical model, points for layout-ready sizes).
///
/// **The IR seam.** This model, [PptxDocument] (with its slides) and
/// `XlsxWorkbook` are the stable contract between *readers* and the rest of the
/// Office engine. The OOXML parsers produce them today; the legacy readers
/// (DOC, PPT, XLS, P5) and the text readers must produce the same types, and
/// nothing downstream (pagination, slide layout, the sheet index) knows which
/// reader ran. The IR is plain sendable data (no `dart:ui` objects other than
/// `Color`/`Rect`/`Size`), is built in the worker isolate and is handed to the
/// UI isolate only for DOCX (which paginates there). Images are referenced by
/// package part path and charts are parsed models, so the IR never carries
/// bytes or XML.
class DocxDocument {
  const DocxDocument({
    required this.body,
    required this.sections,
    required this.styles,
    required this.numbering,
    required this.theme,
    this.headers = const {},
    this.footers = const {},
    this.footnotes = const [],
    this.endnotes = const [],
    this.warnings = const [],
    this.mediaByRelId = const {},
  });

  final List<DocBodyBlock> body;
  final List<DocSection> sections;
  final DocxStyleSheet styles;
  final DocxNumbering numbering;
  final OfficeTheme theme;
  final Map<String, DocHeaderFooter> headers;
  final Map<String, DocHeaderFooter> footers;
  final List<DocFootnote> footnotes;

  /// Endnotes, printed after the last body content.
  final List<DocFootnote> endnotes;
  final List<String> warnings;

  /// Relationship id → image part path (from document part rels). The bytes
  /// are read lazily at render time, never carried in the IR.
  final Map<String, String> mediaByRelId;
}

sealed class DocBodyBlock {
  const DocBodyBlock();
}

class DocParagraph extends DocBodyBlock {
  DocParagraph({
    required this.runs,
    this.pStyleId,
    this.paraStyle = const ComputedParaStyle(),
    this.numId,
    this.ilvl,
    this.pageBreakBefore = false,
    this.isList = false,
    this.listLabel,
    this.outlineLevel,
    this.bookmarks = const [],
  });

  final List<DocRun> runs;
  final String? pStyleId;
  ComputedParaStyle paraStyle;
  final int? numId;
  final int? ilvl;
  final bool pageBreakBefore;
  bool isList;
  String? listLabel;

  /// 0-based outline level when the paragraph is a heading (`w:outlineLvl`
  /// through the style chain, or a built-in `heading N` style); else null.
  final int? outlineLevel;

  /// Names of the bookmarks that start in this paragraph.
  final List<String> bookmarks;

  /// The visible text of the paragraph (runs and field results).
  String get plainText {
    final b = StringBuffer();
    for (final r in runs) {
      if (r.text.isNotEmpty) {
        b.write(r.text);
      } else if (r.field != null) {
        b.write(r.field!.fallback);
      } else if (r.tab) {
        b.write(' ');
      }
    }
    return b.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

class DocTable extends DocBodyBlock {
  const DocTable({
    required this.rows,
    this.columnWidthsPt = const [],
    this.borders = const DocTableBorders(),
    this.alignment = DocTableAlign.left,
    this.indentPt = 0,
    this.cellMargins,
    this.widthPct,
  });

  final List<DocTableRow> rows;
  final List<double> columnWidthsPt;
  final DocTableBorders borders;

  /// `w:tblPr/w:jc`: where a table narrower than the text area sits.
  final DocTableAlign alignment;

  /// `w:tblInd`: left indent of the table edge.
  final double indentPt;

  /// Default cell margins (`w:tblCellMar`); null = the Word defaults.
  final DocCellMargins? cellMargins;

  /// `w:tblW w:type="pct"` as a fraction of the text width (1 = 100 %).
  final double? widthPct;
}

enum DocTableAlign { left, center, right }

/// Cell padding in points (`w:tcMar` / `w:tblCellMar`); null sides inherit.
class DocCellMargins {
  const DocCellMargins({this.left, this.top, this.right, this.bottom});

  final double? left;
  final double? top;
  final double? right;
  final double? bottom;
}

class DocTableRow {
  const DocTableRow({
    required this.cells,
    this.heightPt,
    this.heightExact = false,
    this.isHeader = false,
    this.cantSplit = false,
  });

  final List<DocTableCell> cells;
  final double? heightPt;

  /// `w:trHeight w:hRule="exact"`: the row is exactly [heightPt] tall.
  final bool heightExact;

  /// `w:tblHeader`: repeated at the top of every page the table spans.
  final bool isHeader;

  /// `w:cantSplit`: never broken across pages.
  final bool cantSplit;
}

class DocTableCell {
  const DocTableCell({
    required this.blocks,
    this.gridSpan = 1,
    this.vMerge = DocVMerge.none,
    this.widthPt,
    this.shading,
    this.borders = const DocCellBorders(),
    this.verticalAlign = DocVerticalAlign.top,
    this.margins,
  });

  final List<DocBodyBlock> blocks;
  final int gridSpan;
  final DocVMerge vMerge;
  final double? widthPt;
  final Color? shading;
  final DocCellBorders borders;
  final DocVerticalAlign verticalAlign;

  /// `w:tcMar`, overriding the table's cell margins.
  final DocCellMargins? margins;
}

enum DocVMerge { none, restart, continue_ }

enum DocVerticalAlign { top, center, bottom }

class DocTableBorders {
  const DocTableBorders({
    this.top,
    this.left,
    this.bottom,
    this.right,
    this.insideH,
    this.insideV,
  });

  final DocBorder? top;
  final DocBorder? left;
  final DocBorder? bottom;
  final DocBorder? right;
  final DocBorder? insideH;
  final DocBorder? insideV;
}

class DocCellBorders {
  const DocCellBorders({this.top, this.left, this.bottom, this.right});

  final DocBorder? top;
  final DocBorder? left;
  final DocBorder? bottom;
  final DocBorder? right;
}

class DocBorder {
  const DocBorder({
    required this.color,
    this.widthPt = 0.5,
    this.style = DocBorderStyle.single,
  });

  final Color color;
  final double widthPt;
  final DocBorderStyle style;
}

enum DocBorderStyle { none, single, double_ }

/// Marks where a section ends (after the paragraph that holds its `w:sectPr`).
class DocSectionBreak extends DocBodyBlock {
  const DocSectionBreak(this.section);

  /// The properties of the section that **ends** here.
  final DocSection section;
}

class DocSection {
  const DocSection.withMargins({
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.contentLeftPt,
    required this.contentTopPt,
    required this.contentRightPt,
    required this.contentBottomPt,
    this.headerDistancePt = 36,
    this.footerDistancePt = 36,
    this.headerRelId,
    this.footerRelId,
    this.firstHeaderRelId,
    this.firstFooterRelId,
  });

  final double pageWidthPt;
  final double pageHeightPt;
  final double contentLeftPt;
  final double contentTopPt;
  final double contentRightPt;
  final double contentBottomPt;
  final double headerDistancePt;
  final double footerDistancePt;
  final String? headerRelId;
  final String? footerRelId;
  final String? firstHeaderRelId;
  final String? firstFooterRelId;

  double get contentWidthPt => pageWidthPt - contentLeftPt - contentRightPt;

  double get contentHeightPt => pageHeightPt - contentTopPt - contentBottomPt;
}

class DocHeaderFooter {
  const DocHeaderFooter({required this.blocks});

  final List<DocBodyBlock> blocks;
}

class DocFootnote {
  const DocFootnote({required this.id, required this.blocks});

  final String id;
  final List<DocBodyBlock> blocks;
}

class DocRun {
  const DocRun({
    this.text = '',
    this.style = const ComputedRunStyle(),
    this.image,
    this.chart,
    this.tab = false,
    this.brKind,
    this.field,
    this.link,
    this.footnoteId,
    this.endnoteId,
  });

  final String text;
  final ComputedRunStyle style;
  final DocImage? image;
  final DocChart? chart;
  final bool tab;

  /// null = no break; line, page, column.
  final DocBreakKind? brKind;
  final DocField? field;

  /// Hyperlink target: an external URL, or `#bookmark` for an anchor.
  final String? link;

  /// `w:footnoteReference` / `w:endnoteReference`: the id of the note this
  /// run marks. The mark text is the note's number, set by the paginator.
  final String? footnoteId;
  final String? endnoteId;

  DocRun withLink(String? target) => DocRun(
    text: text,
    style: style,
    image: image,
    chart: chart,
    tab: tab,
    brKind: brKind,
    field: field,
    link: target,
    footnoteId: footnoteId,
    endnoteId: endnoteId,
  );

  bool get hasContent =>
      footnoteId != null ||
      endnoteId != null ||
      text.isNotEmpty ||
      image != null ||
      chart != null ||
      tab ||
      brKind != null ||
      field != null;
}

enum DocBreakKind { line, page, column }

class DocField {
  const DocField({required this.instruction, this.fallback = ''});

  final String instruction;
  final String fallback;
}

enum DocImagePlacement { inline, anchor }

class DocImage {
  const DocImage({
    required this.placement,
    required this.widthPt,
    required this.heightPt,
    this.imagePath,
    this.wrap = DocWrapType.none,
    this.offsetLeftPt = 0,
    this.offsetTopPt = 0,
    this.behindDoc = false,
  });

  final DocImagePlacement placement;
  final double widthPt;
  final double heightPt;

  /// The image part path inside the package, or null when it is missing.
  final String? imagePath;
  final DocWrapType wrap;
  final double offsetLeftPt;
  final double offsetTopPt;
  final bool behindDoc;
}

/// Inline/floating OOXML chart (`c:chart`) embedded in a drawing.
class DocChart {
  const DocChart({
    required this.placement,
    required this.widthPt,
    required this.heightPt,
    required this.model,
    this.wrap = DocWrapType.none,
    this.offsetLeftPt = 0,
    this.offsetTopPt = 0,
  });

  final DocImagePlacement placement;
  final double widthPt;
  final double heightPt;

  /// The chart, parsed once.
  final ChartModel model;
  final DocWrapType wrap;
  final double offsetLeftPt;
  final double offsetTopPt;
}

enum DocWrapType { none, square, topBottom }
