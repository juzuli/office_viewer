import 'dart:typed_data';

import '../legacy_common.dart';
import '../odraw/odraw_records.dart';
import 'ppt_records.dart';

// Text records of [MS-PPT]: the text atoms, `StyleTextPropAtom` (paragraph and
// character runs), `TxMasterStyleAtom` (per text type defaults) and
// `TextRulerAtom`. Parsed into small value classes whose fields are null when
// the file does not set them, so styles can be layered.

/// `ColorIndexStruct`: an explicit RGB (`index == 0xFE`) or an index into the
/// slide's colour scheme (0..7). Anything else means "not specified".
class PptColorIdx {
  const PptColorIdx(this.r, this.g, this.b, this.index);

  final int r, g, b, index;

  bool get isRgb => index == 0xFE;
  bool get isScheme => index <= 7;

  @override
  String toString() => 'PptColorIdx($r,$g,$b,#$index)';
}

/// `TextCFException` (character formatting); null fields are unset.
class PptCF {
  const PptCF({
    this.bold,
    this.italic,
    this.underline,
    this.shadow,
    this.fontRef,
    this.size,
    this.color,
    this.position,
  });

  final bool? bold, italic, underline, shadow;

  /// Index into the document's font collection.
  final int? fontRef;

  /// Font size in points.
  final int? size;
  final PptColorIdx? color;

  /// Super/subscript offset in percent of the font size.
  final int? position;

  static const empty = PptCF();

  /// This style with every field [over] sets replaced.
  PptCF overlay(PptCF over) => PptCF(
    bold: over.bold ?? bold,
    italic: over.italic ?? italic,
    underline: over.underline ?? underline,
    shadow: over.shadow ?? shadow,
    fontRef: over.fontRef ?? fontRef,
    size: over.size ?? size,
    color: over.color ?? color,
    position: over.position ?? position,
  );

  static PptCF read(LeCursor c) {
    final masks = c.u32();
    bool? bold, italic, underline, shadow;
    int? fontRef, size, position;
    PptColorIdx? color;
    // bold, italic, underline, shadow, fehint, kumi, emboss, fHasStyle
    if (masks & 0x3EB7 != 0) {
      final f = c.u16();
      if (masks & 0x1 != 0) bold = f & 0x1 != 0;
      if (masks & 0x2 != 0) italic = f & 0x2 != 0;
      if (masks & 0x4 != 0) underline = f & 0x4 != 0;
      if (masks & 0x10 != 0) shadow = f & 0x10 != 0;
    }
    if (masks & 0x10000 != 0) fontRef = c.u16(); // typeface
    if (masks & 0x200000 != 0) c.u16(); // oldEATypeface
    if (masks & 0x400000 != 0) c.u16(); // ansiTypeface
    if (masks & 0x800000 != 0) c.u16(); // symbolTypeface
    if (masks & 0x20000 != 0) size = c.u16(); // size
    if (masks & 0x40000 != 0) color = _color(c); // color
    if (masks & 0x80000 != 0) position = c.i16(); // position
    return PptCF(
      bold: bold,
      italic: italic,
      underline: underline,
      shadow: shadow,
      fontRef: fontRef,
      size: size,
      color: color,
      position: position,
    );
  }
}

/// `TextPFException` (paragraph formatting); null fields are unset. Lengths
/// are in master units (576 per inch).
class PptPF {
  const PptPF({
    this.hasBullet,
    this.bulletChar,
    this.bulletFontRef,
    this.bulletSize,
    this.bulletColor,
    this.align,
    this.lineSpacing,
    this.spaceBefore,
    this.spaceAfter,
    this.leftMargin,
    this.indent,
    this.defaultTab,
  });

  final bool? hasBullet;
  final int? bulletChar;
  final int? bulletFontRef;

  /// Percent of the text size when positive, points when negative.
  final int? bulletSize;
  final PptColorIdx? bulletColor;

  /// 0 left, 1 centre, 2 right, 3 justify.
  final int? align;

  /// Positive: percent (100 = single); negative: master units, exact.
  final int? lineSpacing;

  /// Same convention as [lineSpacing] (percent of a line, or master units).
  final int? spaceBefore, spaceAfter;

  /// Text start and first-line (bullet) position, from the box edge.
  final int? leftMargin, indent;
  final int? defaultTab;

  static const empty = PptPF();

  PptPF overlay(PptPF over) => PptPF(
    hasBullet: over.hasBullet ?? hasBullet,
    bulletChar: over.bulletChar ?? bulletChar,
    bulletFontRef: over.bulletFontRef ?? bulletFontRef,
    bulletSize: over.bulletSize ?? bulletSize,
    bulletColor: over.bulletColor ?? bulletColor,
    align: over.align ?? align,
    lineSpacing: over.lineSpacing ?? lineSpacing,
    spaceBefore: over.spaceBefore ?? spaceBefore,
    spaceAfter: over.spaceAfter ?? spaceAfter,
    leftMargin: over.leftMargin ?? leftMargin,
    indent: over.indent ?? indent,
    defaultTab: over.defaultTab ?? defaultTab,
  );

  PptPF copyWithMargins({int? leftMargin, int? indent}) => PptPF(
    hasBullet: hasBullet,
    bulletChar: bulletChar,
    bulletFontRef: bulletFontRef,
    bulletSize: bulletSize,
    bulletColor: bulletColor,
    align: align,
    lineSpacing: lineSpacing,
    spaceBefore: spaceBefore,
    spaceAfter: spaceAfter,
    leftMargin: leftMargin ?? this.leftMargin,
    indent: indent ?? this.indent,
    defaultTab: defaultTab,
  );

  static PptPF read(LeCursor c) {
    final masks = c.u32();
    bool? hasBullet;
    int? bulletChar, bulletFontRef, bulletSize;
    int? align, lineSpacing, spaceBefore, spaceAfter;
    int? leftMargin, indent, defaultTab;
    PptColorIdx? bulletColor;
    var bulletFlags = 0;
    if (masks & 0xF != 0) bulletFlags = c.u16();
    if (masks & 0x1 != 0) hasBullet = bulletFlags & 0x1 != 0;
    if (masks & 0x80 != 0) bulletChar = c.u16();
    if (masks & 0x10 != 0) bulletFontRef = c.u16();
    if (masks & 0x40 != 0) bulletSize = c.i16();
    if (masks & 0x20 != 0) bulletColor = _color(c);
    if (masks & 0x800 != 0) align = c.u16();
    if (masks & 0x1000 != 0) lineSpacing = c.i16();
    if (masks & 0x2000 != 0) spaceBefore = c.i16();
    if (masks & 0x4000 != 0) spaceAfter = c.i16();
    if (masks & 0x100 != 0) leftMargin = c.i16();
    if (masks & 0x200 != 0) c.i16(); // legacy bullet offset
    if (masks & 0x400 != 0) indent = c.i16();
    if (masks & 0x8000 != 0) defaultTab = c.i16();
    if (masks & 0x100000 != 0) {
      final n = c.u16();
      c.skip(n * 4); // tab stops (position, type)
    }
    if (masks & 0x10000 != 0) c.u16(); // fontAlign
    if (masks & 0xE0000 != 0) c.u16(); // wrap flags
    if (masks & 0x200000 != 0) c.u16(); // text direction
    return PptPF(
      hasBullet: hasBullet,
      bulletChar: bulletChar,
      bulletFontRef: bulletFontRef,
      bulletSize: bulletSize,
      bulletColor: bulletColor,
      align: align,
      lineSpacing: lineSpacing,
      spaceBefore: spaceBefore,
      spaceAfter: spaceAfter,
      leftMargin: leftMargin,
      indent: indent,
      defaultTab: defaultTab,
    );
  }
}

PptColorIdx? _color(LeCursor c) {
  final r = c.u8(), g = c.u8(), b = c.u8(), i = c.u8();
  if (i == 0xFE || i <= 7) return PptColorIdx(r, g, b, i);
  return null;
}

/// One level of a master text style.
class PptLevelStyle {
  const PptLevelStyle(this.pf, this.cf);

  final PptPF pf;
  final PptCF cf;
}

/// Parses a `TxMasterStyleAtom` ([record]'s `recInstance` is the text type):
/// up to five indent levels of paragraph + character defaults. Each returned
/// level is complete: the file stores level `n` as the changes to level
/// `n - 1`, which are applied here.
List<PptLevelStyle> parseTxMasterStyle(OdRecord record) {
  final out = <PptLevelStyle>[];
  try {
    final c = LeCursor(record.data);
    final levels = c.u16();
    final hasLevelField = record.inst >= 5;
    // A level lists only what differs from the level above it.
    var pf = PptPF.empty;
    var cf = PptCF.empty;
    for (var i = 0; i < levels && i < 5; i++) {
      if (hasLevelField) c.u16();
      pf = pf.overlay(PptPF.read(c));
      cf = cf.overlay(PptCF.read(c));
      out.add(PptLevelStyle(pf, cf));
    }
  } on RangeError {
    // Keep the levels read so far.
  }
  return out;
}

/// `StyleTextPropAtom`: paragraph runs and character runs over the text.
///
/// Lookups are binary searches over the cumulative run ends, so a text with
/// many paragraphs and many runs stays linear overall.
class PptStyleRuns {
  PptStyleRuns(this.paragraphs, this.characters)
    : _paraEnds = _ends([for (final p in paragraphs) p.$1]),
      _charEnds = _ends([for (final c in characters) c.$1]);

  static final empty = PptStyleRuns(const [], const []);

  /// (characters covered, indent level, formatting).
  final List<(int, int, PptPF)> paragraphs;

  /// (characters covered, formatting).
  final List<(int, PptCF)> characters;

  final List<int> _paraEnds;
  final List<int> _charEnds;

  static List<int> _ends(List<int> counts) {
    final out = <int>[];
    var at = 0;
    for (final n in counts) {
      at += n;
      out.add(at);
    }
    return out;
  }

  /// Index of the first run whose end is past [offset], or -1.
  static int _runAt(List<int> ends, int offset) {
    var lo = 0, hi = ends.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (ends[mid] > offset) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo < ends.length ? lo : -1;
  }

  /// The paragraph run covering character [offset].
  (int, PptPF)? paragraphAt(int offset) {
    final i = _runAt(_paraEnds, offset);
    return i < 0 ? null : (paragraphs[i].$2, paragraphs[i].$3);
  }

  /// The character formatting at [offset].
  PptCF characterAt(int offset) {
    final i = _runAt(_charEnds, offset);
    return i < 0 ? PptCF.empty : characters[i].$2;
  }

  /// Offsets in `[start, end)` where the character formatting changes.
  List<int> characterBoundaries(int start, int end) {
    final out = <int>[];
    var i = _runAt(_charEnds, start);
    if (i < 0) return out;
    for (; i < _charEnds.length; i++) {
      final at = _charEnds[i];
      if (at >= end) break;
      if (at > start) out.add(at);
    }
    return out;
  }
}

/// Parses a `StyleTextPropAtom`. [textLength] is the number of characters of
/// the text; the runs cover one more (the final paragraph end).
PptStyleRuns parseStyleTextProp(OdRecord record, int textLength) {
  final paragraphs = <(int, int, PptPF)>[];
  final characters = <(int, PptCF)>[];
  try {
    final c = LeCursor(record.data);
    var covered = 0;
    while (covered < textLength + 1 && c.remaining >= 10) {
      final n = c.u32();
      final level = c.u16();
      final pf = PptPF.read(c);
      paragraphs.add((n, level, pf));
      covered += n;
      if (n == 0) break;
    }
    covered = 0;
    while (covered < textLength + 1 && c.remaining >= 8) {
      final n = c.u32();
      final cf = PptCF.read(c);
      characters.add((n, cf));
      covered += n;
      if (n == 0) break;
    }
  } on RangeError {
    // Truncated: keep what was read.
  }
  return PptStyleRuns(paragraphs, characters);
}

/// `TextRulerAtom`: per indent level margins (master units) and tab size.
class PptRuler {
  const PptRuler({
    this.defaultTab,
    this.leftMargin = const [null, null, null, null, null],
    this.indent = const [null, null, null, null, null],
  });

  final int? defaultTab;
  final List<int?> leftMargin;
  final List<int?> indent;
}

PptRuler? parseTextRuler(OdRecord record) {
  try {
    final c = LeCursor(record.data);
    final masks = c.u32();
    int? defaultTab;
    final left = List<int?>.filled(5, null);
    final ind = List<int?>.filled(5, null);
    if (masks & 0x2 != 0) c.i16(); // cLevels
    if (masks & 0x1 != 0) defaultTab = c.i16();
    if (masks & 0x4 != 0) {
      final n = c.u16();
      c.skip(n * 4);
    }
    for (var i = 0; i < 5; i++) {
      if (masks & (0x8 << i) != 0) left[i] = c.i16();
      if (masks & (0x100 << i) != 0) ind[i] = c.i16();
    }
    return PptRuler(defaultTab: defaultTab, leftMargin: left, indent: ind);
  } on RangeError {
    return null;
  }
}

/// Text of one run of a text box or an outline entry, before styling.
class PptRawText {
  PptRawText({
    required this.textType,
    required this.text,
    PptStyleRuns? styles,
    this.ruler,
    this.links = const [],
  }) : styles = styles ?? PptStyleRuns.empty;

  final int textType;

  /// The characters, paragraphs separated by `\r`, soft line breaks `\v`.
  final String text;
  final PptStyleRuns styles;
  final PptRuler? ruler;

  /// Hyperlinked character ranges: (start, end, `exHyperlinkId`).
  final List<(int, int, int)> links;
}

/// Reads the text a sequence of sibling records describes: each
/// `TextHeaderAtom` starts a text, followed by `TextCharsAtom` or
/// `TextBytesAtom`, `StyleTextPropAtom`, `TextRulerAtom` and the interactive
/// info that links character ranges. Used for a `ClientTextbox` and for the
/// `SlideAtomsSet` of a `SlideListWithText`.
List<PptRawText> readTextRuns(Iterable<OdRecord> records) {
  final out = <PptRawText>[];
  int? type;
  String? text;
  OdRecord? styleRec;
  PptRuler? ruler;
  var links = <(int, int, int)>[];
  int? pendingLink;

  void flush() {
    if (type != null && text != null) {
      out.add(
        PptRawText(
          textType: type!,
          text: text!,
          styles: styleRec == null
              ? PptStyleRuns.empty
              : parseStyleTextProp(styleRec!, text!.length),
          ruler: ruler,
          links: links,
        ),
      );
    }
    type = null;
    text = null;
    styleRec = null;
    ruler = null;
    links = [];
    pendingLink = null;
  }

  for (final r in records) {
    switch (r.type) {
      case PptType.textHeaderAtom:
        flush();
        type = r.length >= 4 ? LeCursor(r.data).u32() : PptTextType.other;
      case PptType.textCharsAtom:
        // A text box without a header atom is an "other" text.
        type ??= PptTextType.other;
        text = decodeUtf16Le(r.data, 0, r.length ~/ 2);
      case PptType.textBytesAtom:
        type ??= PptTextType.other;
        text = decodeCp1252(r.data);
      case PptType.styleTextPropAtom:
        styleRec = r;
      case PptType.textRulerAtom:
        ruler = parseTextRuler(r);
      case PptType.interactiveInfo:
        pendingLink = _exHyperlinkOf(r);
      case PptType.txInteractiveInfoAtom:
        if (r.length >= 8 && pendingLink != null) {
          final c = LeCursor(r.data);
          final s = c.u32(), e = c.u32();
          if (links.length < 4096) links.add((s, e, pendingLink!));
        }
        pendingLink = null;
    }
  }
  flush();
  return out;
}

/// The `exHyperlinkIdRef` of an `InteractiveInfo` container whose action is
/// "hyperlink" (4), or null.
int? _exHyperlinkOf(OdRecord info) {
  final atom = info.child(PptType.interactiveInfoAtom);
  if (atom == null || atom.length < 9) return null;
  final c = LeCursor(atom.data);
  c.u32(); // soundIdRef
  final id = c.u32();
  final action = c.u8();
  return action == 4 || action == 3 ? id : null;
}

/// The `exHyperlinkIdRef` of a shape-level `InteractiveInfo` in [records].
int? findShapeHyperlink(Iterable<OdRecord> records) {
  for (final r in records) {
    if (r.type == PptType.interactiveInfo) {
      final id = _exHyperlinkOf(r);
      if (id != null) return id;
    }
  }
  return null;
}

/// Little helper for tests and tools: the text a record holds.
String pptRecordText(OdRecord r) => r.type == PptType.textBytesAtom
    ? decodeCp1252(r.data)
    : decodeUtf16Le(Uint8List.sublistView(r.data), 0, r.length ~/ 2);
