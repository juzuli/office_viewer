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
    this.evenHeaderRelId,
    this.evenFooterRelId,
    this.titlePage = false,
    this.evenAndOdd = false,
    this.breakType = DocSectionType.nextPage,
    this.columns = const DocColumns(),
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

  /// Header and footer of even-numbered pages (used when [evenAndOdd]).
  final String? evenHeaderRelId;
  final String? evenFooterRelId;

  /// `w:titlePg`: the section's first page uses the first-page header/footer.
  final bool titlePage;

  /// `w:evenAndOddHeaders` (document-wide): even pages use the even header.
  final bool evenAndOdd;

  /// How the section starts (`w:type`).
  final DocSectionType breakType;
  final DocColumns columns;

  /// This section with even/odd headers switched on.
  DocSection withEvenAndOdd() => DocSection.withMargins(
    pageWidthPt: pageWidthPt,
    pageHeightPt: pageHeightPt,
    contentLeftPt: contentLeftPt,
    contentTopPt: contentTopPt,
    contentRightPt: contentRightPt,
    contentBottomPt: contentBottomPt,
    headerDistancePt: headerDistancePt,
    footerDistancePt: footerDistancePt,
    headerRelId: headerRelId,
    footerRelId: footerRelId,
    firstHeaderRelId: firstHeaderRelId,
    firstFooterRelId: firstFooterRelId,
    evenHeaderRelId: evenHeaderRelId,
    evenFooterRelId: evenFooterRelId,
    titlePage: titlePage,
    evenAndOdd: true,
    breakType: breakType,
    columns: columns,
  );

  double get contentWidthPt => pageWidthPt - contentLeftPt - contentRightPt;

  double get contentHeightPt => pageHeightPt - contentTopPt - contentBottomPt;
}

/// `w:sectPr/w:type`: where the section starts.
enum DocSectionType { nextPage, continuous, evenPage, oddPage }

/// A column of a multi-column section.
class DocColumn {
  const DocColumn(this.widthPt, this.spacePt);

  final double widthPt;

  /// Gap after the column.
  final double spacePt;
}

/// `w:cols`: equal columns ([count] and [spacingPt]) or explicit [columns].
class DocColumns {
  const DocColumns({
    this.count = 1,
    this.spacingPt = 36,
    this.separator = false,
    this.columns = const [],
  });

  final int count;
  final double spacingPt;

  /// A rule between the columns (`w:sep`).
  final bool separator;

  /// Unequal columns (`w:equalWidth="0"`); empty for equal columns.
  final List<DocColumn> columns;

  int get effectiveCount => columns.isNotEmpty ? columns.length : count;

  /// Left offsets and widths of the columns inside a text area [width] wide.
  List<(double, double)> layout(double width) {
    final n = effectiveCount;
    if (n <= 1) return [(0, width)];
    if (columns.isNotEmpty) {
      var total =
          columns.fold<double>(0, (a, c) => a + c.widthPt) +
          columns.take(n - 1).fold<double>(0, (a, c) => a + c.spacePt);
      final scale = total > width ? width / total : 1.0;
      var x = 0.0;
      final out = <(double, double)>[];
      for (var i = 0; i < n; i++) {
        final w = columns[i].widthPt * scale;
        out.add((x, w));
        x += w + columns[i].spacePt * scale;
      }
      total = 0;
      return out;
    }
    final gap = spacingPt;
    final w = (width - gap * (n - 1)) / n;
    if (w < 24) return [(0, width)];
    return [for (var i = 0; i < n; i++) (i * (w + gap), w)];
  }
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
    this.textBox,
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

  /// A text box (`wps:txbx`) drawn at this point.
  final DocTextBox? textBox;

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
    textBox: textBox,
  );

  bool get hasContent =>
      textBox != null ||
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
    this.float,
  });

  final DocImagePlacement placement;
  final double widthPt;
  final double heightPt;

  /// Where an anchored image sits and how text wraps it.
  final DocFloat? float;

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
    this.float,
  });

  final DocImagePlacement placement;
  final double widthPt;
  final double heightPt;
  final DocFloat? float;

  /// The chart, parsed once.
  final ChartModel model;
  final DocWrapType wrap;
  final double offsetLeftPt;
  final double offsetTopPt;
}

enum DocWrapType { none, square, topBottom }

/// What an anchored object's position is measured from.
enum DocRelFrom { page, margin, column, paragraph }

/// `wp:align` of an anchored object.
enum DocFloatAlign { none, start, center, end }

/// `wp:anchor`: position, wrap and spacing of a floating object. `wrapTight`
/// and `wrapThrough` are read as [DocWrapType.square].
class DocFloat {
  const DocFloat({
    this.relH = DocRelFrom.column,
    this.offsetH = 0,
    this.alignH = DocFloatAlign.none,
    this.relV = DocRelFrom.paragraph,
    this.offsetV = 0,
    this.alignV = DocFloatAlign.none,
    this.wrap = DocWrapType.none,
    this.behindDoc = false,
    this.distLeft = 9,
    this.distRight = 9,
    this.distTop = 0,
    this.distBottom = 0,
  });

  final DocRelFrom relH;
  final double offsetH;
  final DocFloatAlign alignH;
  final DocRelFrom relV;
  final double offsetV;
  final DocFloatAlign alignV;
  final DocWrapType wrap;
  final bool behindDoc;
  final double distLeft;
  final double distRight;
  final double distTop;
  final double distBottom;
}

/// A text box: a rectangle (optionally filled and outlined) holding blocks.
class DocTextBox {
  const DocTextBox({
    required this.widthPt,
    required this.heightPt,
    required this.blocks,
    this.float,
    this.fill,
    this.lineColor,
    this.lineWidthPt = 0.75,
    this.insetLeftPt = 7.2,
    this.insetTopPt = 3.6,
    this.insetRightPt = 7.2,
    this.insetBottomPt = 3.6,
  });

  final double widthPt;
  final double heightPt;
  final List<DocBodyBlock> blocks;

  /// Null for an inline text box.
  final DocFloat? float;
  final Color? fill;
  final Color? lineColor;
  final double lineWidthPt;
  final double insetLeftPt;
  final double insetTopPt;
  final double insetRightPt;
  final double insetBottomPt;
}
