import 'dart:typed_data';

/// Single property modifiers ([MS-DOC] 2.6) and the property bags they fill.
///
/// A `grpprl` is a run of `Prl`s: a 2-byte opcode (`ispmd` bits 0-8, `fSpec`
/// bit 9, `sgc` bits 10-12 = group, `spra` bits 13-15 = operand size class)
/// followed by an operand. [readSprms] walks them, skipping any opcode by its
/// operand size; the `apply*` functions decode the ones the reader renders
/// into [CharProps], [ParaProps] (with [TableProps]) and [SectionProps].
/// Unknown opcodes never fail: they are skipped (and counted through
/// [SprmStats]).

/// Opcodes the reader decodes.
abstract final class Sp {
  // Character (sgc 2).
  static const cFSpec = 0x0855;
  static const cFData = 0x0806;
  static const cFOle2 = 0x080A;
  static const cFFldVanish = 0x0802;
  static const cPicLocation = 0x6A03;
  static const cSymbol = 0x6A09;
  static const cHighlight = 0x2A0C;
  static const cIstd = 0x4A30;
  static const cDefault = 0x2A32;
  static const cPlain = 0x2A33;
  static const cFBold = 0x0835;
  static const cFItalic = 0x0836;
  static const cFStrike = 0x0837;
  static const cFOutline = 0x0838;
  static const cFShadow = 0x0839;
  static const cFSmallCaps = 0x083A;
  static const cFCaps = 0x083B;
  static const cFVanish = 0x083C;
  static const cKul = 0x2A3E;
  static const cIco = 0x2A42;
  static const cHps = 0x4A43;
  static const cHpsPos = 0x4845;
  static const cIss = 0x2A48;
  static const cRgFtc0 = 0x4A4F;
  static const cRgFtc1 = 0x4A50;
  static const cRgFtc2 = 0x4A51;
  static const cFDStrike = 0x2A53;
  static const cFImprint = 0x0854;
  static const cFEmboss = 0x0858;
  static const cCv = 0x6870;
  static const cDxaSpace = 0x8840;

  // Paragraph (sgc 1).
  static const pIstd = 0x4600;
  static const pJc80 = 0x2403;
  static const pFKeep = 0x2405;
  static const pFKeepFollow = 0x2406;
  static const pFPageBreakBefore = 0x2407;
  static const pIlvl = 0x260A;
  static const pIlfo = 0x460B;
  static const pDxaRight80 = 0x840E;
  static const pDxaLeft80 = 0x840F;
  static const pDxaLeft180 = 0x8411;
  static const pDyaLine = 0x6412;
  static const pDyaBefore = 0xA413;
  static const pDyaAfter = 0xA414;
  static const pChgTabs = 0xC615;
  static const pChgTabsPapx = 0xC60D;
  static const pFInTable = 0x2416;
  static const pFTtp = 0x2417;
  static const pBrcBottom80 = 0x6426;
  static const pFWidowControl = 0x2431;
  static const pOutLvl = 0x2640;
  static const pHugePapx = 0x6646;
  static const pItap = 0x6649;
  static const pFInnerTableCell = 0x244B;
  static const pFInnerTtp = 0x244C;
  static const pBrcBottom = 0xC650;
  static const pDxaRight = 0x845D;
  static const pDxaLeft = 0x845E;
  static const pDxaLeft1 = 0x8460;
  static const pJc = 0x2461;
  static const pFBiDi = 0x2441;

  // Table (sgc 5).
  static const tJc90 = 0x5400;
  static const tDxaLeft = 0x9601;
  static const tTableHeader = 0x3404;
  static const tTableBorders80 = 0xD605;
  static const tDyaRowHeight = 0x9407;
  static const tDefTable = 0xD608;
  static const tDefTableShd80 = 0xD609;
  static const tDefTableShd3rd = 0xD60C;
  static const tDefTableShd = 0xD612;
  static const tTableBorders = 0xD613;
  static const tDefTableShd2nd = 0xD616;
  static const tSetBrc80 = 0xD620;
  static const tVertMerge = 0xD62B;
  static const tVertAlign = 0xD62C;
  static const tSetShd = 0xD62D;
  static const tSetBrc = 0xD62F;

  // Section (sgc 4).
  static const sBkc = 0x3009;
  static const sFTitlePage = 0x300A;
  static const sCcolumns = 0x500B;
  static const sDxaColumns = 0x900C;
  static const sDyaHdrTop = 0xB017;
  static const sDyaHdrBottom = 0xB018;
  static const sBOrientation = 0x301D;
  static const sXaPage = 0xB01F;
  static const sYaPage = 0xB020;
  static const sDxaLeft = 0xB021;
  static const sDxaRight = 0xB022;
  static const sDyaTop = 0x9023;
  static const sDyaBottom = 0x9024;
  static const sDzaGutter = 0xB025;
  static const sPgnStart = 0x7044;
}

/// Counts opcodes the reader skipped, for the open warnings.
class SprmStats {
  final Map<int, int> unknown = {};

  void miss(int opcode) => unknown[opcode] = (unknown[opcode] ?? 0) + 1;
}

/// One `Prl` located in a buffer.
class SprmItem {
  SprmItem(this.opcode, this.bytes, this.operand, this.length);

  final int opcode;
  final Uint8List bytes;

  /// Offset of the operand (including a length prefix when it has one).
  final int operand;

  /// Operand length, prefix included.
  final int length;

  int get sgc => (opcode >> 10) & 7;
  int get spra => opcode >> 13;

  int get _prefix => spra == 6 ? (opcode == Sp.tDefTable ? 2 : 1) : 0;

  /// Offset of the operand data (after the length prefix).
  int get data => operand + _prefix;

  /// Length of the operand data.
  int get dataLength => length - _prefix;

  int get u8 => bytes[data];
  int u8At(int i) => bytes[data + i];
  int get i8 => u8 >= 128 ? u8 - 256 : u8;

  int get u16 => bytes[data] | (bytes[data + 1] << 8);
  int u16At(int i) => bytes[data + i] | (bytes[data + i + 1] << 8);
  int get i16 {
    final v = u16;
    return v >= 0x8000 ? v - 0x10000 : v;
  }

  int i16At(int i) {
    final v = u16At(i);
    return v >= 0x8000 ? v - 0x10000 : v;
  }

  int get u32 =>
      bytes[data] |
      (bytes[data + 1] << 8) |
      (bytes[data + 2] << 16) |
      (bytes[data + 3] << 24);

  int u32At(int i) =>
      bytes[data + i] |
      (bytes[data + i + 1] << 8) |
      (bytes[data + i + 2] << 16) |
      (bytes[data + i + 3] << 24);

  bool get isToggleOperand => spra == 0;
}

/// The total operand length (prefix included) of the `Prl` whose operand
/// starts at [pos], or -1 when it does not fit before [end].
int sprmOperandLength(Uint8List b, int opcode, int pos, int end) {
  switch (opcode >> 13) {
    case 0:
    case 1:
      return pos + 1 <= end ? 1 : -1;
    case 2:
    case 4:
    case 5:
      return pos + 2 <= end ? 2 : -1;
    case 3:
      return pos + 4 <= end ? 4 : -1;
    case 7:
      return pos + 3 <= end ? 3 : -1;
    default: // 6: variable
      if (opcode == Sp.tDefTable) {
        if (pos + 3 > end) return -1;
        final cb = b[pos] | (b[pos + 1] << 8);
        final n = b[pos + 2];
        // The operand is `cb` bytes counting the 2 byte `cb` field minus one
        // (TDefTable is cb - 1 bytes); accept the neighbouring convention
        // when the column count says so.
        final full = 1 + 2 * (n + 1) + 20 * n;
        var total = cb + 1;
        if (cb - 1 != full && cb == full) total = cb + 2;
        return pos + total <= end ? total : -1;
      }
      if (pos + 1 > end) return -1;
      final cb = b[pos];
      if (cb == 0xFF && (opcode == Sp.pChgTabs)) {
        // itbdDelMax, rgdxaDel/rgtbdDel, itbdAddMax, rgdxaAdd/rgtbdAdd.
        if (pos + 2 > end) return -1;
        final del = b[pos + 1];
        final addAt = pos + 2 + del * 3;
        if (addAt >= end) return -1;
        final add = b[addAt];
        final total = 1 + 1 + del * 3 + 1 + add * 3;
        return pos + total <= end ? total : -1;
      }
      return pos + 1 + cb <= end ? 1 + cb : -1;
  }
}

/// Walks the `Prl`s of [b] between [start] and [end] (default: the whole
/// buffer). A truncated last `Prl` ends the walk.
Iterable<SprmItem> readSprms(Uint8List b, [int start = 0, int? end]) sync* {
  final stop = end == null || end > b.length ? b.length : end;
  var pos = start;
  while (pos + 2 <= stop) {
    final opcode = b[pos] | (b[pos + 1] << 8);
    final opStart = pos + 2;
    final len = sprmOperandLength(b, opcode, opStart, stop);
    if (len < 0) return;
    yield SprmItem(opcode, b, opStart, len);
    pos = opStart + len;
  }
}

// --- colours ------------------------------------------------------------------

const List<int> _ico = [
  0x000000, 0x000000, 0x0000FF, 0x00FFFF, 0x00FF00, 0xFF00FF, 0xFF0000, //
  0xFFFF00, 0xFFFFFF, 0x000080, 0x008080, 0x008000, 0x800080, 0x800000,
  0x808000, 0x808080, 0xC0C0C0,
];

/// RGB (0xRRGGBB) of an `ico` palette index; null for 0 (automatic).
int? icoToRgb(int ico) => ico <= 0 || ico >= _ico.length ? null : _ico[ico];

/// Sentinel for "automatic colour" in [CharProps.color].
const int autoColor = -1;

int _cvToRgb(int b0, int b1, int b2) => (b0 << 16) | (b1 << 8) | b2;

// --- borders ------------------------------------------------------------------

/// A border (`BRC80` or `BRC`): width in 1/8 pt, type, colour.
class Brc {
  const Brc({required this.widthEighths, required this.type, this.rgb});

  final int widthEighths;

  /// `brcType`: 0 none, 1 single, 3 double, ...
  final int type;

  /// 0xRRGGBB, null for automatic (black).
  final int? rgb;

  bool get isNone => type == 0 || type == 0xFF;
  bool get isDouble => type == 3 || type == 7 || type == 9 || type == 0x14;

  /// Parses a `BRC80` at [o]; null for the "nil" border (`0xFFFFFFFF`).
  static Brc? parse80(Uint8List b, int o) {
    if (o + 4 > b.length) return null;
    if (b[o] == 0xFF &&
        b[o + 1] == 0xFF &&
        b[o + 2] == 0xFF &&
        b[o + 3] == 0xFF) {
      return null;
    }
    return Brc(widthEighths: b[o], type: b[o + 1], rgb: icoToRgb(b[o + 2]));
  }

  /// Parses a `BRC` (with a `COLORREF`) at [o].
  static Brc? parse(Uint8List b, int o) {
    if (o + 8 > b.length) return null;
    final auto = b[o + 3] == 0xFF;
    if (auto &&
        b[o] == 0xFF &&
        b[o + 1] == 0xFF &&
        b[o + 2] == 0xFF &&
        b[o + 4] == 0xFF) {
      return null;
    }
    return Brc(
      widthEighths: b[o + 4],
      type: b[o + 5],
      rgb: auto ? null : _cvToRgb(b[o], b[o + 1], b[o + 2]),
    );
  }
}

/// Shading (`SHD80` / `SHD`): the colour a cell is filled with, or null.
int? shdFill(int? fore, int? back, int ipat) {
  if (ipat == 0) return back; // clear: the background colour
  if (ipat == 1) return fore ?? 0x000000; // solid: the foreground colour
  // Percentage patterns: blend foreground over background.
  final pct = switch (ipat) {
    2 => 5,
    3 => 10,
    4 => 20,
    5 => 25,
    6 => 30,
    7 => 40,
    8 => 50,
    9 => 60,
    10 => 70,
    11 => 75,
    12 => 80,
    13 => 90,
    _ => 50, // hatch patterns: approximate by 50%
  };
  final f = fore ?? 0x000000;
  final bk = back ?? 0xFFFFFF;
  int mix(int shift) {
    final a = (f >> shift) & 0xFF, c = (bk >> shift) & 0xFF;
    return ((a * pct + c * (100 - pct)) / 100).round().clamp(0, 255);
  }

  return (mix(16) << 16) | (mix(8) << 8) | mix(0);
}

// --- character properties ----------------------------------------------------

/// Character properties; `null` fields are "not specified" (inherit).
class CharProps {
  bool? bold, italic, strike, dstrike, smallCaps, caps, vanish;
  bool? shadow, outline, emboss, imprint, fldVanish;

  /// `sprmCKul`: 0 none, 1 single, 2 words, 3 double, 4 dotted, 6 thick, ...
  int? ulKind;

  /// Font size in half points.
  int? hps;

  /// Font table indices (ASCII, Far East, other).
  int? ftcAscii, ftcFe, ftcOther;

  /// 0xRRGGBB or [autoColor].
  int? color;

  /// Highlight 0xRRGGBB, or [autoColor] for none.
  int? highlight;

  /// 0 normal, 1 superscript, 2 subscript.
  int? iss;

  /// Raised/lowered position in half points.
  int? hpsPos;

  /// `sprmCDxaSpace`: character spacing in twips.
  int? dxaSpace;

  /// Character style index (`sprmCIstd`).
  int? istd;

  /// `sprmCFSpec`: the character is a special one (picture, footnote ref...).
  bool? fSpec;
  bool? fData;
  bool? fOle2;

  /// `sprmCPicLocation`: offset into the Data stream (or an OLE storage id).
  int? picLoc;

  /// `sprmCSymbol` font and character.
  int? symFtc, symChar;

  CharProps copy() => CharProps()
    ..bold = bold
    ..italic = italic
    ..strike = strike
    ..dstrike = dstrike
    ..smallCaps = smallCaps
    ..caps = caps
    ..vanish = vanish
    ..shadow = shadow
    ..outline = outline
    ..emboss = emboss
    ..imprint = imprint
    ..fldVanish = fldVanish
    ..ulKind = ulKind
    ..hps = hps
    ..ftcAscii = ftcAscii
    ..ftcFe = ftcFe
    ..ftcOther = ftcOther
    ..color = color
    ..highlight = highlight
    ..iss = iss
    ..hpsPos = hpsPos
    ..dxaSpace = dxaSpace
    ..istd = istd
    ..fSpec = fSpec
    ..fData = fData
    ..fOle2 = fOle2
    ..picLoc = picLoc
    ..symFtc = symFtc
    ..symChar = symChar;

  /// Copies every property [top] specifies onto this one.
  void overlay(CharProps top) {
    bold = top.bold ?? bold;
    italic = top.italic ?? italic;
    strike = top.strike ?? strike;
    dstrike = top.dstrike ?? dstrike;
    smallCaps = top.smallCaps ?? smallCaps;
    caps = top.caps ?? caps;
    vanish = top.vanish ?? vanish;
    shadow = top.shadow ?? shadow;
    outline = top.outline ?? outline;
    emboss = top.emboss ?? emboss;
    imprint = top.imprint ?? imprint;
    ulKind = top.ulKind ?? ulKind;
    hps = top.hps ?? hps;
    ftcAscii = top.ftcAscii ?? ftcAscii;
    ftcFe = top.ftcFe ?? ftcFe;
    ftcOther = top.ftcOther ?? ftcOther;
    color = top.color ?? color;
    highlight = top.highlight ?? highlight;
    iss = top.iss ?? iss;
    hpsPos = top.hpsPos ?? hpsPos;
    dxaSpace = top.dxaSpace ?? dxaSpace;
  }

  /// A key that is equal for equal formatting (style caches).
  String get key =>
      '$bold|$italic|$strike|$dstrike|$smallCaps|$caps|$vanish|$ulKind|$hps|'
      '$ftcAscii|$color|$iss|$highlight|$shadow|$outline|$emboss|$imprint|'
      '$dxaSpace';
}

bool? _toggle(int operand, bool? current) {
  switch (operand) {
    case 0:
      return false;
    case 1:
      return true;
    case 0x80:
      return current;
    case 0x81:
      return !(current ?? false);
    default:
      return current;
  }
}

/// Applies one character `Prl` to [c]. Returns false when the opcode is not a
/// character property the reader knows.
bool applyCharSprm(CharProps c, SprmItem s) {
  switch (s.opcode) {
    case Sp.cFBold:
      c.bold = _toggle(s.u8, c.bold);
    case Sp.cFItalic:
      c.italic = _toggle(s.u8, c.italic);
    case Sp.cFStrike:
      c.strike = _toggle(s.u8, c.strike);
    case Sp.cFDStrike:
      c.dstrike = _toggle(s.u8, c.dstrike);
    case Sp.cFSmallCaps:
      c.smallCaps = _toggle(s.u8, c.smallCaps);
    case Sp.cFCaps:
      c.caps = _toggle(s.u8, c.caps);
    case Sp.cFVanish:
      c.vanish = _toggle(s.u8, c.vanish);
    case Sp.cFShadow:
      c.shadow = _toggle(s.u8, c.shadow);
    case Sp.cFOutline:
      c.outline = _toggle(s.u8, c.outline);
    case Sp.cFEmboss:
      c.emboss = _toggle(s.u8, c.emboss);
    case Sp.cFImprint:
      c.imprint = _toggle(s.u8, c.imprint);
    case Sp.cFFldVanish:
      c.fldVanish = _toggle(s.u8, c.fldVanish);
    case Sp.cFSpec:
      c.fSpec = s.u8 == 1;
    case Sp.cFData:
      c.fData = s.u8 == 1;
    case Sp.cFOle2:
      c.fOle2 = s.u8 == 1;
    case Sp.cKul:
      c.ulKind = s.u8;
    case Sp.cHps:
      c.hps = s.u16;
    case Sp.cHpsPos:
      c.hpsPos = s.i16;
    case Sp.cDxaSpace:
      c.dxaSpace = s.i16;
    case Sp.cIss:
      c.iss = s.u8;
    case Sp.cRgFtc0:
      c.ftcAscii = s.u16;
    case Sp.cRgFtc1:
      c.ftcFe = s.u16;
    case Sp.cRgFtc2:
      c.ftcOther = s.u16;
    case Sp.cIco:
      final rgb = icoToRgb(s.u8);
      c.color = rgb ?? autoColor;
    case Sp.cCv:
      c.color = s.u8At(3) == 0xFF
          ? autoColor
          : _cvToRgb(s.u8At(0), s.u8At(1), s.u8At(2));
    case Sp.cHighlight:
      c.highlight = icoToRgb(s.u8) ?? autoColor;
    case Sp.cIstd:
      c.istd = s.u16;
    case Sp.cPicLocation:
      c.picLoc = s.u32;
    case Sp.cSymbol:
      c.symFtc = s.u16At(0);
      c.symChar = s.u16At(2);
    case Sp.cPlain:
    case Sp.cDefault:
      // Reset formatting; the style, special-character state and picture
      // location are not formatting.
      c
        ..bold = null
        ..italic = null
        ..strike = null
        ..dstrike = null
        ..smallCaps = null
        ..caps = null
        ..vanish = null
        ..shadow = null
        ..outline = null
        ..emboss = null
        ..imprint = null
        ..ulKind = null
        ..hps = null
        ..ftcAscii = null
        ..ftcFe = null
        ..ftcOther = null
        ..color = null
        ..highlight = null
        ..iss = null
        ..hpsPos = null;
    default:
      return false;
  }
  return true;
}

/// Applies the `Prl`s of a character `grpprl`.
void applyCharGrpprl(
  CharProps c,
  Uint8List grpprl, {
  int start = 0,
  int? end,
  SprmStats? stats,
}) {
  for (final s in readSprms(grpprl, start, end)) {
    if (s.sgc != 2) continue;
    if (!applyCharSprm(c, s)) stats?.miss(s.opcode);
  }
}

// --- table properties ---------------------------------------------------------

/// One cell of a `TDefTable` (`TC80`) plus later per-cell overrides.
class TcInfo {
  bool firstMerged = false;
  bool merged = false;
  bool vertMerge = false;
  bool vertRestart = false;

  /// 0 top, 1 centre, 2 bottom.
  int vertAlign = 0;
  Brc? top, left, bottom, right;

  /// Cell fill 0xRRGGBB.
  int? fill;
}

/// Table (row) properties from the `PAPX` of an end-of-row mark.
class TableProps {
  /// `rgdxaCenter`: cell boundaries in twips (cells + 1 entries).
  List<int> boundaries = const [];
  List<TcInfo> tcs = [];

  /// `sprmTDyaRowHeight`: > 0 at least, < 0 exactly (twips).
  int? rowHeight;
  bool header = false;
  int? dxaLeft;
  int? jc;
  Brc? top, left, bottom, right, insideH, insideV;

  final List<void Function()> _later = [];

  TcInfo _tc(int i) {
    while (tcs.length <= i && tcs.length < 64) {
      tcs.add(TcInfo());
    }
    return i < tcs.length ? tcs[i] : TcInfo();
  }

  void _defTable(SprmItem s) {
    final d = s.bytes;
    final base = s.data;
    final len = s.dataLength;
    if (len < 1) return;
    final n = d[base];
    if (n > 63) return;
    if (1 + 2 * (n + 1) > len) return;
    final bs = <int>[];
    for (var i = 0; i <= n; i++) {
      var v = d[base + 1 + i * 2] | (d[base + 2 + i * 2] << 8);
      if (v >= 0x8000) v -= 0x10000;
      bs.add(v);
    }
    boundaries = bs;
    final tcStart = base + 1 + 2 * (n + 1);
    final cells = <TcInfo>[];
    for (var i = 0; i < n; i++) {
      final o = tcStart + i * 20;
      final tc = TcInfo();
      if (o + 20 <= d.length && o + 20 <= base + len + 1) {
        final f = d[o] | (d[o + 1] << 8);
        tc.firstMerged = f & 0x0001 != 0;
        tc.merged = f & 0x0002 != 0;
        tc.vertMerge = f & 0x0020 != 0;
        tc.vertRestart = f & 0x0040 != 0;
        tc.vertAlign = (f >> 7) & 3;
        tc.top = Brc.parse80(d, o + 4);
        tc.left = Brc.parse80(d, o + 8);
        tc.bottom = Brc.parse80(d, o + 12);
        tc.right = Brc.parse80(d, o + 16);
      }
      cells.add(tc);
    }
    tcs = cells;
  }

  void _shd80(SprmItem s, int firstCell) {
    for (var i = 0; i + 2 <= s.dataLength; i += 2) {
      final v = s.u16At(i);
      final fore = icoToRgb(v & 0x1F);
      final back = icoToRgb((v >> 5) & 0x1F);
      final ipat = (v >> 10) & 0x3F;
      final fill = shdFill(fore, back, ipat);
      final cell = firstCell + i ~/ 2;
      _later.add(() => _tc(cell).fill = fill);
    }
  }

  void _shd(SprmItem s, int firstCell) {
    for (var i = 0; i + 10 <= s.dataLength; i += 10) {
      final fore = s.u8At(i + 3) == 0xFF
          ? null
          : _cvToRgb(s.u8At(i), s.u8At(i + 1), s.u8At(i + 2));
      final back = s.u8At(i + 7) == 0xFF
          ? null
          : _cvToRgb(s.u8At(i + 4), s.u8At(i + 5), s.u8At(i + 6));
      final fill = shdFill(fore, back, s.u16At(i + 8));
      final cell = firstCell + i ~/ 10;
      _later.add(() => _tc(cell).fill = fill);
    }
  }

  void _setBrc(SprmItem s, bool wide) {
    if (s.dataLength < (wide ? 11 : 7)) return;
    final first = s.u8At(0), lim = s.u8At(1), grf = s.u8At(2);
    final brc = wide
        ? Brc.parse(s.bytes, s.data + 3)
        : Brc.parse80(s.bytes, s.data + 3);
    _later.add(() {
      for (var c = first; c < lim && c < 64; c++) {
        final tc = _tc(c);
        if (grf & 1 != 0) tc.top = brc;
        if (grf & 2 != 0) tc.left = brc;
        if (grf & 4 != 0) tc.bottom = brc;
        if (grf & 8 != 0) tc.right = brc;
      }
    });
  }

  void _borders(SprmItem s, bool wide) {
    final size = wide ? 8 : 4;
    if (s.dataLength < size * 6) return;
    Brc? at(int i) => wide
        ? Brc.parse(s.bytes, s.data + i * size)
        : Brc.parse80(s.bytes, s.data + i * size);
    top = at(0);
    left = at(1);
    bottom = at(2);
    right = at(3);
    insideH = at(4);
    insideV = at(5);
  }

  /// Applies one table `Prl`.
  bool apply(SprmItem s) {
    switch (s.opcode) {
      case Sp.tDefTable:
        _defTable(s);
      case Sp.tDefTableShd80:
        _shd80(s, 0);
      case Sp.tDefTableShd:
        _shd(s, 0);
      case Sp.tDefTableShd2nd:
        _shd(s, 22);
      case Sp.tDefTableShd3rd:
        _shd(s, 44);
      case Sp.tSetShd:
        if (s.dataLength >= 12) {
          final first = s.u8At(0), lim = s.u8At(1);
          final fore = s.u8At(5) == 0xFF
              ? null
              : _cvToRgb(s.u8At(2), s.u8At(3), s.u8At(4));
          final back = s.u8At(9) == 0xFF
              ? null
              : _cvToRgb(s.u8At(6), s.u8At(7), s.u8At(8));
          final fill = shdFill(fore, back, s.u16At(10));
          _later.add(() {
            for (var c = first; c < lim && c < 64; c++) {
              _tc(c).fill = fill;
            }
          });
        }
      case Sp.tSetBrc80:
        _setBrc(s, false);
      case Sp.tSetBrc:
        _setBrc(s, true);
      case Sp.tTableBorders80:
        _borders(s, false);
      case Sp.tTableBorders:
        _borders(s, true);
      case Sp.tDyaRowHeight:
        rowHeight = s.i16;
      case Sp.tTableHeader:
        header = s.u8 & 1 != 0;
      case Sp.tDxaLeft:
        dxaLeft = s.i16;
      case Sp.tJc90:
        jc = s.u16;
      case Sp.tVertMerge:
        if (s.dataLength >= 2) {
          final itc = s.u8At(0), v = s.u8At(1);
          _later.add(() {
            final tc = _tc(itc);
            tc.vertMerge = v == 1;
            tc.vertRestart = v >= 2;
          });
        }
      case Sp.tVertAlign:
        if (s.dataLength >= 3) {
          final first = s.u8At(0), lim = s.u8At(1), v = s.u8At(2);
          _later.add(() {
            for (var c = first; c < lim && c < 64; c++) {
              _tc(c).vertAlign = v;
            }
          });
        }
      default:
        return false;
    }
    return true;
  }

  /// Applies the cell overrides collected while reading (they refer to the
  /// cells a `TDefTable` defined, which may come later in the `grpprl`).
  void finish() {
    for (final f in _later) {
      f();
    }
    _later.clear();
  }
}

// --- paragraph properties -----------------------------------------------------

/// Paragraph properties; `null` fields are "not specified" (inherit).
class ParaProps {
  /// 0 left, 1 centre, 2 right, 3 justify (or distribute).
  int? jc;
  bool? keep, keepNext, pageBreakBefore, widowControl;
  bool? inTable, ttp, innerCell, innerTtp;

  /// Indents and spacing in twips.
  int? left, right, first, before, after;

  /// `sprmPDyaLine`: the value and whether it is a multiple of 240.
  int? lineVal;
  bool? lineMult;

  /// Outline level 0..8, 9 = body text.
  int? outlineLevel;

  /// `sprmPFBiDi`: a right-to-left paragraph.
  bool? bidi;

  /// Tab stops by position in twips: `(jc, tlc)` of the `TBD` (jc 0 left,
  /// 1 centre, 2 right, 3 decimal, 4 bar; tlc 0 none, 1 dot, 2 hyphen,
  /// 3 underscore, 4 heavy, 5 middle dot).
  Map<int, (int, int)> tabs = {};
  int? ilfo, ilvl;
  int? itap;

  /// `sprmPHugePapx`: offset in the Data stream of the real `grpprl`.
  int? hugeFc;
  Brc? borderBottom;

  /// Table properties (from an end-of-row mark).
  TableProps? tap;

  ParaProps copy() => ParaProps()
    ..jc = jc
    ..keep = keep
    ..keepNext = keepNext
    ..pageBreakBefore = pageBreakBefore
    ..widowControl = widowControl
    ..inTable = inTable
    ..ttp = ttp
    ..innerCell = innerCell
    ..innerTtp = innerTtp
    ..left = left
    ..right = right
    ..first = first
    ..before = before
    ..after = after
    ..lineVal = lineVal
    ..lineMult = lineMult
    ..outlineLevel = outlineLevel
    ..bidi = bidi
    ..tabs = Map.of(tabs)
    ..ilfo = ilfo
    ..ilvl = ilvl
    ..itap = itap
    ..hugeFc = hugeFc
    ..borderBottom = borderBottom
    ..tap = tap;
}

bool _flag(SprmItem s) => s.u8 & 1 != 0;

/// Applies one paragraph (or table) `Prl` to [p]; false when unknown.
bool applyParaSprm(ParaProps p, SprmItem s) {
  if (s.sgc == 5) {
    final tap = p.tap ??= TableProps();
    return tap.apply(s);
  }
  switch (s.opcode) {
    case Sp.pJc80:
    case Sp.pJc:
      p.jc = s.u8;
    case Sp.pFKeep:
      p.keep = _toggle(s.u8, p.keep);
    case Sp.pFKeepFollow:
      p.keepNext = _toggle(s.u8, p.keepNext);
    case Sp.pFPageBreakBefore:
      p.pageBreakBefore = _toggle(s.u8, p.pageBreakBefore);
    case Sp.pFWidowControl:
      p.widowControl = _flag(s);
    case Sp.pIlvl:
      p.ilvl = s.u8;
    case Sp.pIlfo:
      p.ilfo = s.i16;
    case Sp.pDxaRight80:
    case Sp.pDxaRight:
      p.right = s.i16;
    case Sp.pDxaLeft80:
    case Sp.pDxaLeft:
      p.left = s.i16;
    case Sp.pDxaLeft180:
    case Sp.pDxaLeft1:
      p.first = s.i16;
    case Sp.pDyaLine:
      p.lineVal = s.i16At(0);
      p.lineMult = s.u16At(2) != 0;
    case Sp.pDyaBefore:
      p.before = s.u16;
    case Sp.pDyaAfter:
      p.after = s.u16;
    case Sp.pFInTable:
      p.inTable = _flag(s);
    case Sp.pFTtp:
      p.ttp = _flag(s);
    case Sp.pOutLvl:
      p.outlineLevel = s.u8;
    case Sp.pHugePapx:
      p.hugeFc = s.u32;
    case Sp.pItap:
      p.itap = s.u32;
    case Sp.pFInnerTableCell:
      p.innerCell = _flag(s);
    case Sp.pFInnerTtp:
      p.innerTtp = _flag(s);
    case Sp.pBrcBottom80:
      p.borderBottom = Brc.parse80(s.bytes, s.data);
    case Sp.pBrcBottom:
      if (s.dataLength >= 8) p.borderBottom = Brc.parse(s.bytes, s.data);
    case Sp.pFBiDi:
      p.bidi = _flag(s);
    case Sp.pChgTabs:
    case Sp.pChgTabsPapx:
      _applyTabs(p, s);
    case Sp.pIstd:
      break; // the style index is applied by the caller
    default:
      return false;
  }
  return true;
}

/// `sprmPChgTabs`: deletes then adds tab stops ([MS-DOC] 2.6.2).
void _applyTabs(ParaProps p, SprmItem s) {
  final b = s.bytes;
  var o = s.data;
  final end = s.data + s.dataLength;
  if (o >= end) return;
  final del = b[o++];
  if (o + del * 3 + 1 > end) return;
  final delPos = <int>[
    for (var i = 0; i < del; i++) b[o + i * 2] | (b[o + i * 2 + 1] << 8),
  ];
  o += del * 3;
  for (var pos in delPos) {
    if (pos >= 0x8000) pos -= 0x10000;
    p.tabs.remove(pos);
  }
  final add = b[o++];
  if (o + add * 3 > end) return;
  for (var i = 0; i < add; i++) {
    var pos = b[o + i * 2] | (b[o + i * 2 + 1] << 8);
    if (pos >= 0x8000) pos -= 0x10000;
    final tbd = b[o + add * 2 + i];
    p.tabs[pos] = (tbd & 7, (tbd >> 3) & 7);
  }
}

/// Applies the `Prl`s of a paragraph `grpprl` (tables included).
void applyParaGrpprl(
  ParaProps p,
  Uint8List grpprl, {
  int start = 0,
  int? end,
  SprmStats? stats,
}) {
  for (final s in readSprms(grpprl, start, end)) {
    if (s.sgc != 1 && s.sgc != 5) continue;
    if (!applyParaSprm(p, s)) stats?.miss(s.opcode);
  }
  p.tap?.finish();
}

// --- section properties -------------------------------------------------------

/// Section properties (twips) from a `SEPX`.
class SectionProps {
  /// 0 continuous, 1 new column, 2 new page, 3 even page, 4 odd page.
  int bkc = 2;
  bool titlePage = false;
  int columns = 1;
  int columnSpace = 720;

  /// 1 portrait, 2 landscape.
  int orientation = 1;
  int xaPage = 12240;
  int yaPage = 15840;
  int dxaLeft = 1800;
  int dxaRight = 1800;
  int dyaTop = 1440;
  int dyaBottom = 1440;
  int dzaGutter = 0;
  int dyaHdrTop = 720;
  int dyaHdrBottom = 720;
  int? pgnStart;

  SectionProps copy() => SectionProps()
    ..bkc = bkc
    ..titlePage = titlePage
    ..columns = columns
    ..columnSpace = columnSpace
    ..orientation = orientation
    ..xaPage = xaPage
    ..yaPage = yaPage
    ..dxaLeft = dxaLeft
    ..dxaRight = dxaRight
    ..dyaTop = dyaTop
    ..dyaBottom = dyaBottom
    ..dzaGutter = dzaGutter
    ..dyaHdrTop = dyaHdrTop
    ..dyaHdrBottom = dyaHdrBottom
    ..pgnStart = pgnStart;
}

/// Applies one section `Prl`; false when unknown.
bool applySectionSprm(SectionProps s, SprmItem p) {
  switch (p.opcode) {
    case Sp.sBkc:
      s.bkc = p.u8;
    case Sp.sFTitlePage:
      s.titlePage = p.u8 & 1 != 0;
    case Sp.sCcolumns:
      s.columns = p.u16 + 1;
    case Sp.sDxaColumns:
      s.columnSpace = p.u16;
    case Sp.sBOrientation:
      s.orientation = p.u8;
    case Sp.sXaPage:
      s.xaPage = p.u16;
    case Sp.sYaPage:
      s.yaPage = p.u16;
    case Sp.sDxaLeft:
      s.dxaLeft = p.u16;
    case Sp.sDxaRight:
      s.dxaRight = p.u16;
    case Sp.sDyaTop:
      s.dyaTop = p.i16;
    case Sp.sDyaBottom:
      s.dyaBottom = p.i16;
    case Sp.sDzaGutter:
      s.dzaGutter = p.u16;
    case Sp.sDyaHdrTop:
      s.dyaHdrTop = p.u16;
    case Sp.sDyaHdrBottom:
      s.dyaHdrBottom = p.u16;
    case Sp.sPgnStart:
      s.pgnStart = p.u16;
    default:
      return false;
  }
  return true;
}

/// Applies the `Prl`s of a section `grpprl`.
void applySectionGrpprl(
  SectionProps s,
  Uint8List grpprl, {
  int start = 0,
  int? end,
  SprmStats? stats,
}) {
  for (final p in readSprms(grpprl, start, end)) {
    if (p.sgc != 4) continue;
    if (!applySectionSprm(s, p)) stats?.miss(p.opcode);
  }
}
