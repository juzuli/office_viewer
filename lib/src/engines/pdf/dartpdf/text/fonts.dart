import 'dart:typed_data';

import '../file.dart';
import '../filters/flate.dart';
import '../lexer.dart';
import '../objects.dart';
import 'cmap.dart';
import 'encodings.dart';
import 'std14_metrics.dart';
import 'truetype.dart';

/// One decoded glyph of a shown string.
final class FontGlyph {
  const FontGlyph(
    this.code,
    this.text,
    this.width,
    this.isSpace, [
    this.vAdvance = 0,
    this.ink,
  ]);

  /// The character code.
  final int code;

  /// Unicode text (U+FFFD when unmappable).
  final String text;

  /// Horizontal advance in em (1.0 = font size).
  final double width;

  /// A single-byte code 32: word spacing applies.
  final bool isSpace;

  /// Vertical advance in em (negative moves down); vertical fonts only.
  final double vAdvance;

  /// Vertical extent of the glyph's ink in em (relative to the baseline),
  /// when known or estimated; null means "use the font's ascent/descent".
  final GlyphInk? ink;
}

/// Ink extent of one glyph in em relative to its origin. The horizontal
/// range is only known for embedded TrueType glyphs.
final class GlyphInk {
  const GlyphInk(this.y0, this.y1, [this.x0, this.x1, this.useX = false]);
  final double y0;
  final double y1;
  final double? x0;
  final double? x1;

  /// Whether the horizontal range replaces the advance box (Type3 glyphs,
  /// whose bounding box comes from the `d1` operator).
  final bool useX;
}

/// A PDF font reduced to what text extraction needs: code → Unicode and
/// advance widths.
final class PdfFont {
  PdfFont._();

  late final String baseFont;
  bool isType0 = false;
  bool isType3 = false;
  bool vertical = false;

  /// Vertical extent of a glyph box in em.
  double ascent = 0.8;
  double descent = -0.2;

  // Simple fonts.
  final List<String?> _simpleText = List<String?>.filled(256, null);
  final List<double?> _simpleWidth = List<double?>.filled(256, null);

  // Type0.
  CMap? _encoding; // codespace and CIDs
  CMap? _toUnicode;
  bool _uniCodes = false; // predefined Uni*-UCS2/UTF16: code is Unicode
  double _dw = 1000;
  final Map<int, double> _cidWidth = {};
  final List<(int, int, double)> _cidWidthRanges = [];
  double _dw2Vy = 880;
  double _dw2W1 = -1000;

  // Ink extents.
  TrueTypeFont? _ttf;
  Uint8List? _cidToGid;
  double _cap = 0.70;
  double _xHeight = 0.50;
  bool _symbolicFont = false;
  PdfFile? _file;
  PdfDict? _charProcs;
  List<double> _fontMatrix = const [0.001, 0, 0, 0.001, 0, 0];
  final Map<int, String> _diffNames = {};
  final Map<int, GlyphInk?> _inkCache = {};

  /// Loads a font from its dictionary. Never throws on malformed fonts.
  static PdfFont load(PdfFile file, PdfDict dict) {
    final f = PdfFont._();
    try {
      f._init(file, dict);
    } on PdfLimitException {
      rethrow;
    } on Object {
      // A broken font still yields a usable (all U+FFFD) font.
    }
    return f;
  }

  void _init(PdfFile file, PdfDict dict) {
    baseFont = file.nameOf(dict['BaseFont']) ?? '';
    final subtype = file.nameOf(dict['Subtype']) ?? '';
    final tu = file.streamOf(dict['ToUnicode']);
    if (tu != null) {
      _toUnicode = CMap.parse(file.streamData(tu));
    }
    if (subtype == 'Type0') {
      _initType0(file, dict);
    } else {
      isType3 = subtype == 'Type3';
      _initSimple(file, dict);
    }
  }

  // --- simple fonts -------------------------------------------------------------

  void _initSimple(PdfFile file, PdfDict dict) {
    final desc = file.dictOf(dict['FontDescriptor']);
    final flags = desc == null ? 0 : (file.numOf(desc['Flags'])?.toInt() ?? 0);
    final symbolic = flags & 4 != 0 && flags & 32 == 0;
    final std = Std14Metrics.canonicalName(baseFont);
    final subtype = file.nameOf(dict['Subtype']) ?? '';

    // Base encoding.
    Int32List? base;
    final encObj = file.resolve(dict['Encoding']);
    final diffs = <int, String>{};
    if (encObj is PdfName) {
      base = baseEncodingByName(encObj.value);
    } else if (encObj is PdfDict) {
      final be = file.nameOf(encObj['BaseEncoding']);
      if (be != null) base = baseEncodingByName(be);
      final d = file.arrayOf(encObj['Differences']);
      if (d != null) {
        var code = 0;
        for (final o in d.items) {
          final v = file.resolve(o);
          if (v is PdfNum) {
            code = v.intValue;
          } else if (v is PdfName) {
            if (code >= 0 && code < 256) diffs[code] = v.value;
            code++;
          }
        }
      }
    }
    Int32List? builtin;
    if (std == 'Symbol') {
      builtin = symbolEncodingTable;
    } else if (std == 'ZapfDingbats') {
      builtin = zapfEncodingTable;
    }
    if (base == null) {
      if (builtin != null) {
        base = builtin;
      } else if (subtype == 'TrueType' && !symbolic) {
        base = winAnsiEncodingTable;
      } else {
        base = standardEncodingTable;
      }
    } else if (builtin != null && encObj is! PdfName) {
      base = builtin;
    }

    if (isType3) {
      _file = file;
      _charProcs = file.dictOf(dict['CharProcs']);
      final fm = file.arrayOf(dict['FontMatrix']);
      if (fm != null && fm.items.length >= 6) {
        _fontMatrix = [
          for (var i = 0; i < 6; i++) file.numOf(fm.items[i])?.toDouble() ?? 0,
        ];
      }
      _diffNames.addAll(diffs);
    }
    final toUni = _toUnicode;
    for (var c = 0; c < 256; c++) {
      String? t;
      final dn = diffs[c];
      if (toUni != null) t = toUni.toUnicode(c, 1);
      if (t == null && dn != null) {
        t = glyphNameToUnicode(dn);
        if (t == null && dn.length == 1) t = dn; // e.g. /a
      }
      if (t == null && dn == null) {
        final cp = base[c];
        if (cp != 0) t = String.fromCharCode(cp);
      }
      if (t == null && dn == null && symbolic && c >= 0x20 && c < 0x7F) {
        t = String.fromCharCode(c);
      }
      _simpleText[c] = t;
    }

    // Widths.
    final first = file.numOf(dict['FirstChar'])?.toInt() ?? 0;
    final wArr = file.arrayOf(dict['Widths']);
    double scale = 1;
    if (isType3) {
      final fm = file.arrayOf(dict['FontMatrix']);
      if (fm != null && fm.items.length >= 6) {
        final a = file.numOf(fm.items[0])?.toDouble() ?? 0.001;
        scale = a.abs() * 1000;
        if (scale == 0) scale = 1;
      } else {
        scale = 1;
      }
    }
    if (wArr != null) {
      for (var i = 0; i < wArr.items.length; i++) {
        final c = first + i;
        if (c < 0 || c > 255) continue;
        final w = file.numOf(wArr.items[i]);
        if (w != null && w.isFinite) _simpleWidth[c] = w.toDouble() * scale;
      }
    }
    final missing = desc == null
        ? null
        : file.numOf(desc['MissingWidth'])?.toDouble();
    for (var c = 0; c < 256; c++) {
      if (_simpleWidth[c] != null) continue;
      double? w;
      if (std != null) {
        if (std == 'Symbol' || std == 'ZapfDingbats') {
          w = Std14Metrics.widthForCode(std, c)?.toDouble();
        } else {
          final t = _simpleText[c];
          if (t != null && t.isNotEmpty) {
            w = Std14Metrics.widthForUnicode(std, t.runes.first)?.toDouble();
          }
        }
      }
      if (w == null && missing != null && missing > 0) w = missing;
      _simpleWidth[c] = w;
    }
    // Fallback for fonts without metrics: the Helvetica/Times widths, else 500.
    for (var c = 0; c < 256; c++) {
      if (_simpleWidth[c] != null) continue;
      final t = _simpleText[c];
      double? w;
      if (t != null && t.isNotEmpty) {
        w = Std14Metrics.widthForUnicode(
          'Helvetica',
          t.runes.first,
        )?.toDouble();
      }
      _simpleWidth[c] = w ?? 500;
    }

    // Vertical extent.
    _readVertical(file, desc, std, isType3 ? dict : null);
    _symbolicFont = symbolic;
    _readInkSources(file, desc, std);
  }

  void _readInkSources(PdfFile file, PdfDict? desc, String? std) {
    if (std != null) {
      if (std.startsWith('Helvetica')) {
        _cap = 0.718;
        _xHeight = 0.523;
      } else if (std.startsWith('Times')) {
        _cap = 0.662;
        _xHeight = 0.450;
      } else if (std == 'Courier') {
        _cap = 0.562;
        _xHeight = 0.426;
      }
    }
    if (desc == null) return;
    final cap = file.numOf(desc['CapHeight'])?.toDouble();
    final xh = file.numOf(desc['XHeight'])?.toDouble();
    if (cap != null && cap > 100 && cap < 1200) _cap = cap / 1000;
    if (xh != null && xh > 100 && xh < 1000) {
      _xHeight = xh / 1000;
    } else if (cap != null && cap > 100 && cap < 1200) {
      _xHeight = _cap * 0.72;
    }
    final ff = file.streamOf(desc['FontFile2']);
    if (ff != null) {
      _ttf = TrueTypeFont.parse(file.streamData(ff));
    }
  }

  void _readVertical(PdfFile file, PdfDict? desc, String? std, PdfDict? type3) {
    double? asc = desc == null ? null : file.numOf(desc['Ascent'])?.toDouble();
    double? dsc = desc == null ? null : file.numOf(desc['Descent'])?.toDouble();
    if (type3 != null) {
      final bb = file.rectOf(type3['FontBBox']);
      final fm = file.arrayOf(type3['FontMatrix']);
      var d = 0.001;
      if (fm != null && fm.items.length >= 6) {
        d = file.numOf(fm.items[3])?.toDouble() ?? 0.001;
      }
      if (bb != null && (bb[3] - bb[1]) > 0) {
        // The matrix may flip y: take both corners.
        final y0 = bb[1] * d * 1000, y1 = bb[3] * d * 1000;
        asc = y0 > y1 ? y0 : y1;
        dsc = y0 > y1 ? y1 : y0;
      }
    }
    if ((asc == null || dsc == null || asc <= 0) && desc != null) {
      final bb = file.rectOf(desc['FontBBox']);
      if (bb != null && bb[3] > 0) {
        asc = bb[3];
        dsc = bb[1];
      }
    }
    if (std != null && (asc == null || dsc == null)) {
      final v = Std14Metrics.vertical(std);
      asc = v.$1;
      dsc = v.$2;
    }
    if (asc == null || dsc == null || asc <= 0 || asc > 2000) {
      asc = 800;
      dsc = -200;
    }
    if (dsc > 0) dsc = -dsc;
    if (dsc < -1000) dsc = -250;
    ascent = asc / 1000;
    descent = dsc / 1000;
  }

  // --- Type0 --------------------------------------------------------------------

  void _initType0(PdfFile file, PdfDict dict) {
    isType0 = true;
    final enc = file.resolve(dict['Encoding']);
    if (enc is PdfName) {
      final n = enc.value;
      if (n == 'Identity-H' || n == 'Identity-V') {
        _encoding = CMap()..codespace.add((2, 0, 0xFFFF));
        vertical = n.endsWith('-V');
      } else if (RegExp(r'^Uni.*-(UCS2|UTF16)-[HV]$').hasMatch(n)) {
        _encoding = CMap()..codespace.add((2, 0, 0xFFFF));
        _uniCodes = true;
        vertical = n.endsWith('-V');
      } else {
        vertical = n.endsWith('-V');
      }
    } else if (enc is PdfStream) {
      final cm = CMap.parse(file.streamData(enc));
      _encoding = cm;
      vertical = cm.vertical;
      final wm = file.numOf(enc.dict['WMode']);
      if (wm != null && wm.toInt() == 1) vertical = true;
    }
    if (_encoding == null || _encoding!.codespace.isEmpty) {
      final tcs = _toUnicode?.codespace ?? const <(int, int, int)>[];
      final cm = _encoding ?? CMap();
      if (tcs.isNotEmpty) {
        cm.codespace.addAll(tcs);
      } else {
        cm.codespace.add((2, 0, 0xFFFF));
      }
      _encoding = cm;
    }

    final desc0 = file.arrayOf(dict['DescendantFonts']);
    final cid = desc0 == null || desc0.items.isEmpty
        ? null
        : file.dictOf(desc0.items[0]);
    if (cid != null) {
      _dw = file.numOf(cid['DW'])?.toDouble() ?? 1000;
      _readW(file, file.arrayOf(cid['W']));
      final dw2 = file.arrayOf(cid['DW2']);
      if (dw2 != null && dw2.items.length >= 2) {
        _dw2Vy = file.numOf(dw2.items[0])?.toDouble() ?? 880;
        _dw2W1 = file.numOf(dw2.items[1])?.toDouble() ?? -1000;
      }
      final fd = file.dictOf(cid['FontDescriptor']);
      _readVertical(file, fd, null, null);
      _readInkSources(file, fd, null);
      final c2g = file.resolve(cid['CIDToGIDMap']);
      if (c2g is PdfStream) _cidToGid = file.streamData(c2g);
    } else {
      _readVertical(file, null, null, null);
    }
  }

  void _readW(PdfFile file, PdfArray? w) {
    if (w == null) return;
    final items = w.items;
    var i = 0;
    var guard = 0;
    while (i < items.length && guard++ < 2000000) {
      final a = file.numOf(items[i]);
      if (a == null) {
        i++;
        continue;
      }
      if (i + 1 >= items.length) break;
      final second = file.resolve(items[i + 1]);
      if (second is PdfArray) {
        var c = a.toInt();
        for (final o in second.items) {
          final v = file.numOf(o);
          if (v != null) _cidWidth[c] = v.toDouble();
          c++;
        }
        i += 2;
      } else if (second is PdfNum && i + 2 < items.length) {
        final v = file.numOf(items[i + 2]);
        if (v != null) {
          _cidWidthRanges.add((a.toInt(), second.intValue, v.toDouble()));
        }
        i += 3;
      } else {
        i++;
      }
    }
  }

  double _cidW(int cid) {
    final w = _cidWidth[cid];
    if (w != null) return w;
    for (final r in _cidWidthRanges) {
      if (cid >= r.$1 && cid <= r.$2) return r.$3;
    }
    return _dw;
  }

  // --- decoding -------------------------------------------------------------------

  /// Decodes a shown string into glyphs.
  List<FontGlyph> decode(Uint8List s) {
    final out = <FontGlyph>[];
    if (!isType0) {
      for (final c in s) {
        final text = _simpleText[c] ?? '�';
        final ink = _ink(c, text, c);
        out.add(
          FontGlyph(c, text, (_simpleWidth[c] ?? 500) / 1000, c == 32, 0, ink),
        );
      }
      return out;
    }
    final enc = _encoding!;
    var pos = 0;
    while (pos < s.length) {
      final (code, len) = enc.nextCode(s, pos);
      if (len <= 0) break;
      pos += len;
      String? text = _toUnicode?.toUnicode(code, len);
      if (text == null && _uniCodes) {
        if (code >= 0xD800 && code <= 0xDFFF) {
          text = null;
        } else {
          text = String.fromCharCode(code);
        }
      }
      final cid = enc.toCid(code, len) ?? code;
      final w = _cidW(cid) / 1000;
      final t = text ?? '�';
      if (vertical) {
        out.add(FontGlyph(code, t, w, false, _dw2W1 / 1000));
      } else {
        final ink = _ink(code, t, cid);
        out.add(FontGlyph(code, t, w, len == 1 && code == 32, 0, ink));
      }
    }
    return out;
  }

  /// Vertical ink extent (em) of the glyph for [code]/[text]/[cidOrCode].
  GlyphInk? _ink(int code, String text, int cidOrCode) {
    if (isType3) return _type3Ink(code);
    final key = isType0 ? cidOrCode : code;
    if (_inkCache.containsKey(key)) return _inkCache[key];
    GlyphInk? r;
    final tt = _ttf;
    if (tt != null) {
      int gid;
      if (isType0) {
        final m = _cidToGid;
        if (m == null) {
          gid = cidOrCode;
        } else {
          gid = cidOrCode * 2 + 1 < m.length
              ? (m[cidOrCode * 2] << 8) | m[cidOrCode * 2 + 1]
              : 0;
        }
      } else {
        final cp = text.isEmpty ? code : text.runes.first;
        gid = tt.glyphFor(_symbolicFont ? code : cp, symbolic: _symbolicFont);
        if (gid == 0) gid = tt.glyphFor(code, symbolic: true);
      }
      final box = tt.inkBox(gid);
      if (box != null) r = GlyphInk(box.$2, box.$4, box.$1, box.$3);
      if (r == null && _isBlank(text)) {
        _inkCache[key] = null;
        return null;
      }
    }
    r ??= _estimate(text);
    if (_inkCache.length > 5000) _inkCache.clear();
    _inkCache[key] = r;
    return r;
  }

  /// The glyph box a Type3 glyph procedure declares with `d1`.
  GlyphInk? _type3Ink(int code) {
    if (_inkCache.containsKey(code)) return _inkCache[code];
    GlyphInk? r;
    try {
      final name = _diffNames[code];
      final procs = _charProcs;
      final file = _file;
      if (name != null && procs != null && file != null) {
        final s = file.streamOf(procs[name]);
        if (s != null) {
          final data = file.streamData(s);
          final end = data.length < 200 ? data.length : 200;
          final lex = Lexer(Uint8List.sublistView(data, 0, end));
          final nums = <double>[];
          while (true) {
            final t = lex.next();
            if (t == Tok.eof) break;
            if (t == Tok.integer || t == Tok.real) {
              nums.add(lex.numValue.toDouble());
            } else if (t == Tok.keyword) {
              if (lex.strValue == 'd1' && nums.length >= 6) {
                final m = _fontMatrix;
                final xa = m[0] * nums[2] + m[4], xb = m[0] * nums[4] + m[4];
                final ya = m[3] * nums[3] + m[5], yb = m[3] * nums[5] + m[5];
                r = GlyphInk(
                  ya < yb ? ya : yb,
                  ya < yb ? yb : ya,
                  xa < xb ? xa : xb,
                  xa < xb ? xb : xa,
                  true,
                );
              }
              break;
            } else {
              break;
            }
          }
        }
      }
    } on Object {
      r = null;
    }
    _inkCache[code] = r;
    return r;
  }

  static bool _isBlank(String t) {
    for (final c in t.runes) {
      if (c != 0x20 && c != 0xA0 && c != 0x09) return false;
    }
    return true;
  }

  /// Estimates the ink extent from the character class and the font's cap
  /// and x heights.
  GlyphInk? _estimate(String text) {
    if (text.isEmpty) return null;
    final r = text.runes.first;
    if (r == 0x20 || r == 0xA0) return null;
    final cap = _cap, xh = _xHeight;
    if (r >= 0x41 && r <= 0x5A) {
      return GlyphInk(r == 0x51 || r == 0x4A ? -0.1 : 0, cap);
    }
    if (r >= 0x30 && r <= 0x39) return GlyphInk(0, cap);
    if (r >= 0x61 && r <= 0x7A) {
      const asc = 'bdfhklit';
      const desc = 'gpqy';
      final ch = String.fromCharCode(r);
      if (ch == 'j') return GlyphInk(-0.21, cap);
      if (asc.contains(ch)) return GlyphInk(0, cap * 1.02);
      if (desc.contains(ch)) return GlyphInk(-0.21, xh);
      return GlyphInk(0, xh);
    }
    if (r == 0x2E || r == 0x2C || r == 0x3A || r == 0x3B) {
      return GlyphInk(
        r == 0x2C || r == 0x3B ? -0.12 : 0,
        r == 0x3A || r == 0x3B ? xh : 0.11,
      );
    }
    if (r < 0x2E0) return GlyphInk(0, cap);
    return null;
  }

  /// Vertical origin offset in em for vertical fonts.
  double get verticalOriginY => _dw2Vy / 1000;
}
