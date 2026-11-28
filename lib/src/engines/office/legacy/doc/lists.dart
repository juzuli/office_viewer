import 'dart:typed_data';

import '../../ooxml/docx/docx_numbering.dart';
import '../legacy_common.dart';
import 'fib.dart';
import 'sprm.dart';

/// One level of a list (`LVL`, [MS-DOC] 2.9.150): number format, start value,
/// the label text with level placeholders, and the paragraph/character
/// properties the level applies.
class ListLevel {
  ListLevel({
    required this.start,
    required this.nfc,
    required this.followChar,
    required this.text,
    required this.papx,
    required this.chpx,
    required this.left,
    required this.hanging,
  });

  /// `iStartAt`.
  final int start;

  /// `nfc`: 0 arabic, 1 upper roman, 2 lower roman, 3 upper letter,
  /// 4 lower letter, 23 bullet, 255 none, ...
  final int nfc;

  /// `ixchFollow`: 0 tab, 1 space, 2 nothing.
  final int followChar;

  /// The label template with `%1`..`%9` where a level number goes.
  final String text;

  /// The level's paragraph `grpprl` (indents) and character `grpprl`.
  final Uint8List papx;
  final Uint8List chpx;

  /// Indents from [papx] in twips (left, hanging), when it sets them.
  final int? left;
  final int? hanging;

  DocNumFmt get format => switch (nfc) {
    1 => DocNumFmt.upperRoman,
    2 => DocNumFmt.lowerRoman,
    3 => DocNumFmt.upperLetter,
    4 => DocNumFmt.lowerLetter,
    23 => DocNumFmt.bullet,
    255 => DocNumFmt.none,
    _ => DocNumFmt.decimal,
  };

  bool get isBullet => nfc == 23;
}

/// A list definition (`LSTF` + its levels).
class ListDef {
  ListDef(this.lsid, this.simple, this.levels);

  final int lsid;
  final bool simple;
  final List<ListLevel> levels;
}

/// A list override (`LFO`): which list a paragraph's `ilfo` uses, with
/// per-level start values and replacement levels.
class ListOverride {
  ListOverride(this.lsid);

  final int lsid;
  final Map<int, int> startAt = {};
  final Map<int, ListLevel> levels = {};
}

/// The list tables (`PlfLst` and `PlfLfo`).
class ListTables {
  ListTables(this.lists, this.overrides);

  const ListTables.empty() : lists = const {}, overrides = const [];

  /// Definitions by `lsid`.
  final Map<int, ListDef> lists;

  /// Overrides in file order; `sprmPIlfo` `n` selects `overrides[n - 1]`.
  final List<ListOverride> overrides;

  /// The `DocxNumbering` equivalent: `numId` = `ilfo`.
  DocxNumbering toNumbering() {
    final abstracts = <int, DocAbstractNum>{};
    final nums = <int, DocNumInstance>{};
    for (var i = 0; i < overrides.length; i++) {
      final lfo = overrides[i];
      final def = lists[lfo.lsid];
      if (def == null) continue;
      final ilfo = i + 1;
      final levels = <int, DocNumLevel>{};
      for (var l = 0; l < def.levels.length; l++) {
        final lvl = lfo.levels[l] ?? def.levels[l];
        levels[l] = DocNumLevel(
          ilvl: l,
          numFmt: lvl.format,
          lvlText: lvl.text,
          start: lvl.start,
          indentLeftTwip: lvl.left,
          indentHangingTwip: lvl.hanging,
        );
      }
      abstracts[ilfo] = DocAbstractNum(abstractNumId: ilfo, levels: levels);
      nums[ilfo] = DocNumInstance(
        numId: ilfo,
        abstractNumId: ilfo,
        startOverrides: Map.of(lfo.startAt),
      );
    }
    return DocxNumbering(abstractNums: abstracts, nums: nums);
  }

  /// The level of override [ilfo] (1-based) at [ilvl].
  ListLevel? levelFor(int ilfo, int ilvl) {
    if (ilfo < 1 || ilfo > overrides.length) return null;
    final lfo = overrides[ilfo - 1];
    final def = lists[lfo.lsid];
    if (def == null) return null;
    if (def.levels.isEmpty) return null;
    final l = ilvl < def.levels.length ? ilvl : def.levels.length - 1;
    return lfo.levels[l] ?? def.levels[l];
  }

  static ListTables parse(Uint8List table, FcLcb plfLst, FcLcb plfLfo) {
    final lists = <int, ListDef>{};
    final overrides = <ListOverride>[];
    if (plfLst.lcb >= 2 && plfLst.fc + plfLst.lcb <= table.length) {
      _parseLst(table, plfLst, lists);
    }
    if (plfLfo.lcb >= 4 && plfLfo.fc + plfLfo.lcb <= table.length) {
      _parseLfo(table, plfLfo, lists, overrides);
    }
    return ListTables(lists, overrides);
  }

  static void _parseLst(Uint8List t, FcLcb loc, Map<int, ListDef> out) {
    final d = ByteData.sublistView(t);
    final end = loc.fc + loc.lcb;
    final c = d.getUint16(loc.fc, Endian.little);
    final lstfStart = loc.fc + 2;
    final count = c < (loc.lcb - 2) ~/ 28 ? c : (loc.lcb - 2) ~/ 28;
    var pos = lstfStart + count * 28;
    for (var i = 0; i < count; i++) {
      final o = lstfStart + i * 28;
      final lsid = d.getInt32(o, Endian.little);
      final simple = t[o + 26] & 1 != 0;
      final n = simple ? 1 : 9;
      final levels = <ListLevel>[];
      for (var l = 0; l < n; l++) {
        final r = _parseLvl(t, pos, end);
        if (r == null) return;
        levels.add(r.$1);
        pos = r.$2;
      }
      out[lsid] = ListDef(lsid, simple, levels);
    }
  }

  static void _parseLfo(
    Uint8List t,
    FcLcb loc,
    Map<int, ListDef> lists,
    List<ListOverride> out,
  ) {
    final d = ByteData.sublistView(t);
    final end = loc.fc + loc.lcb;
    final n = d.getUint32(loc.fc, Endian.little);
    final lfoStart = loc.fc + 4;
    final count = n < (loc.lcb - 4) ~/ 16 ? n : (loc.lcb - 4) ~/ 16;
    var pos = lfoStart + count * 16;
    for (var i = 0; i < count; i++) {
      final o = lfoStart + i * 16;
      final lsid = d.getInt32(o, Endian.little);
      final clfolvl = t[o + 12];
      final lfo = ListOverride(lsid);
      // LFOData starts with a cp (0xFFFFFFFF); tolerate its absence.
      if (pos + 4 <= end && d.getUint32(pos, Endian.little) == 0xFFFFFFFF) {
        pos += 4;
      }
      for (var k = 0; k < clfolvl; k++) {
        if (pos + 8 > end) break;
        final startAt = d.getInt32(pos, Endian.little);
        final flags = d.getUint32(pos + 4, Endian.little);
        pos += 8;
        final ilvl = flags & 0xF;
        final fStart = flags & 0x10 != 0;
        final fFormatting = flags & 0x20 != 0;
        if (fFormatting) {
          final r = _parseLvl(t, pos, end);
          if (r == null) break;
          lfo.levels[ilvl] = r.$1;
          pos = r.$2;
        }
        if (fStart) lfo.startAt[ilvl] = startAt;
      }
      out.add(lfo);
    }
  }

  /// Parses an `LVL` at [pos]; returns it and the offset after it.
  static (ListLevel, int)? _parseLvl(Uint8List t, int pos, int end) {
    if (pos + 28 > end) return null;
    final d = ByteData.sublistView(t);
    final start = d.getInt32(pos, Endian.little);
    final nfc = t[pos + 4];
    final nums = [for (var i = 0; i < 9; i++) t[pos + 6 + i]];
    final follow = t[pos + 15];
    final cbChpx = t[pos + 24];
    final cbPapx = t[pos + 25];
    var p = pos + 28;
    if (p + cbPapx + cbChpx + 2 > end) return null;
    final papx = Uint8List.sublistView(t, p, p + cbPapx);
    p += cbPapx;
    final chpx = Uint8List.sublistView(t, p, p + cbChpx);
    p += cbChpx;
    final cch = d.getUint16(p, Endian.little);
    p += 2;
    if (p + cch * 2 > end) return null;
    final raw = decodeUtf16Le(t, p, cch);
    p += cch * 2;
    // Placeholders: rgbxchNums holds the 1-based position of each level
    // number inside the text; the character there is the level index.
    final marks = {
      for (final v in nums)
        if (v != 0) v,
    };
    final buf = StringBuffer();
    for (var i = 0; i < raw.length; i++) {
      final code = raw.codeUnitAt(i);
      if (marks.contains(i + 1) && code < 9) {
        buf.write('%${code + 1}');
      } else {
        buf.writeCharCode(code);
      }
    }
    final pp = ParaProps();
    applyParaGrpprl(pp, papx);
    final left = pp.left;
    final first = pp.first;
    return (
      ListLevel(
        start: start,
        nfc: nfc,
        followChar: follow,
        text: buf.toString(),
        papx: papx,
        chpx: chpx,
        left: left,
        hanging: first != null && first < 0 ? -first : null,
      ),
      p,
    );
  }
}
