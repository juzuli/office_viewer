import 'dart:ui';

import '../drawing/shapes.dart';
import '../../model/style.dart';
import '../../model/path_data.dart';
import 'pptx_master_styles.dart';

/// Intermediate representation for a parsed PPTX deck.
///
/// Part of the reader seam (see `DocxDocument`): the OOXML parser and the
/// legacy PPT reader (P5) both produce [PptxSlide] / [PptxShapeNode]s, and
/// `PptxLayout` turns a merged slide into a sendable `SlideContent`. Pictures
/// carry a part path, never bytes.
class PptxDocument {
  PptxDocument({
    required this.slideSize,
    required this.slides,
    required this.theme,
    this.warnings = const [],
  });

  final Size slideSize;
  final List<PptxSlide> slides;
  final PptxThemeParts theme;
  final List<String> warnings;
}

class PptxThemeParts {
  PptxThemeParts({this.themeXml, this.colorSchemeXml, this.fontSchemeXml});

  final String? themeXml;
  final String? colorSchemeXml;
  final String? fontSchemeXml;
}

class PptxSlide {
  PptxSlide({
    required this.index,
    required this.partPath,
    required this.size,
    required this.shapes,
    this.backgroundFill,
    this.layoutPartPath,
    this.masterPartPath,
    this.layoutShapes = const [],
    this.masterShapes = const [],
    this.masterStyles = PptxMasterStyles.defaults,
    this.name,
    this.underlay = const [],
  });

  final int index;
  final String partPath;
  final Size size;
  final List<PptxShapeNode> shapes;

  /// The slide's background (own, else layout's, else master's): solid,
  /// gradient or picture. Null: white.
  final ShapeFill? backgroundFill;
  final String? layoutPartPath;
  final String? masterPartPath;
  final List<PptxShapeNode> layoutShapes;
  final List<PptxShapeNode> masterShapes;
  final PptxMasterStyles masterStyles;
  final String? name;

  /// Non-placeholder shapes of the master and the layout (logos, bars),
  /// painted under [shapes]. Empty when `showMasterSp="0"` hides them.
  final List<PptxShapeNode> underlay;
}

sealed class PptxShapeNode {
  const PptxShapeNode({
    required this.transform,
    this.placeholderType,
    this.placeholderIdx,
  });

  final ShapeTransform transform;
  final String? placeholderType;
  final int? placeholderIdx;
}

/// A freeform (`a:custGeom`): paths in their own coordinate space.
class PptxCustomGeometry {
  const PptxCustomGeometry(this.paths);

  final List<PptxGeomPath> paths;
}

/// One `a:path` of a custom geometry. [path] is in a `0..width` by
/// `0..height` space; the shape scales it to its own extent.
class PptxGeomPath {
  const PptxGeomPath({
    required this.path,
    required this.width,
    required this.height,
    this.fill = true,
    this.stroke = true,
  });

  final PathData path;
  final double width;
  final double height;

  /// False when the path has `fill="none"`.
  final bool fill;

  /// False when the path has `stroke="0"`.
  final bool stroke;
}

class PptxShape extends PptxShapeNode {
  PptxShape({
    required super.transform,
    super.placeholderType,
    super.placeholderIdx,
    this.presetGeometry,
    this.adjustValues = const {},
    this.fill,
    this.outline,
    this.textBody,
    this.hidden = false,
    this.hyperlink,
    this.customGeometry,
    this.styleFontColor,
    this.fillStated = false,
    this.isConnector = false,
  });

  /// Shape-level hyperlink (`a:hlinkClick` on the shape's `cNvPr`): an
  /// external URL, `#name` for a named location or `#slide:N` for a slide
  /// jump. Null when the shape is not a link.
  String? hyperlink;

  final String? presetGeometry;
  final Map<String, double> adjustValues;
  final ShapeFill? fill;
  final ShapeOutline? outline;
  final PptxTextBody? textBody;
  final bool hidden;

  /// `a:custGeom`; wins over [presetGeometry] when set.
  final PptxCustomGeometry? customGeometry;

  /// The text colour of the shape's `p:style/a:fontRef` (applied to runs
  /// that state no colour of their own).
  final Color? styleFontColor;

  /// True when the shape's own `spPr` states a fill (including `noFill`), so
  /// a layout placeholder's fill must not replace the absent [fill].
  final bool fillStated;

  /// A connector (`p:cxnSp`): a line from the top-left to the bottom-right
  /// corner of its box (flips mirror it).
  final bool isConnector;
}

class PptxPicture extends PptxShapeNode {
  PptxPicture({
    required super.transform,
    required this.imagePartPath,
    super.placeholderType,
    super.placeholderIdx,
    this.srcCrop,
    this.presetGeometry,
    this.adjustValues = const {},
    this.outline,
  });

  final String imagePartPath;

  /// `a:srcRect` as fractions of the source (`l, t, r, b`).
  final ({double l, double t, double r, double b})? srcCrop;

  /// A non-rectangular crop shape (`ellipse`, `roundRect`, …), or null.
  final String? presetGeometry;
  final Map<String, double> adjustValues;
  final ShapeOutline? outline;
}

class PptxGroup extends PptxShapeNode {
  PptxGroup({
    required super.transform,
    required this.children,
    super.placeholderType,
    super.placeholderIdx,
  });

  final List<PptxShapeNode> children;
}

/// Inline DrawingML table from `p:graphicFrame` / `a:tbl`.
class PptxTable extends PptxShapeNode {
  PptxTable({
    required super.transform,
    required this.columnWidthsPt,
    required this.rows,
    this.firstRow = false,
    this.bandRow = false,
    this.lastRow = false,
    this.firstCol = false,
    this.lastCol = false,
    this.bandCol = false,
    this.styleId,
    this.style,
  });

  final List<double> columnWidthsPt;
  final List<PptxTableRow> rows;

  /// From `a:tblPr/@firstRow` — style header row.
  final bool firstRow;

  /// From `a:tblPr/@bandRow` — zebra-stripe body rows.
  final bool bandRow;
  final bool lastRow;
  final bool firstCol;
  final bool lastCol;
  final bool bandCol;

  /// Built-in / custom table style GUID when present.
  final String? styleId;

  /// The resolved style (theme colours applied), or null.
  final PptxTableStyle? style;
}

class PptxTableRow {
  PptxTableRow({required this.heightPt, required this.cells});

  final double heightPt;
  final List<PptxTableCell> cells;
}

class PptxTableCell {
  PptxTableCell({
    required this.text,
    this.style = const ComputedRunStyle(),
    this.fill,
    this.noFill = false,
    this.body,
    this.gridSpan = 1,
    this.rowSpan = 1,
    this.hMerge = false,
    this.vMerge = false,
    this.borderLeft,
    this.borderTop,
    this.borderRight,
    this.borderBottom,
    this.marginLeftPt,
    this.marginTopPt,
    this.marginRightPt,
    this.marginBottomPt,
    this.anchor,
  });

  final String text;
  final ComputedRunStyle style;

  /// Explicit `a:tcPr/a:solidFill` when present.
  final Color? fill;

  /// `a:tcPr/a:noFill`: no fill even where the table style has one.
  final bool noFill;

  /// The cell text with its paragraphs and runs.
  final PptxTextBody? body;

  /// Columns / rows this cell spans (`gridSpan` / `rowSpan`).
  final int gridSpan;
  final int rowSpan;

  /// Continuation of a merged cell to the left (`hMerge`) or above
  /// (`vMerge`): not drawn on its own.
  final bool hMerge;
  final bool vMerge;

  /// Explicit borders (`lnL` …); a width of 0 means "no line".
  final ShapeOutline? borderLeft;
  final ShapeOutline? borderTop;
  final ShapeOutline? borderRight;
  final ShapeOutline? borderBottom;

  /// `marL` … of `a:tcPr`, or null for the default (7.2 pt / 3.6 pt).
  final double? marginLeftPt;
  final double? marginTopPt;
  final double? marginRightPt;
  final double? marginBottomPt;

  /// `t`, `ctr` or `b`.
  final String? anchor;
}

/// One part (`wholeTbl`, `firstRow`, `band1H`, …) of a table style.
class PptxTableStylePart {
  const PptxTableStylePart({
    this.fill,
    this.bold,
    this.textColor,
    this.left,
    this.right,
    this.top,
    this.bottom,
    this.insideH,
    this.insideV,
  });

  final Color? fill;
  final bool? bold;
  final Color? textColor;
  final ShapeOutline? left;
  final ShapeOutline? right;
  final ShapeOutline? top;
  final ShapeOutline? bottom;
  final ShapeOutline? insideH;
  final ShapeOutline? insideV;
}

/// A table style with theme colours resolved, parts keyed by their element
/// name (`wholeTbl`, `band1H`, `band2H`, `band1V`, `band2V`, `lastCol`,
/// `firstCol`, `lastRow`, `firstRow`, `seCell`, `swCell`, `neCell`, `nwCell`).
class PptxTableStyle {
  const PptxTableStyle(this.parts);

  final Map<String, PptxTableStylePart> parts;
}

/// Chart frame referencing chart part XML (cached values).
class PptxChart extends PptxShapeNode {
  PptxChart({
    required super.transform,
    required this.chartXml,
    this.titleFallback,
  });

  final String chartXml;
  final String? titleFallback;
}

/// The paragraph (and default character) properties one level of a list
/// style, or one `a:pPr`, states. Every field is null / false when the
/// element does not state it, so the inheritance can tell "unset" from set.
class PptxLevelProps {
  const PptxLevelProps({
    this.align,
    this.marLeftPt,
    this.indentPt,
    this.lineSpacingPct,
    this.lineSpacingPt,
    this.spaceBeforePct,
    this.spaceBeforePt,
    this.spaceAfterPct,
    this.spaceAfterPt,
    this.bullet,
    this.bulletNone = false,
    this.autoNumber,
    this.autoNumberStart,
    this.bulletColor,
    this.bulletSizePct,
    this.bulletFont,
    this.run,
    this.runExplicit = RunExplicit.none,
  });

  static const PptxLevelProps empty = PptxLevelProps();

  final TextAlign? align;

  /// `marL`: where the text starts (points).
  final double? marLeftPt;

  /// `indent`: first line relative to `marL` (negative = hanging).
  final double? indentPt;

  /// `lnSpc`: a multiple of the line height (`spcPct`) or exact points.
  final double? lineSpacingPct;
  final double? lineSpacingPt;

  /// `spcBef` / `spcAft`: percent of the font size or points.
  final double? spaceBeforePct;
  final double? spaceBeforePt;
  final double? spaceAfterPct;
  final double? spaceAfterPt;

  /// `buChar/@char`, `buNone`, `buAutoNum/@type` (+ `startAt`).
  final String? bullet;
  final bool bulletNone;
  final String? autoNumber;
  final int? autoNumberStart;
  final Color? bulletColor;
  final double? bulletSizePct;
  final String? bulletFont;

  /// The `a:defRPr` and which of its properties are stated.
  final ComputedRunStyle? run;
  final RunExplicit runExplicit;

  /// True when it states nothing at all.
  bool get isEmpty =>
      align == null &&
      marLeftPt == null &&
      indentPt == null &&
      lineSpacingPct == null &&
      lineSpacingPt == null &&
      spaceBeforePct == null &&
      spaceBeforePt == null &&
      spaceAfterPct == null &&
      spaceAfterPt == null &&
      bullet == null &&
      !bulletNone &&
      autoNumber == null &&
      run == null;
}

/// Which character properties a run (or a list-style default) states
/// itself, as opposed to leaving them to be inherited from the layout /
/// master. `PptxInheritance` only fills the properties that are **not**
/// explicit, so an explicit 18 pt or black is never mistaken for "unset".
class RunExplicit {
  const RunExplicit({
    this.size = false,
    this.color = false,
    this.family = false,
    this.bold = false,
    this.caps = false,
    this.spacing = false,
    this.baseline = false,
  });

  /// Nothing stated: every property may be inherited.
  static const RunExplicit none = RunExplicit();

  /// Everything stated: a run whose style a reader has already resolved
  /// (legacy PPT, ODP) and that inheritance must leave alone.
  static const RunExplicit all = RunExplicit(
    size: true,
    color: true,
    family: true,
    bold: true,
    caps: true,
    spacing: true,
    baseline: true,
  );

  final bool size;
  final bool color;
  final bool family;
  final bool bold;

  /// `cap`: all capitals or small capitals.
  final bool caps;

  /// `spc`: letter spacing.
  final bool spacing;

  /// `baseline`: superscript or subscript.
  final bool baseline;

  RunExplicit merge(RunExplicit o) => RunExplicit(
    size: size || o.size,
    color: color || o.color,
    family: family || o.family,
    bold: bold || o.bold,
    caps: caps || o.caps,
    spacing: spacing || o.spacing,
    baseline: baseline || o.baseline,
  );
}

class PptxTextBody {
  PptxTextBody({
    required this.paragraphs,
    this.listStyleRun,
    this.listStyleAlign,
    this.listStyleExplicit = RunExplicit.all,
    this.props = const PptxBodyProps(),
    this.levels = const {},
  });

  final List<PptxParagraph> paragraphs;

  /// Defaults from `a:lstStyle/a:lvl1pPr` when present (layout placeholders).
  final ComputedRunStyle? listStyleRun;
  final TextAlign? listStyleAlign;

  /// Which of [listStyleRun]'s properties the list style really states.
  final RunExplicit listStyleExplicit;

  /// `a:bodyPr` settings (insets, anchor, wrap, autofit, vertical text).
  final PptxBodyProps props;

  /// `a:lstStyle/a:lvlNpPr` by 0-based level.
  final Map<int, PptxLevelProps> levels;
}

/// How text sits in its shape (`a:bodyPr`); null means "not stated" so a
/// layout placeholder's value can be inherited.
class PptxBodyProps {
  const PptxBodyProps({
    this.leftPt,
    this.topPt,
    this.rightPt,
    this.bottomPt,
    this.anchor,
    this.wrap,
    this.autofit = PptxAutofit.none,
    this.fontScale = 1.0,
    this.lineSpacingReduction = 0.0,
    this.vert,
    this.anchorCenter,
    this.verticalOverflow,
  });

  final double? leftPt;
  final double? topPt;
  final double? rightPt;
  final double? bottomPt;

  /// `t`, `ctr`, `b` (or `just` / `dist`, treated as top).
  final String? anchor;

  /// False for `wrap="none"`; null when not stated.
  final bool? wrap;
  final PptxAutofit autofit;

  /// `normAutofit/@fontScale` as a fraction (`0.925`).
  final double fontScale;

  /// `normAutofit/@lnSpcReduction` as a fraction (`0.1`).
  final double lineSpacingReduction;

  /// `vert` attribute (`vert`, `vert270`, `eaVert`, ...), or null.
  final String? vert;

  /// `anchorCtr`: the text block is centred horizontally. Null inherits.
  final bool? anchorCenter;

  /// `vertOverflow`: `overflow` (the default), `clip` or `ellipsis`.
  final String? verticalOverflow;

  bool get isEmpty =>
      leftPt == null &&
      topPt == null &&
      rightPt == null &&
      bottomPt == null &&
      anchor == null &&
      wrap == null &&
      autofit == PptxAutofit.none &&
      vert == null &&
      verticalOverflow == null;

  /// This body's own values over [base]'s.
  PptxBodyProps over(PptxBodyProps? base) {
    if (base == null) return this;
    return PptxBodyProps(
      leftPt: leftPt ?? base.leftPt,
      topPt: topPt ?? base.topPt,
      rightPt: rightPt ?? base.rightPt,
      bottomPt: bottomPt ?? base.bottomPt,
      anchor: anchor ?? base.anchor,
      wrap: wrap ?? base.wrap,
      autofit: autofit != PptxAutofit.none ? autofit : base.autofit,
      fontScale: autofit != PptxAutofit.none ? fontScale : base.fontScale,
      lineSpacingReduction: autofit != PptxAutofit.none
          ? lineSpacingReduction
          : base.lineSpacingReduction,
      vert: vert ?? base.vert,
      anchorCenter: anchorCenter ?? base.anchorCenter,
      verticalOverflow: verticalOverflow ?? base.verticalOverflow,
    );
  }
}

enum PptxAutofit { none, shrink, resizeShape }

class PptxParagraph {
  PptxParagraph({
    required this.runs,
    this.style = const ComputedParaStyle(),
    this.bullet,
    this.level = 0,
    this.resolved = false,
    this.props = PptxLevelProps.empty,
    this.continuation = false,
    this.bulletColor,
    this.bulletSizePct,
    this.bulletFont,
  });

  final List<PptxTextRun> runs;
  final ComputedParaStyle style;

  /// Optional bullet glyph inherited from master body style.
  final String? bullet;

  /// True when a reader (legacy PPT, ODP) has already resolved alignment,
  /// indents and bullet: `PptxInheritance` leaves the paragraph alone.
  final bool resolved;

  /// What the paragraph's own `a:pPr` states (the rest is inherited).
  final PptxLevelProps props;

  /// A paragraph that continues the previous one after an `a:br` line
  /// break: no bullet and no spacing before it.
  final bool continuation;

  /// How the bullet is drawn when it differs from the text (`buClr`,
  /// `buSzPct`, `buFont`).
  final Color? bulletColor;
  final double? bulletSizePct;
  final String? bulletFont;

  /// OOXML `a:pPr/@lvl` (0-based nesting level).
  final int level;
}

class PptxTextRun {
  PptxTextRun({
    required this.text,
    this.style = const ComputedRunStyle(),
    this.link,
    this.explicit = RunExplicit.all,
    this.field,
  });

  final String text;
  final ComputedRunStyle style;

  /// The character properties [style] states itself; the rest are inherited
  /// from the layout / master (see [RunExplicit]).
  final RunExplicit explicit;

  /// `a:fld/@type` (`slidenum`, `datetime1`, ...) when the run is a field.
  final String? field;

  /// Run-level hyperlink target (same encoding as `PptxShape.hyperlink`).
  String? link;
}
