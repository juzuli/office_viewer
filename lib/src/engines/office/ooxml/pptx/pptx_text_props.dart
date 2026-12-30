import 'dart:ui';

import 'package:xml/xml.dart';

import '../../model/style.dart';
import '../theme/color.dart';
import '../theme/theme.dart';
import '../xml/units.dart';
import 'pptx_ir.dart';

/// Parsing of DrawingML text properties shared by slides, layouts and masters:
/// `a:rPr` / `a:defRPr` (character) and `a:pPr` / `a:lvlNpPr` (paragraph).

TextAlign parseTextAlign(String? val) {
  switch (val) {
    case 'ctr':
      return TextAlign.center;
    case 'r':
      return TextAlign.right;
    case 'just':
    case 'justLow':
    case 'dist':
      return TextAlign.justify;
    default:
      return TextAlign.left;
  }
}

List<XmlColorChild> _children(XmlElement parent) => [
  for (final el in parent.childElements)
    XmlColorChild(
      name: el.name.local,
      attrs: {for (final a in el.attributes) a.name.local: a.value},
      children: _children(el),
    ),
];

/// The colour of a `solidFill` element.
Color? parseSolidFillColor(XmlElement solidFill, ThemeColorResolver colors) {
  final kids = _children(solidFill);
  if (kids.isEmpty) return null;
  return colors.resolveColorElement(const {}, kids);
}

/// A typeface name with theme references (`+mj-lt`, `+mn-lt`) resolved.
String resolveTypeface(
  String face,
  ThemeFontScheme fonts, {
  bool major = false,
}) {
  switch (face) {
    case '+mj-lt':
      return fonts.majorLatin;
    case '+mn-lt':
      return fonts.minorLatin;
    default:
      return face.startsWith('+')
          ? (major ? fonts.majorLatin : fonts.minorLatin)
          : face;
  }
}

/// The character properties [rPr] states over [base].
ComputedRunStyle parseRunProperties(
  XmlElement rPr,
  ThemeColorResolver colors,
  ComputedRunStyle base, {
  ThemeFontScheme? fonts,
  bool major = false,
}) {
  var fontSize = base.fontSizePt;
  var bold = base.bold;
  var italic = base.italic;
  var underline = base.underline;
  var strike = base.strike;
  var family = base.fontFamily;
  var color = base.color;
  var spacing = base.letterSpacingPt;
  var smallCaps = base.smallCaps;
  var allCaps = base.allCaps;
  var vertAlign = base.vertAlign;
  var shift = base.baselineShift;

  final sz = int.tryParse(rPr.getAttribute('sz') ?? '');
  if (sz != null) fontSize = sz / 100.0;
  final b = rPr.getAttribute('b');
  if (b != null) bold = b == '1' || b == 'true';
  final i = rPr.getAttribute('i');
  if (i != null) italic = i == '1' || i == 'true';
  final u = rPr.getAttribute('u');
  if (u != null) underline = u != 'none';
  final st = rPr.getAttribute('strike');
  if (st != null) strike = st != 'noStrike';
  final spc = int.tryParse(rPr.getAttribute('spc') ?? '');
  if (spc != null) spacing = spc / 100.0;
  final cap = rPr.getAttribute('cap');
  if (cap != null) {
    allCaps = cap == 'all';
    smallCaps = cap == 'small';
  }
  final baseline = _percentage(rPr.getAttribute('baseline'));
  if (baseline != null) {
    shift = baseline;
    vertAlign = baseline > 0
        ? VertAlign.superscript
        : baseline < 0
        ? VertAlign.subscript
        : VertAlign.baseline;
  }

  for (final child in rPr.childElements) {
    if (child.name.local == 'latin') {
      final face = child.getAttribute('typeface');
      if (face != null && face.isNotEmpty) {
        family = fonts == null
            ? face
            : resolveTypeface(face, fonts, major: major);
      }
    }
    if (child.name.local == 'solidFill') {
      final c = parseSolidFillColor(child, colors);
      if (c != null) color = c;
    }
  }

  return base.copyWith(
    fontFamily: family,
    fontSizePt: fontSize,
    bold: bold,
    italic: italic,
    underline: underline,
    strike: strike,
    color: color,
    letterSpacingPt: spacing,
    smallCaps: smallCaps,
    allCaps: allCaps,
    vertAlign: vertAlign,
    baselineShift: shift,
  );
}

/// `ST_Percentage` (thousandths of a percent, or `30%`) as a fraction.
double? _percentage(String? value) {
  if (value == null) return null;
  final percent = value.endsWith('%');
  final n = double.tryParse(
    percent ? value.substring(0, value.length - 1) : value,
  );
  return n == null ? null : n / (percent ? 100 : 100000);
}

/// Which character properties [rPr] states.
RunExplicit explicitOf(XmlElement rPr) {
  var hasFamily = false;
  var hasColor = false;
  for (final child in rPr.childElements) {
    if (child.name.local == 'latin' &&
        (child.getAttribute('typeface') ?? '').isNotEmpty) {
      hasFamily = true;
    }
    if (child.name.local == 'solidFill') hasColor = true;
  }
  return RunExplicit(
    size: int.tryParse(rPr.getAttribute('sz') ?? '') != null,
    bold: rPr.getAttribute('b') != null,
    family: hasFamily,
    color: hasColor,
    caps: rPr.getAttribute('cap') != null,
    spacing: int.tryParse(rPr.getAttribute('spc') ?? '') != null,
    baseline: _percentage(rPr.getAttribute('baseline')) != null,
  );
}

/// The paragraph properties [pPr] (`a:pPr`, `a:lvlNpPr`, `a:defPPr`) states.
/// [includeRun] also reads its `a:defRPr` into [PptxLevelProps.run].
PptxLevelProps parseLevelProps(
  XmlElement pPr,
  ThemeColorResolver colors,
  ThemeFontScheme fonts, {
  bool major = false,
  bool includeRun = true,
  double baseSize = 18,
}) {
  final algn = pPr.getAttribute('algn');
  final marL = int.tryParse(pPr.getAttribute('marL') ?? '');
  final indent = int.tryParse(pPr.getAttribute('indent') ?? '');

  double? lnPct, lnPts, bfPct, bfPts, afPct, afPts;
  String? bullet;
  var buNone = false;
  String? autoNum;
  int? autoStart;
  Color? buColor;
  double? buSizePct;
  String? buFont;
  ComputedRunStyle? run;
  var runExplicit = RunExplicit.none;

  (double?, double?) spacing(XmlElement el) {
    for (final c in el.childElements) {
      final v = int.tryParse(c.getAttribute('val') ?? '');
      if (v == null) continue;
      if (c.name.local == 'spcPct') return (v / 100000.0, null);
      if (c.name.local == 'spcPts') return (null, v / 100.0);
    }
    return (null, null);
  }

  for (final c in pPr.childElements) {
    switch (c.name.local) {
      case 'lnSpc':
        (lnPct, lnPts) = spacing(c);
      case 'spcBef':
        (bfPct, bfPts) = spacing(c);
      case 'spcAft':
        (afPct, afPts) = spacing(c);
      case 'buNone':
        buNone = true;
      case 'buChar':
        bullet = c.getAttribute('char');
        if (bullet != null && bullet.isEmpty) bullet = null;
      case 'buAutoNum':
        autoNum = c.getAttribute('type') ?? 'arabicPeriod';
        autoStart = int.tryParse(c.getAttribute('startAt') ?? '');
      case 'buClr':
        buColor = parseSolidFillColor(c, colors);
      case 'buSzPct':
        final v = int.tryParse(c.getAttribute('val') ?? '');
        if (v != null) buSizePct = v / 100000.0;
      case 'buFont':
        buFont = c.getAttribute('typeface');
      case 'defRPr':
        if (includeRun) {
          run = parseRunProperties(
            c,
            colors,
            ComputedRunStyle(
              fontSizePt: baseSize,
              fontFamily: major ? fonts.majorLatin : fonts.minorLatin,
            ),
            fonts: fonts,
            major: major,
          );
          runExplicit = explicitOf(c);
        }
    }
  }

  return PptxLevelProps(
    align: algn == null ? null : parseTextAlign(algn),
    marLeftPt: marL == null ? null : emuToPt(marL),
    indentPt: indent == null ? null : emuToPt(indent),
    lineSpacingPct: lnPct,
    lineSpacingPt: lnPts,
    spaceBeforePct: bfPct,
    spaceBeforePt: bfPts,
    spaceAfterPct: afPct,
    spaceAfterPt: afPts,
    bullet: bullet,
    bulletNone: buNone,
    autoNumber: autoNum,
    autoNumberStart: autoStart,
    bulletColor: buColor,
    bulletSizePct: buSizePct,
    bulletFont: buFont,
    run: run,
    runExplicit: runExplicit,
  );
}

/// `lvl1pPr` … `lvl9pPr` children of [block] by 0-based level.
Map<int, PptxLevelProps> parseLevelList(
  XmlElement block,
  ThemeColorResolver colors,
  ThemeFontScheme fonts, {
  bool major = false,
  double baseSize = 18,
}) {
  final out = <int, PptxLevelProps>{};
  for (final child in block.childElements) {
    final m = RegExp(r'^lvl(\d)pPr$').firstMatch(child.name.local);
    if (m == null) continue;
    final idx = int.parse(m.group(1)!) - 1;
    out[idx] = parseLevelProps(
      child,
      colors,
      fonts,
      major: major,
      baseSize: baseSize,
    );
  }
  return out;
}

/// `a:bodyPr` of a text body.
PptxBodyProps parseBodyProps(XmlElement bodyPr) {
  double? inset(String a) {
    final v = int.tryParse(bodyPr.getAttribute(a) ?? '');
    return v == null ? null : emuToPt(v);
  }

  var autofit = PptxAutofit.none;
  var fontScale = 1.0;
  var lnReduction = 0.0;
  for (final c in bodyPr.childElements) {
    switch (c.name.local) {
      case 'normAutofit':
        autofit = PptxAutofit.shrink;
        fontScale =
            (int.tryParse(c.getAttribute('fontScale') ?? '') ?? 100000) /
            100000;
        lnReduction =
            (int.tryParse(c.getAttribute('lnSpcReduction') ?? '') ?? 0) /
            100000;
      case 'spAutoFit':
        autofit = PptxAutofit.resizeShape;
    }
  }
  final wrap = bodyPr.getAttribute('wrap');
  return PptxBodyProps(
    leftPt: inset('lIns'),
    topPt: inset('tIns'),
    rightPt: inset('rIns'),
    bottomPt: inset('bIns'),
    anchor: bodyPr.getAttribute('anchor'),
    wrap: wrap == null ? null : wrap != 'none',
    autofit: autofit,
    fontScale: fontScale,
    lineSpacingReduction: lnReduction,
    vert: bodyPr.getAttribute('vert'),
    anchorCenter: switch (bodyPr.getAttribute('anchorCtr')) {
      null => null,
      final v => v == '1' || v == 'true',
    },
    verticalOverflow: bodyPr.getAttribute('vertOverflow'),
  );
}
