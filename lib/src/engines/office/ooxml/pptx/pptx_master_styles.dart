import 'dart:ui';

import 'package:xml/xml.dart';

import '../../model/style.dart';
import '../theme/color.dart';
import '../theme/theme.dart';
import 'pptx_ir.dart' show PptxLevelProps;
import 'pptx_text_props.dart';

/// Per-level body defaults from slide master `bodyStyle` / `lvlNpPr`.
class PptxLevelStyle {
  const PptxLevelStyle({
    required this.run,
    this.align = TextAlign.left,
    this.bullet,
    this.marginLeftPt = 0,
  });

  final ComputedRunStyle run;
  final TextAlign align;
  final String? bullet;
  final double marginLeftPt;
}

/// Text defaults from slide master `titleStyle` / `bodyStyle` / `otherStyle`.
class PptxMasterStyles {
  const PptxMasterStyles({
    this.title = const ComputedRunStyle(fontSizePt: 44),
    this.titleAlign = TextAlign.center,
    this.bodyLevels = const [
      PptxLevelStyle(
        run: ComputedRunStyle(fontSizePt: 32),
        // No invented bullet: only apply when [parsedBodyStyle] is true.
        marginLeftPt: 27,
      ),
    ],
    this.other = const ComputedRunStyle(fontSizePt: 18),
    this.otherAlign = TextAlign.left,
    this.parsedBodyStyle = false,
    this.titleProps = const [],
    this.bodyProps = const [],
    this.otherProps = const [],
  });

  /// Full paragraph properties per level of `titleStyle` / `bodyStyle` /
  /// `otherStyle` (spacing, indents, bullets) for the inheritance chain.
  final List<PptxLevelProps> titleProps;
  final List<PptxLevelProps> bodyProps;
  final List<PptxLevelProps> otherProps;

  /// The master text-style props of placeholder [type] at 0-based [level],
  /// or null when the master has none.
  PptxLevelProps? propsFor(String? type, int level) {
    final list = switch (type) {
      'title' || 'ctrTitle' => titleProps,
      'body' || 'obj' || 'subTitle' || null => bodyProps,
      _ => otherProps,
    };
    if (list.isEmpty) return null;
    return level < list.length ? list[level] : list.last;
  }

  final ComputedRunStyle title;
  final TextAlign titleAlign;

  /// Body placeholder levels (index 0 = `lvl1pPr`, 1 = `lvl2pPr`, …).
  final List<PptxLevelStyle> bodyLevels;
  final ComputedRunStyle other;
  final TextAlign otherAlign;

  /// True when the slide master XML contained a `bodyStyle` block.
  /// Empty masters from convert tools must not invent bullets for every body para.
  final bool parsedBodyStyle;

  ComputedRunStyle get body => bodyLevels.isNotEmpty
      ? bodyLevels.first.run
      : const ComputedRunStyle(fontSizePt: 32);

  TextAlign get bodyAlign =>
      bodyLevels.isNotEmpty ? bodyLevels.first.align : TextAlign.left;

  String? get bodyBullet =>
      parsedBodyStyle && bodyLevels.isNotEmpty ? bodyLevels.first.bullet : null;

  static const PptxMasterStyles defaults = PptxMasterStyles();

  PptxLevelStyle levelForBody(int level) {
    if (bodyLevels.isEmpty) {
      return PptxLevelStyle(
        run: const ComputedRunStyle(fontSizePt: 32),
        bullet: parsedBodyStyle ? '•' : null,
        marginLeftPt: 27.0 + level * 24.0,
      );
    }
    if (level < bodyLevels.length) return bodyLevels[level];
    final last = bodyLevels.last;
    return PptxLevelStyle(
      run: last.run,
      align: last.align,
      bullet: last.bullet,
      marginLeftPt: last.marginLeftPt + (level - bodyLevels.length + 1) * 24.0,
    );
  }

  static PptxMasterStyles parse(
    String? masterXml,
    ThemeColorResolver colors,
    ThemeFontScheme fonts,
  ) {
    if (masterXml == null || masterXml.isEmpty) return defaults;
    try {
      final doc = XmlDocument.parse(masterXml);
      ComputedRunStyle? title;
      TextAlign? titleAlign;
      List<PptxLevelStyle>? bodyLevels;
      var parsedBodyStyle = false;
      ComputedRunStyle? other;
      TextAlign? otherAlign;
      var titleProps = const <PptxLevelProps>[];
      var bodyProps = const <PptxLevelProps>[];
      var otherProps = const <PptxLevelProps>[];

      for (final el in doc.descendants.whereType<XmlElement>()) {
        final local = el.name.local;
        if (local == 'titleStyle') {
          final parsed = _parseLevel(
            el,
            colors,
            fonts,
            fallbackSize: 44,
            major: true,
            levelIndex: 0,
          );
          if (parsed != null) {
            title = parsed.run;
            titleAlign = parsed.align;
          }
          titleProps = _levelProps(el, colors, fonts, 44, true);
        } else if (local == 'bodyStyle') {
          parsedBodyStyle = true;
          bodyProps = _levelProps(el, colors, fonts, 32, false);
          bodyLevels = _parseAllLevels(
            el,
            colors,
            fonts,
            fallbackSize: 32,
            major: false,
          );
        } else if (local == 'otherStyle') {
          final parsed = _parseLevel(
            el,
            colors,
            fonts,
            fallbackSize: 18,
            major: false,
            levelIndex: 0,
          );
          if (parsed != null) {
            other = parsed.run;
            otherAlign = parsed.align;
          }
          otherProps = _levelProps(el, colors, fonts, 18, false);
        }
      }

      return PptxMasterStyles(
        title: title ?? defaults.title,
        titleAlign: titleAlign ?? defaults.titleAlign,
        bodyLevels: bodyLevels ?? defaults.bodyLevels,
        other: other ?? defaults.other,
        otherAlign: otherAlign ?? defaults.otherAlign,
        parsedBodyStyle: parsedBodyStyle,
        titleProps: titleProps,
        bodyProps: bodyProps,
        otherProps: otherProps,
      );
    } catch (_) {
      return defaults;
    }
  }

  (ComputedRunStyle, TextAlign?) _styleForPlaceholder(String? type) {
    switch (type) {
      case 'title':
      case 'ctrTitle':
        return (title, titleAlign);
      case 'body':
      case 'obj':
        return (body, bodyAlign);
      case 'subTitle':
        // A subtitle takes the body style (its layout usually overrides the
        // bullet, alignment and colour).
        return (body, bodyAlign);
      default:
        return (other, otherAlign);
    }
  }

  /// Defaults for a placeholder type (size/color/font + alignment).
  (ComputedRunStyle style, TextAlign align) defaultsFor(String? type) {
    final (style, align) = _styleForPlaceholder(type);
    return (style, align ?? TextAlign.left);
  }
}

List<PptxLevelStyle> _parseAllLevels(
  XmlElement block,
  ThemeColorResolver colors,
  ThemeFontScheme fonts, {
  required double fallbackSize,
  required bool major,
}) {
  final byIndex = <int, PptxLevelStyle>{};
  for (final child in block.descendants.whereType<XmlElement>()) {
    final local = child.name.local;
    final match = RegExp(r'^lvl(\d+)pPr$').firstMatch(local);
    if (match == null) continue;
    final idx = int.parse(match.group(1)!) - 1;
    if (idx < 0) continue;
    final parsed = _parseLevelElement(
      child,
      colors,
      fonts,
      fallbackSize: (fallbackSize - idx * 4).clamp(12, fallbackSize).toDouble(),
      major: major,
    );
    byIndex[idx] = parsed;
  }
  if (byIndex.isEmpty) {
    return [
      PptxLevelStyle(
        run: ComputedRunStyle(
          fontSizePt: fallbackSize,
          fontFamily: major ? fonts.majorLatin : fonts.minorLatin,
        ),
        bullet: '•',
        marginLeftPt: 27,
      ),
    ];
  }
  final max = byIndex.keys.reduce((a, b) => a > b ? a : b);
  return [for (var i = 0; i <= max; i++) byIndex[i] ?? byIndex[0]!];
}

PptxLevelStyle? _parseLevel(
  XmlElement block,
  ThemeColorResolver colors,
  ThemeFontScheme fonts, {
  required double fallbackSize,
  required bool major,
  required int levelIndex,
}) {
  final levels = _parseAllLevels(
    block,
    colors,
    fonts,
    fallbackSize: fallbackSize,
    major: major,
  );
  if (levels.isEmpty) return null;
  return levelIndex < levels.length ? levels[levelIndex] : levels.last;
}

List<PptxLevelProps> _levelProps(
  XmlElement block,
  ThemeColorResolver colors,
  ThemeFontScheme fonts,
  double fallbackSize,
  bool major,
) {
  final byIndex = <int, PptxLevelProps>{};
  for (final child in block.childElements) {
    final m = RegExp(r'^lvl(\d)pPr$').firstMatch(child.name.local);
    if (m == null) continue;
    final idx = int.parse(m.group(1)!) - 1;
    byIndex[idx] = parseLevelProps(
      child,
      colors,
      fonts,
      major: major,
      baseSize: (fallbackSize - idx * 4).clamp(12, fallbackSize).toDouble(),
    );
  }
  if (byIndex.isEmpty) return const [];
  final max = byIndex.keys.reduce((a, b) => a > b ? a : b);
  return [
    for (var i = 0; i <= max; i++)
      byIndex[i] ?? byIndex[i - 1 < 0 ? 0 : i - 1] ?? PptxLevelProps.empty,
  ];
}

PptxLevelStyle _parseLevelElement(
  XmlElement lvl,
  ThemeColorResolver colors,
  ThemeFontScheme fonts, {
  required double fallbackSize,
  required bool major,
}) {
  final props = parseLevelProps(
    lvl,
    colors,
    fonts,
    major: major,
    baseSize: fallbackSize,
  );
  final run =
      props.run ??
      ComputedRunStyle(
        fontSizePt: fallbackSize,
        fontFamily: major ? fonts.majorLatin : fonts.minorLatin,
      );
  final marL = props.marLeftPt ?? 0;
  return PptxLevelStyle(
    run: run,
    align: props.align ?? TextAlign.left,
    bullet: props.bulletNone ? null : props.bullet,
    marginLeftPt: marL > 0 ? marL : 0.0,
  );
}
