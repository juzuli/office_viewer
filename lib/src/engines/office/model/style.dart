import 'dart:ui';

/// Resolved character / run styling in points.
class ComputedRunStyle {
  const ComputedRunStyle({
    this.fontFamily = 'OV Sans',
    this.fontSizePt = 11,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.color = const Color(0xFF000000),
    this.strike = false,
    this.doubleStrike = false,
    this.highlight,
    this.letterSpacingPt = 0,
    this.smallCaps = false,
    this.allCaps = false,
    this.vertAlign = VertAlign.baseline,
    this.baselineShift = 0,
  });

  final String fontFamily;
  final double fontSizePt;
  final bool bold;
  final bool italic;
  final bool underline;
  final bool strike;

  /// `w:dstrike`: drawn as a double line-through.
  final bool doubleStrike;
  final Color color;

  /// Background behind the run (`w:highlight`, `w:shd`, DOC `sprmCHighlight`).
  final Color? highlight;

  /// Extra advance after every character (`w:spacing`), in points.
  final double letterSpacingPt;
  final bool smallCaps;

  /// Drawn in capitals; the text itself keeps its case (`a:rPr@cap="all"`).
  final bool allCaps;
  final VertAlign vertAlign;

  /// How far a super/subscript run is moved, as a fraction of the font size,
  /// positive upwards (`a:rPr@baseline`). 0 uses the default for [vertAlign].
  final double baselineShift;

  ComputedRunStyle copyWith({
    String? fontFamily,
    double? fontSizePt,
    bool? bold,
    bool? italic,
    bool? underline,
    Color? color,
    bool? strike,
    double? letterSpacingPt,
    bool? smallCaps,
    bool? allCaps,
    VertAlign? vertAlign,
    double? baselineShift,
  }) => ComputedRunStyle(
    fontFamily: fontFamily ?? this.fontFamily,
    fontSizePt: fontSizePt ?? this.fontSizePt,
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    underline: underline ?? this.underline,
    color: color ?? this.color,
    strike: strike ?? this.strike,
    doubleStrike: doubleStrike,
    highlight: highlight,
    letterSpacingPt: letterSpacingPt ?? this.letterSpacingPt,
    smallCaps: smallCaps ?? this.smallCaps,
    allCaps: allCaps ?? this.allCaps,
    vertAlign: vertAlign ?? this.vertAlign,
    baselineShift: baselineShift ?? this.baselineShift,
  );
}

/// Baseline shift of a run (`w:vertAlign`, DOC `sprmCIss`, ODF
/// `style:text-position`).
enum VertAlign { baseline, superscript, subscript }

/// How text lines up at a tab stop.
enum TabAlign { left, center, right, decimal }

/// What fills the gap a tab leaves.
enum TabLeader { none, dot, hyphen, underscore }

/// A custom tab stop, measured from the left edge of the text area.
class TabStop {
  const TabStop(
    this.posPt, [
    this.align = TabAlign.left,
    this.leader = TabLeader.none,
  ]);

  final double posPt;
  final TabAlign align;
  final TabLeader leader;
}

/// Resolved paragraph styling.
class ComputedParaStyle {
  const ComputedParaStyle({
    this.alignment = TextAlign.left,
    this.lineSpacingMultiple = 1.15,
    this.lineSpacingExactPt,
    this.spaceBeforePt = 0,
    this.spaceAfterPt = 0,
    this.indentLeftPt = 0,
    this.indentRightPt = 0,
    this.indentFirstPt = 0,
    this.contextualSpacing = false,
    this.borderBottomColor,
    this.borderBottomWidthPt = 0,
    this.borderBottomSpacePt = 0,
    this.tabs = const [],
    this.defaultTabPt = 36,
    this.rtl = false,
  });

  final TextAlign alignment;

  /// For `lineRule=auto`: multiplier of font size (240 twips = 1.0).
  final double lineSpacingMultiple;

  /// For `lineRule=exact` / `atLeast`: absolute line box height in points.
  final double? lineSpacingExactPt;
  final double spaceBeforePt;
  final double spaceAfterPt;
  final double indentLeftPt;
  final double indentRightPt;
  final double indentFirstPt;
  final bool contextualSpacing;
  final Color? borderBottomColor;
  final double borderBottomWidthPt;
  final double borderBottomSpacePt;

  /// Custom tab stops, ascending by position. Past the last one (or with none)
  /// tabs advance to the next multiple of [defaultTabPt].
  final List<TabStop> tabs;
  final double defaultTabPt;

  /// Right-to-left paragraph (`w:bidi`, DOC `sprmPFBiDi`, ODF
  /// `style:writing-mode="rl-tb"`). [alignment] is already physical (left /
  /// right), the readers mirror it.
  final bool rtl;

  ComputedParaStyle copyWith({
    TextAlign? alignment,
    double? lineSpacingMultiple,
    double? spaceBeforePt,
    double? spaceAfterPt,
    double? indentLeftPt,
    double? indentRightPt,
    double? indentFirstPt,
    List<TabStop>? tabs,
    bool? rtl,
  }) => ComputedParaStyle(
    alignment: alignment ?? this.alignment,
    lineSpacingMultiple: lineSpacingMultiple ?? this.lineSpacingMultiple,
    lineSpacingExactPt: lineSpacingExactPt,
    spaceBeforePt: spaceBeforePt ?? this.spaceBeforePt,
    spaceAfterPt: spaceAfterPt ?? this.spaceAfterPt,
    indentLeftPt: indentLeftPt ?? this.indentLeftPt,
    indentRightPt: indentRightPt ?? this.indentRightPt,
    indentFirstPt: indentFirstPt ?? this.indentFirstPt,
    contextualSpacing: contextualSpacing,
    borderBottomColor: borderBottomColor,
    borderBottomWidthPt: borderBottomWidthPt,
    borderBottomSpacePt: borderBottomSpacePt,
    tabs: tabs ?? this.tabs,
    defaultTabPt: defaultTabPt,
    rtl: rtl ?? this.rtl,
  );
}
