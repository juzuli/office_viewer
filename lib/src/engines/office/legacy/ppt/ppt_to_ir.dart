import 'dart:typed_data';
import 'dart:ui' show Color, Size, TextAlign;

import '../../model/style.dart';
import '../../ooxml/drawing/shapes.dart';
import '../../ooxml/pptx/pptx_ir.dart';
import '../../ooxml/pptx/pptx_master_styles.dart';
import '../odraw/odraw_blip.dart';
import 'ppt_model.dart';
import 'ppt_records.dart';

/// A legacy presentation mapped to the PPTX IR.
class PptConversion {
  const PptConversion({required this.document, required this.media});

  /// Slides, shapes and text bodies; `PptxInheritance` and `PptxLayout` take
  /// it from here exactly as for an OOXML deck.
  final PptxDocument document;

  /// The pictures the slides reference, by the part path their
  /// [PptxPicture.imagePartPath] holds (`ppt/media/imageN.ext`).
  final Map<String, Uint8List> media;
}

/// Maps [ppt] to the IR the OOXML pipeline lays out and paints.
///
/// * Hidden slides are left out unless [includeHidden] (as the PPTX parser
///   does for `show="0"`).
/// * Master objects (the non-placeholder shapes of the slide's master) are
///   placed under the slide's own shapes when the slide shows them: the IR's
///   master shapes are only used for inheritance and are not painted.
/// * Text is fully resolved here (master text styles, runs, scheme colours,
///   bullets). Only title, centred-title and subtitle placeholders keep their
///   `placeholderType` (so the layout centres them); the IR's inheritance
///   would otherwise replace the resolved bullets of body placeholders, and it
///   recognises "unset" run styles by the 18 pt black default, so those two
///   values are nudged by an invisible amount to stay as written.
/// * A placeholder without an anchor takes the rectangle of the master
///   placeholder of the same type.
PptConversion pptToIr(PptPresentation ppt, {bool includeHidden = false}) {
  final media = <String, Uint8List>{};
  final paths = <int, String>{};

  String? pathFor(int pib) {
    final cached = paths[pib];
    if (cached != null) return cached;
    final blip = ppt.blips[pib];
    if (blip == null) return null;
    final p = 'ppt/media/image$pib.${blip.format.extension}';
    media[p] = blip.data;
    paths[pib] = p;
    return p;
  }

  final size = Size(ppt.slideWidthPt, ppt.slideHeightPt);
  final slides = <PptxSlide>[];
  for (final slide in ppt.slides) {
    if (slide.hidden && !includeHidden) continue;
    final master = ppt.masterFor(slide);
    final conv = _Conv(pathFor, master);
    final shapes = <PptxShapeNode>[];
    if (slide.showMasterObjects && master != null) {
      for (final s in master.shapes) {
        if (s.placeholder != null) continue;
        final n = conv.node(s);
        if (n != null) shapes.add(n);
      }
    }
    for (final s in slide.shapes) {
      final n = conv.node(s);
      if (n != null) shapes.add(n);
    }
    final bg = slide.background ?? master?.background ?? slide.scheme[0];
    slides.add(
      PptxSlide(
        index: slides.length,
        partPath: 'ppt/slides/slide${slide.index + 1}.xml',
        size: size,
        shapes: shapes,
        backgroundFill: SolidShapeFill(bg),
        masterStyles: master == null
            ? PptxMasterStyles.defaults
            : _masterStyles(master),
        name: 'Slide ${slides.length + 1}',
      ),
    );
  }
  return PptConversion(
    document: PptxDocument(
      slideSize: size,
      slides: slides,
      theme: PptxThemeParts(),
      warnings: ppt.warnings,
    ),
    media: media,
  );
}

PptxMasterStyles _masterStyles(PptMaster master) {
  final title = master.textStyles[PptTextType.title]?.firstOrNull;
  final other = master.textStyles[PptTextType.other]?.firstOrNull;
  return PptxMasterStyles(
    title: title == null
        ? PptxMasterStyles.defaults.title
        : _computedRun(title.run),
    titleAlign: title == null ? TextAlign.center : _align(title.para.align),
    other: other == null
        ? PptxMasterStyles.defaults.other
        : _computedRun(other.run),
    otherAlign: other == null ? TextAlign.left : _align(other.para.align),
  );
}

TextAlign _align(int a) => switch (a) {
  1 => TextAlign.center,
  2 => TextAlign.right,
  3 => TextAlign.justify,
  _ => TextAlign.left,
};

ComputedRunStyle _computedRun(PptRunStyle s, {bool nudge = false}) {
  var size = s.sizePt;
  var color = s.color;
  if (nudge) {
    // See [pptToIr]: keep an explicit 18 pt / black from being read as unset.
    if ((size - 18).abs() < 0.01) size = 18.02;
    if (color.toARGB32() == 0xFF000000) color = const Color(0xFF000001);
  }
  return ComputedRunStyle(
    fontFamily: s.fontName,
    fontSizePt: size,
    bold: s.bold,
    italic: s.italic,
    underline: s.underline,
    color: color,
  );
}

class _Conv {
  _Conv(this.pathFor, this.master);

  final String? Function(int pib) pathFor;
  final PptMaster? master;

  PptShape? _masterPlaceholder(String? type) {
    if (type == null || master == null) return null;
    for (final s in master!.shapes) {
      for (final c in s.all) {
        if (c.placeholder?.type == type && c.width > 0 && c.height > 0) {
          return c;
        }
      }
    }
    return null;
  }

  PptxShapeNode? node(PptShape s) {
    var x = s.x, y = s.y, w = s.width, h = s.height;
    final ph = s.placeholder?.type;
    if (w <= 0 && h <= 0 && ph != null) {
      final m = _masterPlaceholder(ph) ?? _masterPlaceholder('body');
      if (m != null) {
        x = m.x;
        y = m.y;
        w = m.width;
        h = m.height;
      }
    }
    final t = ShapeTransform(
      x: x,
      y: y,
      width: w,
      height: h,
      rotationDeg: s.rotationDeg,
      flipH: s.flipH,
      flipV: s.flipV,
      childOffsetX: s.childOffsetX,
      childOffsetY: s.childOffsetY,
      childExtentW: s.childExtentW,
      childExtentH: s.childExtentH,
    );
    switch (s.kind) {
      case PptShapeKind.group:
        final kids = <PptxShapeNode>[];
        for (final c in s.children) {
          final n = node(c);
          if (n != null) kids.add(n);
        }
        return PptxGroup(transform: t, children: kids);
      case PptShapeKind.picture:
        final path = pathFor(s.pictureIndex ?? 0);
        if (path == null) return null;
        return PptxPicture(transform: t, imagePartPath: path);
      case PptShapeKind.shape:
        final centered = ph == 'title' || ph == 'ctrTitle' || ph == 'subTitle';
        final line = s.line;
        return PptxShape(
          transform: t,
          placeholderType: centered ? ph : null,
          presetGeometry: s.preset,
          adjustValues: s.adjust,
          fill: s.fill,
          outline: line == null
              ? null
              : ShapeOutline(
                  widthPt: line.widthPt,
                  fill: SolidShapeFill(line.color),
                ),
          textBody: s.text == null ? null : _body(s.text!, nudge: centered),
          hidden: s.hidden,
          hyperlink: _link(s.hyperlink),
        );
    }
  }

  PptxTextBody _body(PptTextBody b, {required bool nudge}) => PptxTextBody(
    paragraphs: [
      for (final p in b.paragraphs)
        PptxParagraph(
          level: p.level,
          bullet: p.style.bullet,
          style: ComputedParaStyle(
            alignment: _align(p.style.align),
            lineSpacingMultiple: p.style.lineSpacingMultiple ?? 1.15,
            lineSpacingExactPt: p.style.lineSpacingExactPt,
            spaceBeforePt: p.style.spaceBeforePt,
            spaceAfterPt: p.style.spaceAfterPt,
            indentLeftPt: p.style.leftMarginPt,
          ),
          runs: [
            for (final r in p.runs)
              PptxTextRun(
                text: r.text,
                style: _computedRun(r.style, nudge: nudge),
                link: _link(r.hyperlink),
              ),
          ],
        ),
    ],
  );
}

/// A PPT hyperlink in the IR's encoding: an external URL stays, a location
/// `#<slideId>,<slideNumber>,<title>` becomes `#slide:<index>`, any other
/// location stays a `#name`.
String? _link(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  if (!raw.startsWith('#')) return raw;
  final m = RegExp(r'^#(\d+),(\d+)(?:,|$)').firstMatch(raw);
  if (m != null) {
    final n = int.parse(m.group(2)!);
    if (n >= 1) return '#slide:${n - 1}';
  }
  return raw;
}

/// The BLIP formats the painter cannot draw (placeholders), for callers that
/// want to report them.
bool pptBlipIsPlaceholder(OdBlip blip) => blip.format.isPlaceholder;
