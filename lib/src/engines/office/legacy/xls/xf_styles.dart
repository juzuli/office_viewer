import 'dart:ui' show Color;

import '../../ooxml/xlsx/xlsx_styles.dart';
import 'biff_reader.dart';
import 'records.dart';

/// Collects the style records of a BIFF8 workbook (`FONT`, `FORMAT`, `XF`,
/// `PALETTE`) and builds the [XlsxStylesheet] the XLSX pipeline paints from.
///
/// Notes from [MS-XLS]:
///
/// * `XF` records hold both cell and style XFs; cells address the whole list,
///   so [XlsxStylesheet.cellXfs] is the whole list in order.
/// * Font index 4 is never used (it was dropped in BIFF2), so a placeholder
///   takes that slot to keep XF font indexes valid.
/// * Colour indexes 8..63 come from the `PALETTE` record when present, else
///   from the default table; 0..7 alias 8..15; 64 and 0x7FFF are the
///   automatic (system) colours.
class XlsStyleBuilder {
  final List<XlsxFont> _fonts = [];

  /// Palette index of each font's colour, resolved in [build].
  final List<int> _fontColorIds = [];
  final Map<int, String> _numFmts = {};
  final List<XlsxCellXf> _xfs = [];
  final List<XlsxFill> _fills = [const XlsxFill(pattern: 'none')];
  final List<XlsxBorder> _borders = [const XlsxBorder()];
  final Map<String, int> _fillIds = {'0:0:0': 0};
  final Map<String, int> _borderIds = {'0:0:0:0:0:0:0:0': 0};
  List<int>? _palette;

  int get xfCount => _xfs.length;
  int get fontCount => _fonts.length;

  /// Parses a `PALETTE` record: `ccv` then `ccv` RGBX colours for 8...
  void addPalette(BiffRecord r) {
    final d = r.joined;
    if (d.length < 2) return;
    final n = d[0] | (d[1] << 8);
    final out = List<int>.of(defaultPalette);
    for (var i = 0; i < n && i < out.length; i++) {
      final o = 2 + i * 4;
      if (o + 3 > d.length) break;
      out[i] = (d[o] << 16) | (d[o + 1] << 8) | d[o + 2];
    }
    _palette = out;
  }

  Color color(int icv) {
    if (icv == 0x7FFF || icv == 64 || icv < 0) return const Color(0xFF000000);
    if (icv == 65) return const Color(0xFFFFFFFF);
    var i = icv;
    if (i < 8) {
      i += 8;
    }
    final table = _palette ?? defaultPalette;
    if (i >= 8 && i < 8 + table.length) {
      return Color(0xFF000000 | table[i - 8]);
    }
    return const Color(0xFF000000);
  }

  /// Parses a `FONT` record.
  void addFont(BiffRecord r) {
    final cur = BiffCursor.of(r);
    final height = cur.u16();
    final grbit = cur.u16();
    final icv = cur.u16();
    final weight = cur.u16();
    cur.u16(); // sss: super/subscript
    final uls = cur.u8();
    cur.skip(3); // family, charset, reserved
    final name = cur.shortString();
    _fonts.add(
      XlsxFont(
        name: name.isEmpty ? 'Arial' : name,
        sizePt: height / 20.0,
        bold: weight >= 700,
        italic: (grbit & 0x02) != 0,
        underline: uls != 0,
        strike: (grbit & 0x08) != 0,
      ),
    );
    _fontColorIds.add(icv);
    if (_fonts.length == 4) {
      // Slot 4 is skipped by the format; keep indexes aligned.
      _fonts.add(_fonts.first);
      _fontColorIds.add(_fontColorIds.first);
    }
  }

  /// Parses a `FORMAT` record (`ifmt`, `XLUnicodeString`).
  void addFormat(BiffRecord r) {
    final cur = BiffCursor.of(r);
    final id = cur.u16();
    _numFmts[id] = cur.longString();
  }

  /// Parses an `XF` record (20 bytes).
  void addXf(BiffRecord r) {
    final d = r.data;
    if (d.length < 20) {
      _xfs.add(const XlsxCellXf());
      return;
    }
    int u16(int o) => d[o] | (d[o + 1] << 8);
    final fontId = u16(0);
    final fmtId = u16(2);
    final align = d[6];
    final h = switch (align & 0x07) {
      1 => XlsxHorizontalAlign.left,
      2 => XlsxHorizontalAlign.center,
      3 => XlsxHorizontalAlign.right,
      4 => XlsxHorizontalAlign.fill,
      5 || 7 => XlsxHorizontalAlign.justify,
      6 => XlsxHorizontalAlign.center, // centre across selection
      _ => XlsxHorizontalAlign.general,
    };
    final wrap = (align & 0x08) != 0;
    final v = switch ((align >> 4) & 0x07) {
      0 => XlsxVerticalAlign.top,
      1 => XlsxVerticalAlign.center,
      3 || 4 => XlsxVerticalAlign.justify,
      _ => XlsxVerticalAlign.bottom,
    };

    // Borders: styles in the word at 10, colours in the words at 12 and 14.
    final bs = u16(10);
    final dgLeft = bs & 0xF;
    final dgRight = (bs >> 4) & 0xF;
    final dgTop = (bs >> 8) & 0xF;
    final dgBottom = (bs >> 12) & 0xF;
    final cw = u16(12);
    final icvLeft = cw & 0x7F;
    final icvRight = (cw >> 7) & 0x7F;
    final cd = u16(14) | (u16(16) << 16);
    final icvTop = cd & 0x7F;
    final icvBottom = (cd >> 7) & 0x7F;
    final border = _borderId(
      dgLeft,
      icvLeft,
      dgRight,
      icvRight,
      dgTop,
      icvTop,
      dgBottom,
      icvBottom,
    );

    // Fill: pattern in the top 6 bits of the dword at 14; colours at 18.
    final fls = (cd >> 26) & 0x3F;
    final cf = u16(18);
    final fill = _fillId(fls, cf & 0x7F, (cf >> 7) & 0x7F);

    _xfs.add(
      XlsxCellXf(
        fontId: fontId,
        fillId: fill,
        borderId: border,
        numFmtId: fmtId,
        hAlign: h,
        vAlign: v,
        wrapText: wrap,
        applyAlignment: true,
        textRotation: d[7],
        indent: d[8] & 0x0F,
        shrinkToFit: (d[8] & 0x10) != 0,
      ),
    );
  }

  int _fillId(int fls, int fore, int back) {
    if (fls == 0) return 0;
    final key = '$fls:$fore:$back';
    final known = _fillIds[key];
    if (known != null) return known;
    final XlsxFill fill;
    if (fls == 1) {
      fill = XlsxFill(
        pattern: 'solid',
        fgColor: color(fore),
        bgColor: color(back),
      );
    } else {
      // Patterned fills are not painted; keep the colours for the IR.
      fill = XlsxFill(
        pattern: _patternName(fls),
        fgColor: color(fore),
        bgColor: color(back),
      );
    }
    _fills.add(fill);
    return _fillIds[key] = _fills.length - 1;
  }

  static String _patternName(int fls) => switch (fls) {
    2 => 'mediumGray',
    3 => 'darkGray',
    4 => 'lightGray',
    5 => 'darkHorizontal',
    6 => 'darkVertical',
    7 => 'darkDown',
    8 => 'darkUp',
    9 => 'darkGrid',
    10 => 'darkTrellis',
    11 => 'lightHorizontal',
    12 => 'lightVertical',
    13 => 'lightDown',
    14 => 'lightUp',
    15 => 'lightGrid',
    16 => 'lightTrellis',
    17 => 'gray125',
    18 => 'gray0625',
    _ => 'lightGray',
  };

  int _borderId(
    int dl,
    int cl,
    int dr,
    int cr,
    int dt,
    int ct,
    int db,
    int cb,
  ) {
    if (dl == 0 && dr == 0 && dt == 0 && db == 0) return 0;
    final key = '$dl:$cl:$dr:$cr:$dt:$ct:$db:$cb';
    final known = _borderIds[key];
    if (known != null) return known;
    XlsxBorderSide side(int dg, int icv) => XlsxBorderSide(
      style: _borderStyle(dg),
      color: dg == 0 ? const Color(0xFF000000) : color(icv),
    );
    _borders.add(
      XlsxBorder(
        left: side(dl, cl),
        right: side(dr, cr),
        top: side(dt, ct),
        bottom: side(db, cb),
      ),
    );
    return _borderIds[key] = _borders.length - 1;
  }

  static XlsxBorderStyle _borderStyle(int dg) => switch (dg) {
    0 => XlsxBorderStyle.none,
    1 => XlsxBorderStyle.thin,
    2 || 8 || 10 || 12 || 13 => XlsxBorderStyle.medium,
    3 || 9 || 11 => XlsxBorderStyle.dashed,
    4 => XlsxBorderStyle.dotted,
    5 => XlsxBorderStyle.thick,
    6 => XlsxBorderStyle.double,
    7 => XlsxBorderStyle.hair,
    _ => XlsxBorderStyle.thin,
  };

  /// Builds the stylesheet. Font colours are resolved here, after any
  /// `PALETTE` record has been read.
  XlsxStylesheet build() {
    final fonts = <XlsxFont>[
      for (var i = 0; i < _fonts.length; i++)
        XlsxFont(
          name: _fonts[i].name,
          sizePt: _fonts[i].sizePt,
          bold: _fonts[i].bold,
          italic: _fonts[i].italic,
          underline: _fonts[i].underline,
          strike: _fonts[i].strike,
          color: color(_fontColorIds[i]),
        ),
    ];
    return XlsxStylesheet(
      fonts: fonts.isEmpty ? const [XlsxFont()] : fonts,
      fills: List.of(_fills),
      borders: List.of(_borders),
      numFmts: Map.of(_numFmts),
      cellXfs: _xfs.isEmpty ? const [XlsxCellXf()] : List.of(_xfs),
    );
  }
}
