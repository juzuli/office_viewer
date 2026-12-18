import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../../../errors.dart';

import 'package:xml/xml.dart';

import '../drawing/shapes.dart';
import '../../limits.dart';
import '../opc/package_reader.dart';
import '../opc/relationships.dart';
import '../theme/color.dart';
import '../theme/theme.dart';
import '../xml/units.dart';
import '../../model/style.dart';
import 'pptx_format_scheme.dart';
import 'pptx_ir.dart';
import 'pptx_master_styles.dart';
import 'pptx_part_paths.dart';
import 'pptx_table_styles.dart';
import 'pptx_text_props.dart';
import 'preset_geometry/custom_geometry.dart';

const _relLayout =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout';
const _relMaster =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster';
const _relTheme =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme';
const _relTableStyles =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/tableStyles';

/// Counts shapes and group nesting while one `p:spTree` is parsed.
class _TreeBudget {
  _TreeBudget(this.limits);

  final ResourceLimits limits;
  var _shapes = 0;

  void countShape() {
    if (++_shapes > limits.maxSlideShapes) {
      throw limitBreach(
        'maxSlideShapes',
        _shapes,
        limits.maxSlideShapes,
        'Slide shapes',
      );
    }
  }

  void checkNesting(int depth) {
    if (depth > limits.maxGroupNesting) {
      throw limitBreach(
        'maxGroupNesting',
        depth,
        limits.maxGroupNesting,
        'Group nesting',
      );
    }
  }
}

/// What the parse of one part (slide, layout or master) needs.
class _Ctx {
  _Ctx({
    required this.colors,
    required this.fonts,
    required this.fmt,
    required this.pkg,
    required this.rels,
    required this.partPath,
    required this.warnings,
    required this.tableStyles,
  }) : links = _LinkCtx(rels, partPath);

  final ThemeColorResolver colors;
  final ThemeFontScheme fonts;
  final PptxFormatScheme? fmt;
  final PackageReader pkg;
  final Relationships rels;
  final String partPath;
  final List<String> warnings;
  final PptxTableStyles tableStyles;
  final _LinkCtx links;

  static const double defaultTextSize = 18;

  /// The image part a `r:embed` id names, or null.
  String? blip(String rid) {
    final rel = rels.byId(rid);
    if (rel == null || rel.external) return null;
    final path = resolveOpcTarget(partPath, rel.target);
    return pkg.hasPart(path) ? path : null;
  }
}

/// Parses PPTX package parts into [PptxDocument] IR.
class PptxParser {
  const PptxParser();

  Future<PptxDocument> parse(PackageReader pkg) async {
    final warnings = List<String>.from(pkg.warnings);

    final presPath = _findPresentationPart(pkg);
    if (presPath == null) {
      warnings.add('Missing presentation.xml');
      return PptxDocument(
        slideSize: const Size(960, 540),
        slides: const [],
        theme: PptxThemeParts(),
        warnings: warnings,
      );
    }

    final presText = pkg.readPartUtf8(presPath);
    if (presText == null) {
      warnings.add('Unreadable $presPath');
      return PptxDocument(
        slideSize: const Size(960, 540),
        slides: const [],
        theme: PptxThemeParts(),
        warnings: warnings,
      );
    }

    final presRels = pkg.relationshipsForPart(presPath);
    final themeParts = _loadTheme(pkg, presRels, warnings);
    final baseColors = ThemeColorResolver(
      themeParts.themeXml != null
          ? ThemeColorScheme.parse(themeParts.themeXml!)
          : ThemeColorScheme.defaults,
    );
    final fmt = PptxFormatScheme.parse(themeParts.themeXml);

    final presDoc = XmlDocument.parse(presText);
    final slideSize = _readSlideSize(presDoc) ?? const Size(960, 540);
    final slideEntries = _readSlideList(presDoc, presRels, presPath, warnings);

    String? tableStylesXml;
    for (final r in presRels.items) {
      if (r.type == _relTableStyles && !r.external) {
        tableStylesXml = pkg.readPartUtf8(resolveOpcTarget(presPath, r.target));
      }
    }
    tableStylesXml ??= pkg.readPartUtf8('ppt/tableStyles.xml');

    final slides = <PptxSlide>[];
    final themeFonts = ThemeFontScheme.parse(themeParts.themeXml ?? '');

    // Layouts and masters are shared by many slides: parse each once.
    final treeCache = <String, List<PptxShapeNode>>{};
    final docCache = <String, XmlDocument?>{};
    final stylesCache = <String, PptxMasterStyles>{};
    final resolverCache = <String, ThemeColorResolver>{};

    XmlDocument? docOf(String? path) {
      if (path == null) return null;
      return docCache.putIfAbsent(path, () {
        final text = pkg.readPartUtf8(path);
        if (text == null) return null;
        try {
          return XmlDocument.parse(text);
        } on XmlException {
          return null;
        }
      });
    }

    /// The colour resolver for a master (its `clrMap`), optionally with a
    /// layout's `clrMapOvr`.
    ThemeColorResolver resolverFor(String? masterPath, String? layoutPath) {
      final key = '$masterPath|$layoutPath';
      return resolverCache.putIfAbsent(key, () {
        final map = <String, String>{};
        final m = docOf(masterPath);
        if (m != null) {
          for (final el in m.descendants.whereType<XmlElement>()) {
            if (el.name.local == 'clrMap') {
              for (final a in el.attributes) {
                map[a.name.local] = a.value;
              }
              break;
            }
          }
        }
        final l = docOf(layoutPath);
        if (l != null) {
          for (final el in l.descendants.whereType<XmlElement>()) {
            if (el.name.local == 'overrideClrMapping') {
              for (final a in el.attributes) {
                map[a.name.local] = a.value;
              }
              break;
            }
          }
        }
        return map.isEmpty ? baseColors : baseColors.withClrMap(map);
      });
    }

    final tableStylesCache = <ThemeColorResolver, PptxTableStyles>{};
    PptxTableStyles tableStylesFor(ThemeColorResolver c) => tableStylesCache
        .putIfAbsent(c, () => PptxTableStyles.parse(tableStylesXml, c, fmt));

    _Ctx ctxFor(String partPath, ThemeColorResolver colors) => _Ctx(
      colors: colors,
      fonts: themeFonts,
      fmt: fmt,
      pkg: pkg,
      rels: pkg.relationshipsForPart(partPath),
      partPath: partPath,
      warnings: warnings,
      tableStyles: tableStylesFor(colors),
    );

    List<PptxShapeNode> treeOf(String path, ThemeColorResolver colors) =>
        treeCache.putIfAbsent(path, () {
          final doc = docOf(path);
          if (doc == null) return const [];
          try {
            return _parseSpTree(doc, ctxFor(path, colors));
          } on OfficeError {
            rethrow;
          } catch (e) {
            warnings.add('Failed parsing $path: $e');
            return const [];
          }
        });

    var idx = 0;
    for (final entry in slideEntries) {
      final slidePath = entry.path;
      final slideText = pkg.readPartUtf8(slidePath);
      if (slideText == null) {
        warnings.add('Missing slide part $slidePath');
        continue;
      }

      final slideDoc = XmlDocument.parse(slideText);
      // ECMA-376: `show` is an attribute of the slide (`p:sld`) itself.
      final slideShow = slideDoc.rootElement.getAttribute('show');
      if (slideShow == '0' || slideShow == 'false') continue;
      final slideShowMaster = _flag(
        slideDoc.rootElement.getAttribute('showMasterSp'),
      );

      final slideRels = pkg.relationshipsForPart(slidePath);
      final layoutPath = _firstRelTarget(slideRels, _relLayout, slidePath);
      final layoutRels = layoutPath != null
          ? pkg.relationshipsForPart(layoutPath)
          : null;
      final masterPath = layoutRels != null
          ? _firstRelTarget(layoutRels, _relMaster, layoutPath!)
          : null;

      final colors = resolverFor(masterPath, layoutPath);
      final layoutShapes = layoutPath != null
          ? treeOf(layoutPath, colors)
          : <PptxShapeNode>[];
      final masterShapes = masterPath != null
          ? treeOf(masterPath, colors)
          : <PptxShapeNode>[];
      final masterStyles = masterPath == null
          ? PptxMasterStyles.parse(null, colors, themeFonts)
          : stylesCache.putIfAbsent(
              masterPath,
              () => PptxMasterStyles.parse(
                pkg.readPartUtf8(masterPath),
                colors,
                themeFonts,
              ),
            );

      final ctx = ctxFor(slidePath, colors);
      final layoutDoc = docOf(layoutPath);
      final masterDoc = docOf(masterPath);
      final layoutCtx = layoutPath == null ? null : ctxFor(layoutPath, colors);
      final masterCtx = masterPath == null ? null : ctxFor(masterPath, colors);
      final bg =
          _parseBackground(slideDoc, ctx) ??
          (layoutDoc == null
              ? null
              : _parseBackground(layoutDoc, layoutCtx!)) ??
          (masterDoc == null ? null : _parseBackground(masterDoc, masterCtx!));

      final layoutShowMaster = layoutDoc == null
          ? true
          : _flag(layoutDoc.rootElement.getAttribute('showMasterSp'));
      final underlay = <PptxShapeNode>[
        if (slideShowMaster && layoutShowMaster) ..._decor(masterShapes),
        if (slideShowMaster) ..._decor(layoutShapes),
      ];

      final shapes = _parseSpTree(slideDoc, ctx);

      slides.add(
        PptxSlide(
          index: idx,
          partPath: slidePath,
          size: slideSize,
          shapes: shapes,
          backgroundFill: bg,
          layoutPartPath: layoutPath,
          masterPartPath: masterPath,
          layoutShapes: layoutShapes,
          masterShapes: masterShapes,
          masterStyles: masterStyles,
          name: 'Slide ${idx + 1}',
          underlay: underlay,
        ),
      );
      idx++;
    }

    _resolveSlideLinks(slides);
    return PptxDocument(
      slideSize: slideSize,
      slides: slides,
      theme: themeParts,
      warnings: warnings,
    );
  }

  static bool _flag(String? v) => !(v == '0' || v == 'false');

  /// The non-placeholder shapes of a layout / master (logos, bars, lines).
  static List<PptxShapeNode> _decor(List<PptxShapeNode> nodes) => [
    for (final n in nodes)
      if (n.placeholderType == null && n.placeholderIdx == null) n,
  ];

  /// Rewrites the `#slidepath:` / `#slidejump:` placeholders the link context
  /// left into `#slide:N` now that the final slide order is known (hidden
  /// slides are not in it, so a jump to one is dropped).
  static void _resolveSlideLinks(List<PptxSlide> slides) {
    final byPath = {for (final s in slides) s.partPath: s.index};
    String? fix(String? link, int self) {
      if (link == null) return null;
      if (link.startsWith('#slidepath:')) {
        final i = byPath[link.substring(11)];
        return i == null ? null : '#slide:$i';
      }
      if (link.startsWith('#slidejump:')) {
        final i = switch (link.substring(11)) {
          'next' => self + 1,
          'previous' => self - 1,
          'first' => 0,
          'last' => slides.length - 1,
          _ => -1,
        };
        return i < 0 || i >= slides.length ? null : '#slide:$i';
      }
      return link;
    }

    void walk(List<PptxShapeNode> nodes, int self) {
      for (final n in nodes) {
        switch (n) {
          case PptxShape():
            n.hyperlink = fix(n.hyperlink, self);
            for (final p in n.textBody?.paragraphs ?? const <PptxParagraph>[]) {
              for (final r in p.runs) {
                r.link = fix(r.link, self);
              }
            }
          case PptxGroup():
            walk(n.children, self);
          case PptxPicture():
          case PptxTable():
          case PptxChart():
            break;
        }
      }
    }

    for (final s in slides) {
      walk(s.shapes, s.index);
    }
  }

  static String? _findPresentationPart(PackageReader pkg) {
    for (final name in pkg.partNames) {
      if (name.endsWith('/presentation.xml') ||
          name == 'ppt/presentation.xml') {
        return name;
      }
    }
    return pkg.hasPart('ppt/presentation.xml') ? 'ppt/presentation.xml' : null;
  }

  static PptxThemeParts _loadTheme(
    PackageReader pkg,
    Relationships presRels,
    List<String> warnings,
  ) {
    Relationship? themeRel;
    for (final r in presRels.items) {
      if (r.type == _relTheme && !r.external) {
        themeRel = r;
        break;
      }
    }
    if (themeRel == null) {
      for (final rel in presRels.items) {
        if (rel.type.contains('/theme')) {
          final path = resolveOpcTarget('ppt/presentation.xml', rel.target);
          final xml = pkg.readPartUtf8(path);
          if (xml != null) return PptxThemeParts(themeXml: xml);
        }
      }
      return PptxThemeParts();
    }
    final path = resolveOpcTarget('ppt/presentation.xml', themeRel.target);
    final xml = pkg.readPartUtf8(path);
    if (xml == null) warnings.add('Theme part missing: $path');
    return PptxThemeParts(themeXml: xml);
  }

  static Size? _readSlideSize(XmlDocument presDoc) {
    for (final el in presDoc.descendants.whereType<XmlElement>()) {
      if (el.name.local != 'sldSz') continue;
      final cx = int.tryParse(el.getAttribute('cx') ?? '') ?? 0;
      final cy = int.tryParse(el.getAttribute('cy') ?? '') ?? 0;
      if (cx > 0 && cy > 0) {
        return Size(emuToPt(cx), emuToPt(cy));
      }
    }
    return null;
  }

  static List<_SlideEntry> _readSlideList(
    XmlDocument presDoc,
    Relationships presRels,
    String presPath,
    List<String> warnings,
  ) {
    final out = <_SlideEntry>[];
    for (final el in presDoc.descendants.whereType<XmlElement>()) {
      if (el.name.local != 'sldId') continue;
      final show = el.getAttribute('show');
      if (show == '0' || show == 'false') continue;

      final rid = _relationshipId(el);
      if (rid == null) continue;
      final rel = presRels.byId(rid);
      if (rel == null || rel.external) {
        warnings.add('Unresolved slide relationship $rid');
        continue;
      }
      final path = resolveOpcTarget(presPath, rel.target);
      out.add(_SlideEntry(path));
    }
    return out;
  }

  static String? _relationshipId(XmlElement el) {
    for (final a in el.attributes) {
      if (a.name.local == 'id' && a.name.prefix == 'r') return a.value;
    }
    return el.getAttribute('r:id');
  }

  static String? _firstRelTarget(
    Relationships rels,
    String type,
    String sourcePart,
  ) {
    for (final r in rels.items) {
      if (r.type == type && !r.external) {
        return resolveOpcTarget(sourcePart, r.target);
      }
    }
    return null;
  }

  // ---- backgrounds ---------------------------------------------------------

  /// The `p:bg` of [doc]: `bgPr` (own fill) or `bgRef` (theme background
  /// fill style), or null.
  static ShapeFill? _parseBackground(XmlDocument doc, _Ctx ctx) {
    for (final cSld in doc.descendants.whereType<XmlElement>()) {
      if (cSld.name.local != 'cSld') continue;
      for (final bg in cSld.childElements) {
        if (bg.name.local != 'bg') continue;
        for (final child in bg.childElements) {
          if (child.name.local == 'bgPr') {
            return parseShapeFill(child, ctx.colors, blip: ctx.blip);
          }
          if (child.name.local == 'bgRef') {
            final idx = int.tryParse(child.getAttribute('idx') ?? '') ?? 0;
            final ph = _firstColorChild(child, ctx.colors);
            if (ph == null || ctx.fmt == null) return null;
            return ctx.fmt!.fill(idx, ctx.colors, ph, blip: ctx.blip);
          }
        }
      }
    }
    return null;
  }

  /// The first colour element child of [parent] (`srgbClr`, `schemeClr`, …).
  static Color? _firstColorChild(XmlElement parent, ThemeColorResolver c) {
    for (final el in parent.childElements) {
      switch (el.name.local) {
        case 'srgbClr':
        case 'schemeClr':
        case 'sysClr':
        case 'prstClr':
          return c.resolveColorElement(const {}, [_colorChild(el)]);
      }
    }
    return null;
  }

  static XmlColorChild _colorChild(XmlElement el) => XmlColorChild(
    name: el.name.local,
    attrs: {for (final a in el.attributes) a.name.local: a.value},
    children: [for (final c in el.childElements) _colorChild(c)],
  );

  // ---- shape tree -----------------------------------------------------------

  static List<PptxShapeNode> _parseSpTree(XmlDocument doc, _Ctx ctx) {
    XmlElement? spTree;
    for (final el in doc.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'spTree') {
        spTree = el;
        break;
      }
    }
    if (spTree == null) return const [];
    return _parseChildren(spTree, ctx, _TreeBudget(ctx.pkg.limits), 1);
  }

  /// The shape-like children of [parent], looking through
  /// `mc:AlternateContent` (the `Choice` branch, else the `Fallback`).
  static Iterable<XmlElement> _shapeChildren(XmlElement parent) sync* {
    for (final child in parent.childElements) {
      if (child.name.local == 'AlternateContent') {
        XmlElement? pick;
        for (final b in child.childElements) {
          if (b.name.local == 'Choice') {
            pick = b;
            break;
          }
        }
        pick ??= child.childElements
            .where((b) => b.name.local == 'Fallback')
            .firstOrNull;
        if (pick != null) yield* _shapeChildren(pick);
      } else {
        yield child;
      }
    }
  }

  static List<PptxShapeNode> _parseChildren(
    XmlElement parent,
    _Ctx ctx,
    _TreeBudget budget,
    int depth,
  ) {
    final nodes = <PptxShapeNode>[];
    for (final child in _shapeChildren(parent)) {
      final local = child.name.local;
      if (local == 'sp' ||
          local == 'cxnSp' ||
          local == 'pic' ||
          local == 'grpSp' ||
          local == 'graphicFrame') {
        budget.countShape();
      }
      switch (local) {
        case 'sp':
          final s = _parseShape(child, ctx);
          if (s != null) nodes.add(s);
        case 'cxnSp':
          final s = _parseShape(child, ctx, connector: true);
          if (s != null) nodes.add(s);
        case 'pic':
          final p = _parsePicture(child, ctx);
          if (p != null) nodes.add(p);
        case 'grpSp':
          budget.checkNesting(depth);
          final g = _parseGroup(child, ctx, budget, depth);
          if (g != null) nodes.add(g);
        case 'graphicFrame':
          final f = _parseGraphicFrame(child, ctx);
          if (f != null) nodes.add(f);
      }
    }
    return nodes;
  }

  static PptxGroup? _parseGroup(
    XmlElement grpSp,
    _Ctx ctx,
    _TreeBudget budget,
    int depth,
  ) {
    final ph = _parsePlaceholder(grpSp);
    XmlElement? grpSpPr;
    for (final child in grpSp.childElements) {
      if (child.name.local == 'grpSpPr') grpSpPr = child;
    }
    final xfrm = grpSpPr != null
        ? parseXfrm(grpSpPr) ?? const ShapeTransform()
        : const ShapeTransform();
    return PptxGroup(
      transform: xfrm,
      children: _parseChildren(grpSp, ctx, budget, depth + 1),
      placeholderType: ph?.type,
      placeholderIdx: ph?.idx,
    );
  }

  static _PlaceholderRef? _parsePlaceholder(XmlElement shapeEl) {
    for (final ph in shapeEl.descendants.whereType<XmlElement>()) {
      if (ph.name.local != 'ph') continue;
      final type = ph.getAttribute('type');
      final idx = int.tryParse(ph.getAttribute('idx') ?? '');
      return _PlaceholderRef(type: type, idx: idx);
    }
    return null;
  }

  // ---- shapes ---------------------------------------------------------------

  static PptxShape? _parseShape(
    XmlElement sp,
    _Ctx ctx, {
    bool connector = false,
  }) {
    final ph = _parsePlaceholder(sp);
    var hidden = false;
    for (final el in sp.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'cNvPr') {
        if (el.getAttribute('hidden') == '1') hidden = true;
        break;
      }
    }

    XmlElement? spPr;
    XmlElement? txBody;
    XmlElement? style;
    for (final child in sp.childElements) {
      if (child.name.local == 'spPr') spPr = child;
      if (child.name.local == 'txBody') txBody = child;
      if (child.name.local == 'style') style = child;
    }
    if (spPr == null) return null;

    final xfrm = parseXfrm(spPr) ?? const ShapeTransform();
    final custGeom = spPr.childElements
        .where((e) => e.name.local == 'custGeom')
        .firstOrNull;
    final preset =
        parsePresetGeometryName(spPr) ??
        (custGeom != null ? null : (connector ? 'line' : 'rect'));
    final adj = parseAdjustValues(spPr);
    final custom = custGeom == null
        ? null
        : parseCustomGeometry(
            custGeom,
            ptToEmu(xfrm.width),
            ptToEmu(xfrm.height),
          );

    // Style references (theme fill / line / font) sit under the explicit
    // properties of `spPr`.
    ShapeFill? styleFill;
    ShapeOutline? styleLine;
    Color? fontColor;
    if (style != null && ctx.fmt != null) {
      for (final ref in style.childElements) {
        final idx = int.tryParse(ref.getAttribute('idx') ?? '') ?? 0;
        final ph0 = _firstColorChild(ref, ctx.colors);
        switch (ref.name.local) {
          case 'fillRef':
            if (ph0 != null) {
              styleFill = ctx.fmt!.fill(idx, ctx.colors, ph0, blip: ctx.blip);
            }
          case 'lnRef':
            if (ph0 != null) styleLine = ctx.fmt!.line(idx, ctx.colors, ph0);
          case 'fontRef':
            fontColor = ph0;
        }
      }
    }

    final fillStated = statesFill(spPr);
    final ShapeFill? fill = fillStated
        ? parseShapeFill(spPr, ctx.colors, blip: ctx.blip)
        : (connector ? null : styleFill);

    ShapeOutline? outline;
    if (lineIsNoFill(spPr)) {
      outline = null;
    } else {
      final own = parseShapeOutline(spPr, ctx.colors);
      outline = own == null
          ? styleLine
          : own.over(styleLine, statesWidth: lineStatesWidth(spPr));
    }

    final text = txBody != null ? _parseTxBody(txBody, ctx) : null;
    String? shapeLink;
    for (final el in sp.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'cNvPr') {
        for (final h in el.childElements) {
          if (h.name.local == 'hlinkClick') shapeLink ??= ctx.links.resolve(h);
        }
        break;
      }
    }

    return PptxShape(
      transform: xfrm,
      placeholderType: ph?.type,
      placeholderIdx: ph?.idx,
      presetGeometry: preset,
      adjustValues: adj,
      fill: fill,
      outline: outline,
      textBody: text,
      hidden: hidden,
      hyperlink: shapeLink,
      customGeometry: custom,
      styleFontColor: fontColor,
      fillStated: fillStated,
      isConnector: connector,
    );
  }

  static PptxPicture? _parsePicture(XmlElement pic, _Ctx ctx) {
    final ph = _parsePlaceholder(pic);
    XmlElement? spPr;
    XmlElement? blipFill;
    for (final child in pic.childElements) {
      if (child.name.local == 'spPr') spPr = child;
      if (child.name.local == 'blipFill') blipFill = child;
    }
    if (spPr == null) return null;
    final xfrm = parseXfrm(spPr) ?? const ShapeTransform();

    String? imagePath;
    for (final blip in pic.descendants.whereType<XmlElement>()) {
      if (blip.name.local != 'blip') continue;
      String? embed;
      for (final a in blip.attributes) {
        if (a.name.local == 'embed') embed = a.value;
      }
      if (embed == null) continue;
      final rel = ctx.rels.byId(embed);
      if (rel == null) continue;
      imagePath = resolveOpcTarget(ctx.partPath, rel.target);
      break;
    }

    if (imagePath == null) {
      ctx.warnings.add('Picture without embed in ${ctx.partPath}');
      return null;
    }

    if (!ctx.pkg.hasPart(imagePath)) {
      ctx.warnings.add('Missing image part $imagePath in ${ctx.partPath}');
      return null;
    }
    final prst = parsePresetGeometryName(spPr);
    return PptxPicture(
      transform: xfrm,
      imagePartPath: imagePath,
      placeholderType: ph?.type,
      placeholderIdx: ph?.idx,
      srcCrop: blipFill == null
          ? null
          : parseRectFractions(blipFill, 'srcRect'),
      presetGeometry: prst == 'rect' ? null : prst,
      adjustValues: parseAdjustValues(spPr),
      outline: lineIsNoFill(spPr) ? null : parseShapeOutline(spPr, ctx.colors),
    );
  }

  // ---- graphic frames: tables and charts -------------------------------------

  static const _uriTable =
      'http://schemas.openxmlformats.org/drawingml/2006/table';
  static const _uriChart =
      'http://schemas.openxmlformats.org/drawingml/2006/chart';

  static PptxShapeNode? _parseGraphicFrame(XmlElement frame, _Ctx ctx) {
    final xfrm = parseXfrm(frame) ?? const ShapeTransform();
    String? uri;
    XmlElement? graphicData;
    for (final el in frame.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'graphicData') {
        graphicData = el;
        uri = el.getAttribute('uri');
        break;
      }
    }
    if (graphicData == null) return null;

    if (uri == _uriTable) {
      return _parseTable(graphicData, xfrm, ctx);
    }
    if (uri == _uriChart) {
      return _parseChart(graphicData, xfrm, ctx);
    }
    ctx.warnings.add('Unsupported graphicFrame uri=$uri in ${ctx.partPath}');
    return null;
  }

  static PptxTable? _parseTable(
    XmlElement graphicData,
    ShapeTransform xfrm,
    _Ctx ctx,
  ) {
    XmlElement? tbl;
    for (final el in graphicData.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'tbl') {
        tbl = el;
        break;
      }
    }
    if (tbl == null) return null;

    bool on(XmlElement e, String a) {
      final v = e.getAttribute(a);
      return v == '1' || v == 'true';
    }

    var firstRow = false,
        bandRow = false,
        lastRow = false,
        firstCol = false,
        lastCol = false,
        bandCol = false;
    String? styleId;
    for (final child in tbl.childElements) {
      if (child.name.local != 'tblPr') continue;
      firstRow = on(child, 'firstRow');
      bandRow = on(child, 'bandRow');
      lastRow = on(child, 'lastRow');
      firstCol = on(child, 'firstCol');
      lastCol = on(child, 'lastCol');
      bandCol = on(child, 'bandCol');
      for (final idEl in child.childElements) {
        if (idEl.name.local == 'tableStyleId') {
          final id = idEl.innerText.trim();
          if (id.isNotEmpty) styleId = id;
        }
      }
    }

    final colWidths = <double>[];
    for (final child in tbl.childElements) {
      if (child.name.local != 'tblGrid') continue;
      for (final col in child.childElements) {
        if (col.name.local != 'gridCol') continue;
        final w = int.tryParse(col.getAttribute('w') ?? '') ?? 0;
        colWidths.add(emuToPt(w));
      }
    }

    ShapeOutline? border(XmlElement tcPr, String name) {
      for (final c in tcPr.childElements) {
        if (c.name.local != name) continue;
        final o = parseLineElement(c, ctx.colors);
        return o ?? const ShapeOutline(widthPt: 0);
      }
      return null;
    }

    final rows = <PptxTableRow>[];
    for (final child in tbl.childElements) {
      if (child.name.local != 'tr') continue;
      final h = emuToPt(int.tryParse(child.getAttribute('h') ?? '') ?? 0);
      final cells = <PptxTableCell>[];
      for (final tc in child.childElements) {
        if (tc.name.local != 'tc') continue;
        var text = '';
        var style = ComputedRunStyle(
          fontSizePt: _Ctx.defaultTextSize,
          fontFamily: ctx.fonts.minorLatin,
        );
        Color? cellFill;
        var noFill = false;
        PptxTextBody? body;
        ShapeOutline? bl, bt, br, bb;
        double? ml, mt, mr, mb;
        String? anchor;
        for (final part in tc.childElements) {
          if (part.name.local == 'tcPr') {
            double? emu(String a) {
              final v = int.tryParse(part.getAttribute(a) ?? '');
              return v == null ? null : emuToPt(v);
            }

            ml = emu('marL');
            mt = emu('marT');
            mr = emu('marR');
            mb = emu('marB');
            anchor = part.getAttribute('anchor');
            bl = border(part, 'lnL');
            br = border(part, 'lnR');
            bt = border(part, 'lnT');
            bb = border(part, 'lnB');
            for (final fill in part.childElements) {
              switch (fill.name.local) {
                case 'solidFill':
                  cellFill = parseSolidFillColor(fill, ctx.colors);
                case 'noFill':
                  noFill = true;
                case 'gradFill':
                  final g = parseFillElement(fill, ctx.colors);
                  if (g is GradientShapeFill && g.stops.isNotEmpty) {
                    cellFill = g.stops[g.stops.length ~/ 2].color;
                  }
              }
            }
          } else if (part.name.local == 'txBody') {
            body = _parseTxBody(part, ctx);
            if (body == null || body.paragraphs.isEmpty) continue;
            text = body.paragraphs
                .map((p) => p.runs.map((r) => r.text).join())
                .where((t) => t.isNotEmpty)
                .join('\n');
            for (final p in body.paragraphs) {
              if (p.runs.isNotEmpty) {
                style = p.runs.first.style;
                break;
              }
            }
          }
        }
        cells.add(
          PptxTableCell(
            text: text,
            style: style,
            fill: cellFill,
            noFill: noFill,
            body: body,
            gridSpan: int.tryParse(tc.getAttribute('gridSpan') ?? '') ?? 1,
            rowSpan: int.tryParse(tc.getAttribute('rowSpan') ?? '') ?? 1,
            hMerge: on(tc, 'hMerge'),
            vMerge: on(tc, 'vMerge'),
            borderLeft: bl,
            borderTop: bt,
            borderRight: br,
            borderBottom: bb,
            marginLeftPt: ml,
            marginTopPt: mt,
            marginRightPt: mr,
            marginBottomPt: mb,
            anchor: anchor,
          ),
        );
      }
      rows.add(PptxTableRow(heightPt: h > 0 ? h : 24, cells: cells));
    }

    if (rows.isEmpty) return null;
    if (colWidths.isEmpty) {
      final n = rows.first.cells.length;
      final w = xfrm.width > 0 && n > 0 ? xfrm.width / n : 80.0;
      colWidths.addAll(List.filled(n, w));
    }
    final trimmed = trimTrailingEmptyTable(colWidths, rows);
    if (trimmed.rows.isEmpty) return null;
    // Header and banding flags only select parts of an explicit table style.
    // They do not supply a style on their own: an unstyled table can have
    // transparent body cells and light text over a dark slide background.
    final style = ctx.tableStyles.resolve(styleId, wantsDefault: false);
    return PptxTable(
      transform: xfrm,
      columnWidthsPt: trimmed.colWidths,
      rows: trimmed.rows,
      firstRow: firstRow,
      bandRow: bandRow,
      lastRow: lastRow,
      firstCol: firstCol,
      lastCol: lastCol,
      bandCol: bandCol,
      styleId: styleId,
      style: style,
    );
  }

  /// Drops trailing all-empty columns/rows so convert/OOXML bloat does not
  /// leave a sparse grid that looks over-zoomed inside the graphic frame.
  @visibleForTesting
  static ({List<double> colWidths, List<PptxTableRow> rows})
  trimTrailingEmptyTable(List<double> colWidths, List<PptxTableRow> rows) {
    if (rows.isEmpty) {
      return (colWidths: const <double>[], rows: const <PptxTableRow>[]);
    }

    var maxCols = 0;
    for (final row in rows) {
      if (row.cells.length > maxCols) maxCols = row.cells.length;
    }
    if (maxCols == 0) {
      return (colWidths: const <double>[], rows: const <PptxTableRow>[]);
    }

    bool cellUsed(PptxTableCell cell) =>
        cell.text.trim().isNotEmpty ||
        cell.fill != null ||
        cell.gridSpan > 1 ||
        cell.rowSpan > 1 ||
        cell.hMerge ||
        cell.vMerge;

    bool colEmpty(int c) {
      for (final row in rows) {
        if (c >= row.cells.length) continue;
        if (cellUsed(row.cells[c])) return false;
      }
      return true;
    }

    bool rowEmpty(PptxTableRow row) {
      for (final cell in row.cells) {
        if (cellUsed(cell)) return false;
      }
      return true;
    }

    var lastCol = maxCols - 1;
    while (lastCol > 0 && colEmpty(lastCol)) {
      lastCol--;
    }
    var lastRow = rows.length - 1;
    while (lastRow > 0 && rowEmpty(rows[lastRow])) {
      lastRow--;
    }

    final keptCols = lastCol + 1;
    final nextWidths = <double>[];
    for (var c = 0; c < keptCols; c++) {
      nextWidths.add(c < colWidths.length ? colWidths[c] : 80.0);
    }

    final nextRows = <PptxTableRow>[];
    for (var r = 0; r <= lastRow; r++) {
      final row = rows[r];
      final cells = <PptxTableCell>[
        for (var c = 0; c < keptCols; c++)
          if (c < row.cells.length) row.cells[c] else PptxTableCell(text: ''),
      ];
      nextRows.add(PptxTableRow(heightPt: row.heightPt, cells: cells));
    }
    return (colWidths: nextWidths, rows: nextRows);
  }

  static PptxChart? _parseChart(
    XmlElement graphicData,
    ShapeTransform xfrm,
    _Ctx ctx,
  ) {
    String? rid;
    for (final el in graphicData.descendants.whereType<XmlElement>()) {
      if (el.name.local != 'chart') continue;
      rid = _relationshipId(el);
      if (rid != null) break;
    }
    if (rid == null) {
      ctx.warnings.add('Chart graphicFrame missing r:id in ${ctx.partPath}');
      return null;
    }
    final rel = ctx.rels.byId(rid);
    if (rel == null || rel.external) {
      ctx.warnings.add('Unresolved chart relationship $rid in ${ctx.partPath}');
      return null;
    }
    final chartPath = resolveOpcTarget(ctx.partPath, rel.target);
    final chartXml = ctx.pkg.readPartUtf8(chartPath);
    if (chartXml == null) {
      ctx.warnings.add('Missing chart part $chartPath');
      return null;
    }
    return PptxChart(transform: xfrm, chartXml: chartXml);
  }

  // ---- text -------------------------------------------------------------------

  static PptxTextBody? _parseTxBody(XmlElement txBody, _Ctx ctx) {
    final colors = ctx.colors;
    final fonts = ctx.fonts;
    const defaultSize = _Ctx.defaultTextSize;
    PptxBodyProps props = const PptxBodyProps();
    ComputedRunStyle? listRun;
    TextAlign? listAlign;
    var listExplicit = RunExplicit.none;
    var levels = <int, PptxLevelProps>{};
    for (final child in txBody.childElements) {
      if (child.name.local == 'bodyPr') props = parseBodyProps(child);
      if (child.name.local != 'lstStyle') continue;
      levels = parseLevelList(child, colors, fonts, baseSize: defaultSize);
      final l1 = levels[0];
      if (l1 != null) {
        listAlign = l1.align;
        listRun = l1.run;
        listExplicit = l1.runExplicit;
      }
    }

    final paragraphs = <PptxParagraph>[];
    for (final p in txBody.childElements) {
      if (p.name.local != 'p') continue;
      paragraphs.addAll(_parseParagraph(p, ctx));
    }
    if (paragraphs.isEmpty &&
        listRun == null &&
        listAlign == null &&
        levels.isEmpty &&
        props.isEmpty) {
      return null;
    }
    return PptxTextBody(
      paragraphs: paragraphs,
      listStyleRun: listRun,
      listStyleAlign: listAlign,
      listStyleExplicit: listExplicit,
      props: props,
      levels: levels,
    );
  }

  /// One `a:p` as one paragraph, or several where `a:br` or a line feed
  /// inside the text splits it.
  static List<PptxParagraph> _parseParagraph(XmlElement p, _Ctx ctx) {
    final colors = ctx.colors;
    final fonts = ctx.fonts;
    const defaultSize = _Ctx.defaultTextSize;
    XmlElement? pPr;
    XmlElement? endRPr;
    for (final c in p.childElements) {
      if (c.name.local == 'pPr') pPr = c;
      if (c.name.local == 'endParaRPr') endRPr = c;
    }
    final props = pPr == null
        ? PptxLevelProps.empty
        : parseLevelProps(pPr, colors, fonts, includeRun: false);
    final level = int.tryParse(pPr?.getAttribute('lvl') ?? '') ?? 0;
    final align = props.align ?? TextAlign.left;

    var paraDefault = ComputedRunStyle(
      fontSizePt: defaultSize,
      fontFamily: fonts.minorLatin,
    );
    var paraExplicit = RunExplicit.none;
    if (pPr != null) {
      for (final d in pPr.childElements) {
        if (d.name.local != 'defRPr') continue;
        paraDefault = parseRunProperties(d, colors, paraDefault, fonts: fonts);
        paraExplicit = paraExplicit.merge(explicitOf(d));
      }
    }

    final segments = <List<PptxTextRun>>[<PptxTextRun>[]];
    for (final child in p.childElements) {
      switch (child.name.local) {
        case 'r':
        case 'fld':
          var style = paraDefault;
          var explicit = paraExplicit;
          String? link;
          for (final rPr in child.childElements) {
            if (rPr.name.local == 'rPr') {
              style = parseRunProperties(rPr, colors, style, fonts: fonts);
              explicit = explicit.merge(explicitOf(rPr));
              for (final h in rPr.childElements) {
                if (h.name.local == 'hlinkClick') link ??= ctx.links.resolve(h);
              }
            }
          }
          segments.last.add(
            PptxTextRun(
              text: _collectText(child),
              style: style,
              link: link,
              explicit: explicit,
              field: child.name.local == 'fld'
                  ? (child.getAttribute('type') ?? 'field')
                  : null,
            ),
          );
        case 'br':
          // A soft line break: the paragraph continues on the next line.
          segments.add(<PptxTextRun>[]);
      }
    }

    final out = <PptxParagraph>[];
    for (var i = 0; i < segments.length; i++) {
      final runs = segments[i];
      if (runs.isEmpty) {
        // A blank line (empty paragraph or `a:br` break) still takes a line
        // of the `endParaRPr` / default size.
        var style = paraDefault;
        var explicit = paraExplicit;
        if (endRPr != null) {
          style = parseRunProperties(endRPr, colors, style, fonts: fonts);
          explicit = explicit.merge(explicitOf(endRPr));
        }
        runs.add(PptxTextRun(text: '', style: style, explicit: explicit));
      }
      out.addAll(
        _expandParagraphNewlines(
          PptxParagraph(
            runs: runs,
            style: ComputedParaStyle(alignment: align),
            level: level,
            props: props,
            continuation: i > 0,
          ),
        ),
      );
    }
    return out;
  }

  static String _collectText(XmlElement root) {
    final buf = StringBuffer();
    for (final t in root.descendants.whereType<XmlElement>()) {
      if (t.name.local == 't') {
        // Office Oxide (and some exporters) use CR as a soft line break.
        // Flutter Paragraph only breaks on LF, so normalize early.
        buf.write(_normalizeLineEndings(t.innerText));
      }
    }
    return buf.toString();
  }

  static String _normalizeLineEndings(String text) =>
      text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  /// Split a paragraph whose runs contain LF into one paragraph per visual line.
  /// Keeps converted multilevel lists (CR/LF-joined in one `<a:t>`) from painting
  /// as a single overlapping DrawTextRawOp.
  static List<PptxParagraph> _expandParagraphNewlines(PptxParagraph para) {
    final hasBreak = para.runs.any((r) => r.text.contains('\n'));
    if (!hasBreak) return [para];

    final out = <PptxParagraph>[];
    var current = <PptxTextRun>[];

    void flush() {
      if (current.isEmpty) return;
      out.add(
        PptxParagraph(
          runs: List<PptxTextRun>.from(current),
          style: para.style,
          bullet: para.bullet,
          level: para.level,
          props: para.props,
          continuation: para.continuation && out.isEmpty,
        ),
      );
      current = <PptxTextRun>[];
    }

    for (final run in para.runs) {
      final parts = run.text.split('\n');
      for (var i = 0; i < parts.length; i++) {
        if (i > 0) flush();
        if (parts[i].isEmpty) continue;
        current.add(
          PptxTextRun(
            text: parts[i],
            style: run.style,
            link: run.link,
            explicit: run.explicit,
            field: run.field,
          ),
        );
      }
    }
    flush();
    return out.isEmpty ? [para] : out;
  }
}

/// Resolves the `a:hlinkClick` elements of one part to the IR's link strings.
class _LinkCtx {
  _LinkCtx(this.rels, this.partPath);

  final Relationships rels;
  final String partPath;

  /// An external URL, `#slidepath:<part>` / `#slidejump:<kind>` (rewritten
  /// to `#slide:N` once the slide order is known), or null.
  String? resolve(XmlElement hlinkClick) {
    final action = hlinkClick.getAttribute('action') ?? '';
    if (action.startsWith('ppaction://hlinkshowjump')) {
      final jump = RegExp(r'jump=(\w+)').firstMatch(action)?.group(1);
      return switch (jump) {
        'nextslide' => '#slidejump:next',
        'previousslide' => '#slidejump:previous',
        'firstslide' => '#slidejump:first',
        'lastslide' => '#slidejump:last',
        _ => null,
      };
    }
    final rid = PptxParser._relationshipId(hlinkClick);
    if (rid == null || rid.isEmpty) return null;
    final rel = rels.byId(rid);
    if (rel == null) return null;
    if (rel.external) return rel.target.isEmpty ? null : rel.target;
    if (rel.type.endsWith('/slide')) {
      return '#slidepath:${resolveOpcTarget(partPath, rel.target)}';
    }
    return null;
  }
}

class _SlideEntry {
  const _SlideEntry(this.path);
  final String path;
}

class _PlaceholderRef {
  const _PlaceholderRef({this.type, this.idx});
  final String? type;
  final int? idx;
}
