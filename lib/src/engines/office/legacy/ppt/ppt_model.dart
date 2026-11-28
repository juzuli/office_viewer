import 'dart:ui' show Color;

import '../../ooxml/drawing/shapes.dart';
import '../odraw/odraw_blip.dart';

// The resolved model of a legacy PowerPoint presentation: slides, masters and
// shapes in points, with text styled (master text styles, character and
// paragraph runs, scheme colours already applied). `ppt_to_ir.dart` turns it
// into the PPTX IR the existing pipeline lays out and paints.

/// A resolved character style.
class PptRunStyle {
  const PptRunStyle({
    this.fontName = 'Arial',
    this.sizePt = 18,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.color = const Color(0xFF000000),
  });

  final String fontName;
  final double sizePt;
  final bool bold, italic, underline;
  final Color color;
}

class PptRun {
  const PptRun({required this.text, required this.style, this.hyperlink});

  final String text;
  final PptRunStyle style;

  /// Target of a hyperlink over this run (URL, or `#...` for a location).
  final String? hyperlink;
}

/// A resolved paragraph style (lengths in points).
class PptParaStyle {
  const PptParaStyle({
    this.align = 0,
    this.bullet,
    this.leftMarginPt = 0,
    this.indentPt = 0,
    this.lineSpacingMultiple,
    this.lineSpacingExactPt,
    this.spaceBeforePt = 0,
    this.spaceAfterPt = 0,
  });

  /// 0 left, 1 centre, 2 right, 3 justify.
  final int align;

  /// The bullet glyph, or null for none.
  final String? bullet;
  final double leftMarginPt;
  final double indentPt;
  final double? lineSpacingMultiple;
  final double? lineSpacingExactPt;
  final double spaceBeforePt, spaceAfterPt;
}

class PptParagraph {
  const PptParagraph({
    required this.runs,
    this.level = 0,
    this.style = const PptParaStyle(),
  });

  final List<PptRun> runs;

  /// Indent level, 0 based.
  final int level;
  final PptParaStyle style;

  String get text => runs.map((r) => r.text).join();
}

class PptTextBody {
  const PptTextBody({required this.textType, required this.paragraphs});

  /// `TextHeaderAtom.textType`.
  final int textType;
  final List<PptParagraph> paragraphs;

  String get text => paragraphs.map((p) => p.text).join('\n');
}

/// `OEPlaceholderAtom`.
class PptPlaceholder {
  const PptPlaceholder({
    required this.id,
    required this.type,
    required this.position,
  });

  /// `PlaceholderEnum` value.
  final int id;

  /// The PPTX placeholder type (`title`, `body`, `ctrTitle`, `subTitle`,
  /// `dt`, `ftr`, `sldNum`, ...), null when unknown.
  final String? type;

  /// The placement index of the placeholder on its slide.
  final int position;
}

class PptLine {
  const PptLine({required this.color, required this.widthPt, this.dash = 0});

  final Color color;
  final double widthPt;

  /// `MSOLINEDASHING`: 0 solid, 1 dash, 2 dot, 3 dash-dot, ...
  final int dash;
}

enum PptShapeKind { shape, picture, group }

/// One shape of a slide or master, in points.
class PptShape {
  const PptShape({
    required this.spid,
    required this.shapeType,
    required this.kind,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.preset,
    this.rotationDeg = 0,
    this.flipH = false,
    this.flipV = false,
    this.hidden = false,
    this.fill,
    this.line,
    this.text,
    this.placeholder,
    this.pictureIndex,
    this.crop,
    this.hyperlink,
    this.adjust = const {},
    this.children = const [],
    this.childOffsetX = 0,
    this.childOffsetY = 0,
    this.childExtentW = 0,
    this.childExtentH = 0,
  });

  final int spid;

  /// `MSOSPT`.
  final int shapeType;
  final PptShapeKind kind;
  final double x, y, width, height;

  /// DrawingML preset geometry name (`rect`, `roundRect`, `ellipse`, ...).
  final String? preset;
  final double rotationDeg;
  final bool flipH, flipV;
  final bool hidden;
  final ShapeFill? fill;
  final PptLine? line;
  final PptTextBody? text;
  final PptPlaceholder? placeholder;

  /// 1-based index into the BLIP store (`pib`) for a picture.
  final int? pictureIndex;

  /// Crop of a picture as fractions (left, top, right, bottom).
  final List<double>? crop;

  /// Shape-level hyperlink target.
  final String? hyperlink;

  /// Preset adjust values by DrawingML name (`adj`, `adj1`, ...).
  final Map<String, double> adjust;

  /// Group members, and the group's child coordinate space.
  final List<PptShape> children;
  final double childOffsetX, childOffsetY, childExtentW, childExtentH;

  bool get isGroup => kind == PptShapeKind.group;

  /// This shape and everything below it.
  Iterable<PptShape> get all sync* {
    yield this;
    for (final c in children) {
      yield* c.all;
    }
  }
}

/// Default text styles of a master: per `TextTypeEnum`, one entry per indent
/// level.
class PptMasterTextStyle {
  const PptMasterTextStyle({required this.run, required this.para});

  final PptRunStyle run;
  final PptParaStyle para;
}

class PptMaster {
  const PptMaster({
    required this.slideId,
    required this.persistId,
    required this.scheme,
    required this.shapes,
    required this.textStyles,
    this.background,
  });

  /// The slide id a slide's `masterIdRef` names.
  final int slideId;
  final int persistId;

  /// The eight scheme colours: background, text, shadow, title text, fill,
  /// accent 1..3.
  final List<Color> scheme;

  /// All master shapes, placeholders included.
  final List<PptShape> shapes;

  /// Default styles by text type (0 title, 1 body, 4 other, ...).
  final Map<int, List<PptMasterTextStyle>> textStyles;
  final Color? background;
}

class PptSlide {
  const PptSlide({
    required this.index,
    required this.persistId,
    required this.slideId,
    required this.masterSlideId,
    required this.scheme,
    required this.shapes,
    this.hidden = false,
    this.showMasterObjects = true,
    this.background,
  });

  /// Position among all slides (hidden ones included).
  final int index;
  final int persistId;
  final int slideId;

  /// `SlideAtom.masterIdRef`.
  final int masterSlideId;
  final List<Color> scheme;
  final List<PptShape> shapes;
  final bool hidden;

  /// The slide shows the non-placeholder objects of its master.
  final bool showMasterObjects;

  /// The slide's own background colour, if it sets one.
  final Color? background;
}

/// The whole presentation.
class PptPresentation {
  const PptPresentation({
    required this.slideWidthPt,
    required this.slideHeightPt,
    required this.slides,
    required this.masters,
    required this.fonts,
    required this.blips,
    required this.hyperlinks,
    this.warnings = const [],
  });

  final double slideWidthPt, slideHeightPt;

  /// All slides in order (hidden slides included, flagged).
  final List<PptSlide> slides;
  final List<PptMaster> masters;

  /// Font names of the document's font collection.
  final List<String> fonts;
  final OdBlipStore blips;

  /// `ExHyperlink` targets by `exObjId`.
  final Map<int, String> hyperlinks;
  final List<String> warnings;

  PptMaster? masterFor(PptSlide slide) {
    for (final m in masters) {
      if (m.slideId == slide.masterSlideId) return m;
    }
    return masters.isEmpty ? null : masters.first;
  }
}
