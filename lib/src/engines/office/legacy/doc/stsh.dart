import 'dart:typed_data';

import '../../../../errors.dart';
import '../legacy_common.dart';
import 'fib.dart';
import 'sprm.dart';

/// The font table (`SttbfFfn`, [MS-DOC] 2.9.273): font names by `ftc` index.
class FontTable {
  FontTable(this.names);

  const FontTable.empty() : names = const [];

  final List<String> names;

  /// The typeface for font index [ftc], or null when it has none.
  String? nameOf(int? ftc) {
    if (ftc == null || ftc < 0 || ftc >= names.length) return null;
    final n = names[ftc];
    return n.isEmpty ? null : n;
  }

  static FontTable parse(Uint8List table, FcLcb loc) {
    if (loc.lcb < 4 || loc.fc + loc.lcb > table.length) {
      return const FontTable.empty();
    }
    final end = loc.fc + loc.lcb;
    var pos = loc.fc;
    final count = table[pos] | (table[pos + 1] << 8);
    pos += 4; // cData, cbExtra
    final names = <String>[];
    for (var i = 0; i < count && pos < end; i++) {
      final cb = table[pos];
      final entryEnd = pos + 1 + cb;
      if (cb == 0 || entryEnd > end) {
        names.add('');
        pos = entryEnd > end ? end : entryEnd;
        continue;
      }
      // cbFfnM1, then prq/ff, wWeight, chs, ixchSzAlt, panose(10), fs(24):
      // the name starts 40 bytes in and runs to a NUL.
      final nameStart = pos + 40;
      var name = '';
      if (nameStart < entryEnd) {
        var chars = 0;
        while (nameStart + chars * 2 + 1 < entryEnd &&
            (table[nameStart + chars * 2] != 0 ||
                table[nameStart + chars * 2 + 1] != 0)) {
          chars++;
        }
        name = decodeUtf16Le(table, nameStart, chars);
      }
      names.add(name);
      pos = entryEnd;
    }
    return FontTable(names);
  }
}

/// A style definition (`STD`, [MS-DOC] 2.9.260).
class StyleDef {
  StyleDef({
    required this.istd,
    required this.name,
    required this.stk,
    required this.basedOn,
    required this.next,
    required this.papx,
    required this.chpx,
  });

  final int istd;
  final String name;

  /// 1 paragraph, 2 character, 3 table, 4 list.
  final int stk;

  /// `istdBase`, or -1.
  final int basedOn;

  /// `istdNext`, or -1.
  final int next;

  /// The style's paragraph `grpprl` (without the leading `istd`), or null.
  final Uint8List? papx;

  /// The style's character `grpprl`, or null.
  final Uint8List? chpx;

  /// The OOXML-style id (`Heading1`) used as the paragraph's `pStyleId`.
  String get styleId => styleIdFromName(name, istd);
}

/// `heading 1` -> `Heading1`, `Body Text` -> `BodyText` (the OOXML
/// convention for built-in styles); `Style<istd>` for an empty name.
String styleIdFromName(String name, int istd) {
  final primary = name.split(',').first.trim();
  final buf = StringBuffer();
  var upper = true;
  for (final c in primary.runes) {
    final ch = String.fromCharCode(c);
    final alnum = RegExp(r'[A-Za-z0-9]').hasMatch(ch);
    if (alnum) {
      buf.write(upper ? ch.toUpperCase() : ch);
      upper = false;
    } else {
      upper = true;
    }
  }
  final s = buf.toString();
  return s.isEmpty ? 'Style$istd' : s;
}

/// Resolved properties of a style (its chain folded together).
class ResolvedStyle {
  ResolvedStyle(this.chp, this.pap);

  final CharProps chp;
  final ParaProps pap;
}

/// The style sheet (`STSH`): definitions and inheritance.
///
/// [resolve] folds `istdBase` chains (the base first, a loop or an
/// over-long chain is cut) into a [ResolvedStyle]; the result is cached.
class StyleSheet {
  StyleSheet(this.styles, this.defaultFtc);

  /// Index = `istd`; empty slots are null.
  final List<StyleDef?> styles;

  /// `Stshi.ftcAsci`: the font index of the document default.
  final int defaultFtc;

  static const int maxChain = 64;
  static const int maxStyles = 4096;

  final Map<int, ResolvedStyle> _cache = {};

  /// Counts unknown `sprm`s found in style definitions.
  final SprmStats stats = SprmStats();

  StyleDef? operator [](int istd) =>
      istd >= 0 && istd < styles.length ? styles[istd] : null;

  /// The properties of style [istd], base styles folded in. An unknown index
  /// resolves to the defaults.
  ResolvedStyle resolve(int istd) {
    final hit = _cache[istd];
    if (hit != null) return hit;
    // Walk to the root first (bounded; stops on a loop).
    final chain = <StyleDef>[];
    final seen = <int>{};
    var cur = istd;
    while (cur >= 0 && chain.length < maxChain && seen.add(cur)) {
      final def = this[cur];
      if (def == null) break;
      chain.add(def);
      cur = def.basedOn;
    }
    // Paragraph styles carry the document defaults; a character style only
    // what it sets.
    final isChar = chain.isNotEmpty && chain.first.stk == 2;
    final chp = CharProps();
    if (!isChar) {
      chp
        ..hps = 20
        ..ftcAscii = defaultFtc;
    }
    final pap = ParaProps();
    for (final def in chain.reversed) {
      final p = def.papx;
      if (p != null) applyParaGrpprl(pap, p, stats: stats);
      final c = def.chpx;
      if (c != null) applyCharGrpprl(chp, c, stats: stats);
    }
    final r = ResolvedStyle(chp, pap);
    _cache[istd] = r;
    return r;
  }

  /// Parses the `STSH` at [loc] in [table].
  static StyleSheet parse(Uint8List table, FcLcb loc) {
    if (loc.lcb < 20 || loc.fc + loc.lcb > table.length) {
      return StyleSheet(const [], 0);
    }
    final d = ByteData.sublistView(table);
    final end = loc.fc + loc.lcb;
    final cbStshi = d.getUint16(loc.fc, Endian.little);
    final si = loc.fc + 2;
    if (cbStshi < 18 || si + cbStshi > end) {
      throw const CorruptDocumentError('Damaged style sheet header.');
    }
    final cstd = d.getUint16(si, Endian.little);
    final cbBase = d.getUint16(si + 2, Endian.little);
    final ftcAsci = d.getUint16(si + 12, Endian.little);
    if (cstd > maxStyles) {
      throw const CorruptDocumentError('Too many styles.');
    }
    var pos = si + cbStshi;
    final out = <StyleDef?>[];
    for (var i = 0; i < cstd; i++) {
      if (pos + 2 > end) break;
      final cbStd = d.getUint16(pos, Endian.little);
      pos += 2;
      if (cbStd == 0) {
        out.add(null);
        continue;
      }
      if (pos + cbStd > end) break;
      out.add(_parseStd(table, pos, cbStd, cbBase, i));
      pos += cbStd;
    }
    return StyleSheet(out, ftcAsci);
  }

  static StyleDef? _parseStd(
    Uint8List t,
    int start,
    int cb,
    int cbBase,
    int istd,
  ) {
    if (cbBase < 10 || cbBase > cb) return null;
    final d = ByteData.sublistView(t);
    final w1 = d.getUint16(start + 2, Endian.little);
    final w2 = d.getUint16(start + 4, Endian.little);
    final stk = w1 & 0xF;
    final base = w1 >> 4;
    final cupx = w2 & 0xF;
    final nextIdx = w2 >> 4;
    final end = start + cb;
    var pos = start + cbBase;
    if (pos + 2 > end) return null;
    final cch = d.getUint16(pos, Endian.little);
    final nameBytes = cch * 2;
    if (pos + 2 + nameBytes > end) return null;
    final name = decodeUtf16Le(t, pos + 2, cch);
    pos += 2 + nameBytes + 2; // NUL terminator
    if ((pos - start) & 1 != 0) pos++;
    final upx = <(int, int)>[];
    for (var i = 0; i < cupx; i++) {
      if (pos + 2 > end) break;
      final cbUpx = d.getUint16(pos, Endian.little);
      pos += 2;
      if (pos + cbUpx > end) break;
      upx.add((pos, pos + cbUpx));
      pos += cbUpx;
      if ((pos - start) & 1 != 0) pos++;
    }
    Uint8List? papx, chpx;
    if (stk == 1 && upx.isNotEmpty) {
      final (a, b) = upx[0];
      if (b - a >= 2) papx = Uint8List.sublistView(t, a + 2, b);
      if (upx.length > 1) {
        chpx = Uint8List.sublistView(t, upx[1].$1, upx[1].$2);
      }
    } else if (stk == 2 && upx.isNotEmpty) {
      chpx = Uint8List.sublistView(t, upx[0].$1, upx[0].$2);
    } else if (stk == 3 && upx.length >= 3) {
      final (a, b) = upx[1];
      if (b - a >= 2) papx = Uint8List.sublistView(t, a + 2, b);
      chpx = Uint8List.sublistView(t, upx[2].$1, upx[2].$2);
    }
    return StyleDef(
      istd: istd,
      name: name,
      stk: stk,
      basedOn: base == 0xFFF ? -1 : base,
      next: nextIdx == 0xFFF ? -1 : nextIdx,
      papx: papx,
      chpx: chpx,
    );
  }
}
