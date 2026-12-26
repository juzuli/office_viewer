import 'dart:ui';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../drawing/shapes.dart';
import '../../model/style.dart';
import 'pptx_ir.dart';
import 'pptx_master_styles.dart';

/// The line height PowerPoint calls 100%, as a multiple of the font size.
const double pptNaturalLineHeight = 1.15;

/// Merges placeholder styling from layout / slide master when slide shapes lack geometry.
///
/// Text properties follow the OOXML chain: the paragraph's own `a:pPr` /
/// `a:rPr`, then the slide shape's `a:lstStyle`, the layout placeholder's,
/// the master placeholder's, and finally the master's `p:txStyles`. Only the
/// properties a step **states** are taken from it (see [RunExplicit] and
/// [PptxLevelProps]); readers that resolved their text themselves mark it
/// (`PptxParagraph.resolved`, `RunExplicit.all`) and it is left as is.
class PptxInheritance {
  const PptxInheritance();

  /// Number of [merge] calls in this isolate (regression-tests merge-once).
  @visibleForTesting
  static int mergeCalls = 0;

  PptxSlide merge(PptxSlide slide) {
    mergeCalls++;
    final mergedShapes = slide.shapes
        .map(
          (n) => _mergeNode(
            n,
            slide.layoutShapes,
            slide.masterShapes,
            slide.masterStyles,
          ),
        )
        .toList();

    return PptxSlide(
      index: slide.index,
      partPath: slide.partPath,
      size: slide.size,
      shapes: mergedShapes,
      backgroundFill: slide.backgroundFill,
      layoutPartPath: slide.layoutPartPath,
      masterPartPath: slide.masterPartPath,
      layoutShapes: slide.layoutShapes,
      masterShapes: slide.masterShapes,
      masterStyles: slide.masterStyles,
      name: slide.name,
      underlay: slide.underlay,
    );
  }

  PptxShapeNode _mergeNode(
    PptxShapeNode node,
    List<PptxShapeNode> layout,
    List<PptxShapeNode> master,
    PptxMasterStyles masterStyles,
  ) {
    if (node is PptxGroup) {
      return PptxGroup(
        transform: node.transform,
        placeholderType: node.placeholderType,
        placeholderIdx: node.placeholderIdx,
        children: node.children
            .map((c) => _mergeNode(c, layout, master, masterStyles))
            .toList(),
      );
    }
    if (node is PptxPicture) {
      // A picture placeholder without its own frame takes the layout's.
      if (node.placeholderType == null && node.placeholderIdx == null) {
        return node;
      }
      if (node.transform.width > 0 && node.transform.height > 0) return node;
      final src =
          _findPlaceholder(layout, node.placeholderType, node.placeholderIdx) ??
          _findPlaceholder(master, node.placeholderType, node.placeholderIdx);
      if (src == null || src.transform.width <= 0) return node;
      return PptxPicture(
        transform: _mergeTransform(node.transform, src.transform),
        imagePartPath: node.imagePartPath,
        placeholderType: node.placeholderType,
        placeholderIdx: node.placeholderIdx,
        srcCrop: node.srcCrop,
        presetGeometry: node.presetGeometry,
        adjustValues: node.adjustValues,
        outline: node.outline,
      );
    }
    if (node is! PptxShape) return node;

    // Body placeholders are often `ph idx="1"` with no type attribute.
    final isPlaceholder =
        node.placeholderType != null || node.placeholderIdx != null;
    if (!isPlaceholder) {
      // A plain shape or text box has no layout / master ancestors, but its
      // paragraphs still state spacing, indents and bullets.
      final body = node.textBody;
      if (body == null || body.paragraphs.every((p) => p.resolved)) return node;
      return PptxShape(
        transform: node.transform,
        presetGeometry: node.presetGeometry,
        adjustValues: node.adjustValues,
        fill: node.fill,
        outline: node.outline,
        textBody: _mergeTextBody(
          slide: body,
          layoutShape: null,
          masterShape: null,
          placeholderType: null,
          masterStyles: null,
        ),
        hidden: node.hidden,
        hyperlink: node.hyperlink,
        customGeometry: node.customGeometry,
        styleFontColor: node.styleFontColor,
        fillStated: node.fillStated,
        isConnector: node.isConnector,
      );
    }

    final layoutShape = _findPlaceholder(
      layout,
      node.placeholderType,
      node.placeholderIdx,
    );
    // The master has no `idx`; match by type, falling back to the layout's.
    final masterShape =
        _findPlaceholder(master, node.placeholderType, node.placeholderIdx) ??
        _findPlaceholder(
          master,
          layoutShape?.placeholderType,
          layoutShape?.placeholderIdx,
        );
    final effectiveType = _effectivePlaceholderType(
      node.placeholderType,
      layoutShape,
      masterShape,
    );
    final inheritFrom = _pickInheritSource(node, layoutShape, masterShape);

    final transform = inheritFrom != null
        ? _mergeTransform(node.transform, inheritFrom.transform)
        : node.transform;

    final textBody = _mergeTextBody(
      slide: node.textBody,
      layoutShape: layoutShape,
      masterShape: masterShape,
      placeholderType: effectiveType,
      masterStyles: masterStyles,
    );

    return PptxShape(
      transform: transform,
      placeholderType: effectiveType ?? node.placeholderType,
      placeholderIdx: node.placeholderIdx,
      presetGeometry: node.presetGeometry ?? inheritFrom?.presetGeometry,
      adjustValues: node.adjustValues.isNotEmpty
          ? node.adjustValues
          : (inheritFrom?.adjustValues ?? const {}),
      fill: node.fillStated ? node.fill : (node.fill ?? inheritFrom?.fill),
      outline: node.outline ?? inheritFrom?.outline,
      textBody: textBody,
      hidden: node.hidden,
      hyperlink: node.hyperlink,
      customGeometry: node.customGeometry ?? inheritFrom?.customGeometry,
      styleFontColor: node.styleFontColor,
      fillStated: node.fillStated,
      isConnector: node.isConnector,
    );
  }

  String? _effectivePlaceholderType(
    String? slideType,
    PptxShape? layoutShape,
    PptxShape? masterShape,
  ) {
    if (slideType != null) return slideType;
    return layoutShape?.placeholderType ??
        masterShape?.placeholderType ??
        'body';
  }

  PptxTextBody? _mergeTextBody({
    required PptxTextBody? slide,
    required PptxShape? layoutShape,
    required PptxShape? masterShape,
    required String? placeholderType,
    required PptxMasterStyles? masterStyles,
  }) {
    final layout = layoutShape?.textBody;
    final masterBody = masterShape?.textBody;
    if (slide == null) return null;
    // A null [masterStyles] means a plain (non-placeholder) shape: only the
    // paragraph and the shape's own list style apply.
    final plain = masterStyles == null;
    final styles = masterStyles ?? PptxMasterStyles.defaults;
    final isBody =
        !plain &&
        (placeholderType == 'body' ||
            placeholderType == 'obj' ||
            placeholderType == null);
    final isTitle = placeholderType == 'title' || placeholderType == 'ctrTitle';
    final (masterRun, masterAlign) = plain
        ? (const ComputedRunStyle(), TextAlign.left)
        : styles.defaultsFor(placeholderType);

    final props = slide.props.over(layout?.props).over(masterBody?.props);

    final paragraphs = <PptxParagraph>[];
    // Auto-number counters per level.
    final counters = <int, int>{};
    for (final para in slide.paragraphs) {
      // A reader that resolved the paragraph itself (legacy PPT, ODP) is
      // authoritative: runs carry `RunExplicit.all`, alignment / indent /
      // bullet are final.
      if (para.resolved) {
        paragraphs.add(para);
        continue;
      }
      final level = para.level < 0 ? 0 : (para.level > 8 ? 8 : para.level);
      final levelStyle = styles.levelForBody(level);

      // The chain of property sets, most specific first.
      PptxLevelProps? at(PptxTextBody? b) => b?.levels[level];
      final chain = <PptxLevelProps>[
        para.props,
        ?at(slide),
        ?at(layout),
        ?at(masterBody),
        if (!plain) ?styles.propsFor(placeholderType, level),
      ];
      T? firstOf<T>(T? Function(PptxLevelProps p) f) {
        for (final p in chain) {
          final v = f(p);
          if (v != null) return v;
        }
        return null;
      }

      final first = para.runs.isEmpty ? null : para.runs.first;
      final baseSize = _inheritedSize(
        first,
        slide: slide,
        layout: layout,
        masterBody: masterBody,
        level: level,
        masterStyles: plain ? null : styles,
        placeholderType: placeholderType,
        fallback: plain && para.runs.isNotEmpty
            ? para.runs.first.style.fontSizePt
            : masterRun.fontSizePt,
      );

      // --- alignment, margins ---
      final align = firstOf((p) => p.align) ?? masterAlign;
      var marL = firstOf((p) => p.marLeftPt);
      marL ??= isBody && styles.parsedBodyStyle ? levelStyle.marginLeftPt : 0.0;
      final indent = firstOf((p) => p.indentPt) ?? 0.0;

      // --- spacing ---
      double? spacing(double? pts, double? pct) =>
          pts ?? (pct == null ? null : pct * baseSize);
      double? before;
      double? after;
      for (final p in chain) {
        before ??= spacing(p.spaceBeforePt, p.spaceBeforePct);
        after ??= spacing(p.spaceAfterPt, p.spaceAfterPct);
      }
      final lnPct = firstOf((p) => p.lineSpacingPct);
      final lnPts = lnPct == null ? firstOf((p) => p.lineSpacingPt) : null;

      // --- bullet ---
      final noBullet = para.continuation || _bulletNone(chain);
      String? bullet;
      final rawText = para.runs.map((r) => r.text).join();
      if (!noBullet) {
        String? bulletChar;
        String? bulletFont;
        String? autoNum;
        int? autoStart;
        Color? bulletColor;
        double? bulletSize;
        for (final p in chain) {
          if (p.bulletNone) break;
          if (bulletChar == null && autoNum == null) {
            bulletChar = p.bullet;
            autoNum = p.autoNumber;
            autoStart = p.autoNumberStart;
            bulletFont = p.bulletFont;
          }
          bulletColor ??= p.bulletColor;
          bulletSize ??= p.bulletSizePct;
        }
        if (autoNum != null && _shouldPaintBullet(rawText, '1')) {
          // Deeper counters restart when a shallower level is numbered.
          counters.removeWhere((k, _) => k > level);
          final n = (counters[level] ?? ((autoStart ?? 1) - 1)) + 1;
          counters[level] = n;
          bullet = _autoNumber(autoNum, n);
        } else if (bulletChar != null) {
          counters.removeWhere((k, _) => k >= level);
          bullet = _shouldPaintBullet(rawText, bulletChar)
              ? _mapBullet(bulletChar, bulletFont)
              : null;
        }
        if (bullet != null) {
          // Resolved below into the paragraph.
          paragraphs.add(
            _paragraph(
              para,
              level: level,
              align: align,
              marL: marL,
              indent: indent,
              before: before,
              after: after,
              lnPct: lnPct,
              lnPts: lnPts,
              bullet: bullet,
              bulletColor: bulletColor,
              bulletSize: bulletSize,
              bulletFont: bulletFont,
              slide: slide,
              layout: layout,
              masterBody: masterBody,
              masterStyles: plain ? null : styles,
              masterRun: masterRun,
              placeholderType: placeholderType,
              isTitle: isTitle,
            ),
          );
          continue;
        }
        counters.removeWhere((k, _) => k >= level);
      } else if (!para.continuation) {
        counters.removeWhere((k, _) => k >= level);
      }

      paragraphs.add(
        _paragraph(
          para,
          level: level,
          align: align,
          marL: marL,
          indent: indent,
          before: before,
          after: after,
          lnPct: lnPct,
          lnPts: lnPts,
          bullet: null,
          slide: slide,
          layout: layout,
          masterBody: masterBody,
          masterStyles: plain ? null : styles,
          masterRun: masterRun,
          placeholderType: placeholderType,
          isTitle: isTitle,
        ),
      );
    }
    return PptxTextBody(
      paragraphs: paragraphs,
      listStyleRun: layout?.listStyleRun ?? slide.listStyleRun,
      listStyleAlign: layout?.listStyleAlign ?? slide.listStyleAlign,
      listStyleExplicit: slide.listStyleExplicit,
      props: props,
      levels: slide.levels,
    );
  }

  bool _bulletNone(List<PptxLevelProps> chain) {
    for (final p in chain) {
      if (p.bulletNone) return true;
      if (p.bullet != null || p.autoNumber != null) return false;
    }
    return false;
  }

  PptxParagraph _paragraph(
    PptxParagraph para, {
    required int level,
    required TextAlign align,
    required double marL,
    required double indent,
    required double? before,
    required double? after,
    required double? lnPct,
    required double? lnPts,
    required String? bullet,
    Color? bulletColor,
    double? bulletSize,
    String? bulletFont,
    required PptxTextBody slide,
    required PptxTextBody? layout,
    required PptxTextBody? masterBody,
    required PptxMasterStyles? masterStyles,
    required ComputedRunStyle masterRun,
    required String? placeholderType,
    required bool isTitle,
  }) {
    final runs = <PptxTextRun>[
      for (final run in para.runs)
        PptxTextRun(
          text: run.text,
          link: run.link,
          field: run.field,
          // A plain shape keeps its flags: its `p:style` font colour still
          // fills the colour it does not state.
          explicit: masterStyles == null ? run.explicit : RunExplicit.all,
          style: _mergeRunStyle(
            run,
            level: level,
            slide: slide,
            layout: layout,
            masterBody: masterBody,
            masterStyles: masterStyles,
            placeholderType: placeholderType,
            masterRun: masterRun,
          ),
        ),
    ];
    final p = para.props;
    return PptxParagraph(
      runs: runs,
      style: ComputedParaStyle(
        alignment: align,
        lineSpacingMultiple: lnPct == null
            ? para.style.lineSpacingMultiple
            : lnPct * pptNaturalLineHeight,
        lineSpacingExactPt: lnPts,
        spaceBeforePt: para.continuation ? 0 : (before ?? 0),
        spaceAfterPt: after ?? 0,
        indentLeftPt: marL,
        indentRightPt: para.style.indentRightPt,
        indentFirstPt: indent,
        contextualSpacing: para.style.contextualSpacing,
      ),
      bullet: bullet,
      level: level,
      props: p,
      continuation: para.continuation,
      bulletColor: bulletColor,
      bulletSizePct: bulletSize,
      bulletFont: bulletFont,
    );
  }

  /// The font size a run (or the paragraph's first run) ends up with, for
  /// resolving percentage spacing.
  double _inheritedSize(
    PptxTextRun? run, {
    required PptxTextBody slide,
    required PptxTextBody? layout,
    required PptxTextBody? masterBody,
    required int level,
    required PptxMasterStyles? masterStyles,
    required String? placeholderType,
    required double fallback,
  }) {
    if (run == null) return fallback;
    if (run.explicit.size) return run.style.fontSizePt;
    for (final b in [slide, layout, masterBody]) {
      final l = b?.levels[level];
      if (l != null && l.runExplicit.size && l.run != null) {
        return l.run!.fontSizePt;
      }
    }
    final m = masterStyles?.propsFor(placeholderType, level);
    if (m?.run != null && m!.runExplicit.size) return m.run!.fontSizePt;
    return fallback;
  }

  /// A bullet glyph that a symbol font would draw, as a Unicode character.
  static String _mapBullet(String ch, String? font) {
    final f = (font ?? '').toLowerCase();
    if (f.contains('wingdings') || f.contains('symbol')) {
      return switch (ch) {
        '§' || '' => '▪',
        'Ø' || '' => '➢',
        'ü' || '' => '✓',
        'v' || '' => '❖',
        'q' || '' => '❑',
        'l' || '' => '●',
        'n' || '' => '■',
        '·' || '' => '•',
        'o' => '○',
        _ => '•',
      };
    }
    if (ch == '') return '•';
    return ch;
  }

  static String _autoNumber(String type, int n) {
    String alpha(int n, {required bool upper}) {
      var v = n - 1;
      var s = '';
      do {
        s = String.fromCharCode((upper ? 65 : 97) + v % 26) + s;
        v = v ~/ 26 - 1;
      } while (v >= 0);
      return s;
    }

    String roman(int n, {required bool upper}) {
      const vals = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1];
      const syms = [
        'm',
        'cm',
        'd',
        'cd',
        'c',
        'xc',
        'l',
        'xl',
        'x',
        'ix',
        'v',
        'iv',
        'i',
      ];
      var x = n.clamp(1, 3999);
      final b = StringBuffer();
      for (var i = 0; i < vals.length; i++) {
        while (x >= vals[i]) {
          b.write(syms[i]);
          x -= vals[i];
        }
      }
      final s = b.toString();
      return upper ? s.toUpperCase() : s;
    }

    final base = type.startsWith('alphaLc')
        ? alpha(n, upper: false)
        : type.startsWith('alphaUc')
        ? alpha(n, upper: true)
        : type.startsWith('romanLc')
        ? roman(n, upper: false)
        : type.startsWith('romanUc')
        ? roman(n, upper: true)
        : '$n';
    if (type.endsWith('ParenBoth')) return '($base)';
    if (type.endsWith('ParenR')) return '$base)';
    if (type.endsWith('Period')) return '$base.';
    return base;
  }

  /// Skip prefixing a bullet when the paragraph text is already just a bullet glyph
  /// (common in poor convert output that emits literal `*` paragraphs).
  static bool _shouldPaintBullet(String rawText, String? bullet) {
    if (bullet == null || bullet.isEmpty) return false;
    final t = rawText.trim();
    if (t.isEmpty) return false;
    const literalBullets = {'*', '•', '–', '-', '·', '○', '●'};
    return !literalBullets.contains(t);
  }

  ComputedRunStyle _mergeRunStyle(
    PptxTextRun run, {
    required int level,
    required PptxTextBody slide,
    required PptxTextBody? layout,
    required PptxTextBody? masterBody,
    required PptxMasterStyles? masterStyles,
    required String? placeholderType,
    required ComputedRunStyle masterRun,
  }) {
    final style = run.style;
    final explicit = run.explicit;
    if (explicit.size &&
        explicit.color &&
        explicit.family &&
        explicit.bold &&
        explicit.caps &&
        explicit.spacing &&
        explicit.baseline) {
      return style;
    }
    // The run's list-style ancestors (own `lstStyle`, layout, master
    // placeholder), then the master's text style at this level.
    final steps = <(ComputedRunStyle, RunExplicit)>[];
    for (final b in [slide, layout, masterBody]) {
      final l = b?.levels[level];
      if (l != null && l.run != null) steps.add((l.run!, l.runExplicit));
    }
    if (masterStyles != null) {
      final m = masterStyles.propsFor(placeholderType, level);
      final levelRun =
          m?.run ??
          _levelRunFallback(masterStyles, placeholderType, level, masterRun);
      steps.add((levelRun, RunExplicit.all));
    }

    T pick<T>(
      bool own,
      T ownValue,
      bool Function(RunExplicit e) has,
      T Function(ComputedRunStyle s) get,
    ) {
      if (own) return ownValue;
      for (final (s, e) in steps) {
        if (has(e)) return get(s);
      }
      return ownValue;
    }

    final size = pick(
      explicit.size,
      style.fontSizePt,
      (e) => e.size,
      (s) => s.fontSizePt,
    );
    final color = pick(
      explicit.color,
      style.color,
      (e) => e.color,
      (s) => s.color,
    );
    final family = pick(
      explicit.family,
      style.fontFamily,
      (e) => e.family,
      (s) => s.fontFamily,
    );
    final bold = pick(explicit.bold, style.bold, (e) => e.bold, (s) => s.bold);
    final (smallCaps, allCaps) = pick(
      explicit.caps,
      (style.smallCaps, style.allCaps),
      (e) => e.caps,
      (s) => (s.smallCaps, s.allCaps),
    );
    final spacing = pick(
      explicit.spacing,
      style.letterSpacingPt,
      (e) => e.spacing,
      (s) => s.letterSpacingPt,
    );
    final (vertAlign, shift) = pick(
      explicit.baseline,
      (style.vertAlign, style.baselineShift),
      (e) => e.baseline,
      (s) => (s.vertAlign, s.baselineShift),
    );
    var italic = style.italic;
    if (!italic) {
      for (final (s, _) in steps) {
        if (s.italic) {
          italic = true;
          break;
        }
      }
    }

    return style.copyWith(
      fontFamily: family,
      fontSizePt: size,
      bold: bold,
      italic: italic,
      color: color,
      letterSpacingPt: spacing,
      smallCaps: smallCaps,
      allCaps: allCaps,
      vertAlign: vertAlign,
      baselineShift: shift,
    );
  }

  ComputedRunStyle _levelRunFallback(
    PptxMasterStyles styles,
    String? type,
    int level,
    ComputedRunStyle defaults,
  ) {
    final isBody = type == 'body' || type == 'obj' || type == null;
    return isBody ? styles.levelForBody(level).run : defaults;
  }

  PptxShape? _pickInheritSource(
    PptxShape slideShape,
    PptxShape? layoutShape,
    PptxShape? masterShape,
  ) {
    // Layout placeholders often omit xfrm (`<p:spPr/>`); skip zero-size sources.
    bool usable(PptxShape? s) =>
        s != null && s.transform.width > 0 && s.transform.height > 0;

    if (_needsInherit(slideShape)) {
      if (usable(layoutShape)) return layoutShape;
      if (usable(masterShape)) return masterShape;
    }
    if (usable(layoutShape)) return layoutShape;
    if (usable(masterShape)) return masterShape;
    return layoutShape ?? masterShape;
  }

  bool _needsInherit(PptxShape s) =>
      s.fill == null ||
      s.transform.width <= 0 ||
      s.transform.height <= 0 ||
      s.presetGeometry == null;

  ShapeTransform _mergeTransform(ShapeTransform slide, ShapeTransform inherit) {
    var t = slide;
    if (t.width <= 0 || t.height <= 0) {
      t = t.copyWith(width: inherit.width, height: inherit.height);
    }
    if (t.x == 0 && t.y == 0 && (inherit.x != 0 || inherit.y != 0)) {
      t = t.copyWith(x: inherit.x, y: inherit.y);
    }
    return t;
  }

  PptxShape? _findPlaceholder(
    List<PptxShapeNode> nodes,
    String? type,
    int? idx,
  ) {
    for (final n in nodes) {
      final found = _findPlaceholderInTree(n, type, idx);
      if (found != null) return found;
    }
    if (type != null) {
      final alt = _altPlaceholderType(type);
      if (alt != null) {
        for (final n in nodes) {
          final found = _findPlaceholderInTree(n, alt, idx);
          if (found != null) return found;
        }
      }
    }
    return null;
  }

  String? _altPlaceholderType(String type) {
    switch (type) {
      case 'title':
        return 'ctrTitle';
      case 'ctrTitle':
        return 'title';
      default:
        return null;
    }
  }

  PptxShape? _findPlaceholderInTree(
    PptxShapeNode node,
    String? type,
    int? idx,
  ) {
    if (node is PptxGroup) {
      for (final c in node.children) {
        final found = _findPlaceholderInTree(c, type, idx);
        if (found != null) return found;
      }
      return null;
    }
    if (node is! PptxShape) return null;
    if (node.placeholderType == null && node.placeholderIdx == null) {
      return null;
    }

    if (idx != null && node.placeholderIdx != null) {
      if (node.placeholderIdx == idx) {
        if (type == null ||
            node.placeholderType == null ||
            node.placeholderType == type) {
          return node;
        }
      }
      // Idx present on both but mismatched → not a match.
      if (node.placeholderIdx != idx) return null;
    }

    if (type != null) {
      if (node.placeholderType == type) return node;
      return null;
    }

    // Type omitted on slide (common for body): prefer idx match already handled.
    return null;
  }
}
