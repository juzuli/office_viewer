// A Word 97-2003 (.doc) writer for tests, implemented from [MS-DOC].
//
// It builds real files (FIB, piece table, FKPs, style sheet, lists, headers,
// footnotes, bookmarks, pictures) so every feature of the reader can be
// exercised with a crafted document; it is not a general DOC writer.
import 'dart:typed_data';

import '../../helpers/cfb_writer.dart';

// --- sprm builders -------------------------------------------------------------

List<int> sprm8(int op, int v) => [op & 0xFF, op >> 8, v & 0xFF];

List<int> sprm16(int op, int v) => [
  op & 0xFF,
  op >> 8,
  v & 0xFF,
  (v >> 8) & 0xFF,
];

List<int> sprm32(int op, int v) => [
  op & 0xFF,
  op >> 8,
  v & 0xFF,
  (v >> 8) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 24) & 0xFF,
];

/// A variable-length sprm with a one byte size.
List<int> sprmVar(int op, List<int> payload) => [
  op & 0xFF,
  op >> 8,
  payload.length,
  ...payload,
];

List<int> u16le(int v) => [v & 0xFF, (v >> 8) & 0xFF];

List<int> u32le(int v) => [
  v & 0xFF,
  (v >> 8) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 24) & 0xFF,
];

List<int> utf16le(String s) => [for (final c in s.codeUnits) ...u16le(c)];

/// `sprmTDefTable`: [boundaries] (twips, cells + 1) and one `TC80` flag word
/// per cell (see the reader: bit 0 first merged, 1 merged, 5 vertical merge,
/// 6 vertical restart).
List<int> sprmTDefTable(
  List<int> boundaries, {
  List<int>? tcFlags,
  List<List<int>>? tcBorders,
}) {
  final n = boundaries.length - 1;
  final data = <int>[
    n,
    for (final b in boundaries) ...u16le(b & 0xFFFF),
    for (var i = 0; i < n; i++) ...[
      ...u16le(tcFlags != null && i < tcFlags.length ? tcFlags[i] : 0),
      ...u16le(0), // wWidth
      // brcTop, brcLeft, brcBottom, brcRight (BRC80)
      ...(tcBorders != null && i < tcBorders.length
          ? tcBorders[i]
          : List<int>.filled(16, 0)),
    ],
  ];
  return [0x08, 0xD6, ...u16le(data.length + 1), ...data];
}

/// A `BRC80`: width in 1/8 pt, type, `ico`.
List<int> brc80(int width, int type, int ico) => [width, type, ico, 0];

/// `sprmTTableBorders80`: the same [brc] on all six sides.
List<int> sprmTableBorders80(List<int> brc) =>
    sprmVar(0xD605, [for (var i = 0; i < 6; i++) ...brc]);

List<int> grp(List<List<int>> sprms) => [for (final s in sprms) ...s];

// Common sprms.
List<int> bold([bool on = true]) => sprm8(0x0835, on ? 1 : 0);
List<int> italic([bool on = true]) => sprm8(0x0836, on ? 1 : 0);
List<int> strike() => sprm8(0x0837, 1);
List<int> underline([int kind = 1]) => sprm8(0x2A3E, kind);
List<int> fontSize(int halfPts) => sprm16(0x4A43, halfPts);
List<int> fontAscii(int ftc) => sprm16(0x4A4F, ftc);
List<int> colorIco(int ico) => sprm8(0x2A42, ico);
List<int> colorRgb(int r, int g, int b) => [0x70, 0x68, r, g, b, 0];
List<int> highlight(int ico) => sprm8(0x2A0C, ico);
List<int> superscript() => sprm8(0x2A48, 1);
List<int> subscript() => sprm8(0x2A48, 2);
List<int> caps() => sprm8(0x083B, 1);
List<int> vanish() => sprm8(0x083C, 1);
List<int> charStyle(int istd) => sprm16(0x4A30, istd);
List<int> fSpec() => sprm8(0x0855, 1);
List<int> picLocation(int fc) => sprm32(0x6A03, fc);

List<int> justify(int jc) => sprm8(0x2461, jc);
List<int> indentLeft(int twips) => sprm16(0x845E, twips);
List<int> indentRight(int twips) => sprm16(0x845D, twips);
List<int> indentFirst(int twips) => sprm16(0x8460, twips);
List<int> spaceBefore(int twips) => sprm16(0xA413, twips);
List<int> spaceAfter(int twips) => sprm16(0xA414, twips);
List<int> lineSpacing(int val, {bool multiple = true}) => [
  0x12,
  0x64,
  ...u16le(val & 0xFFFF),
  ...u16le(multiple ? 1 : 0),
];
List<int> pageBreakBefore() => sprm8(0x2407, 1);
List<int> keepNext() => sprm8(0x2406, 1);
List<int> outlineLevel(int lvl) => sprm8(0x2640, lvl);
List<int> inTable() => sprm8(0x2416, 1);
List<int> ttp() => sprm8(0x2417, 1);
List<int> ilfo(int v) => sprm16(0x460B, v);
List<int> ilvl(int v) => sprm8(0x260A, v);

// --- stories -------------------------------------------------------------------

class _CharRun {
  _CharRun(this.start, this.end, this.chpx);

  final int start;
  final int end;
  final List<int> chpx;
}

class _ParaRun {
  _ParaRun(this.start, this.end, this.istd, this.papx);

  final int start;
  final int end;
  final int istd;
  final List<int> papx;
}

/// A text story (main text, footnotes, a header ...): text with character
/// runs and paragraph properties, indexed by story-relative CP.
class Story {
  final List<int> units = [];
  final List<_CharRun> _charRuns = [];
  final List<_ParaRun> _paraRuns = [];
  int _paraStart = 0;

  int get cp => units.length;

  /// Appends [text] with the character `grpprl` [chpx] (no paragraph end).
  void run(String text, {List<int>? chpx}) {
    final start = units.length;
    units.addAll(text.codeUnits);
    if (chpx != null && chpx.isNotEmpty && units.length > start) {
      _charRuns.add(_CharRun(start, units.length, chpx));
    }
  }

  /// Ends the current paragraph with [mark] (`\r`, `\x07` for a cell, `\f`
  /// for a section mark).
  void endPara({
    int istd = 0,
    List<int> papx = const [],
    String mark = '\r',
    List<int>? markChpx,
  }) {
    run(mark, chpx: markChpx);
    _paraRuns.add(_ParaRun(_paraStart, units.length, istd, papx));
    _paraStart = units.length;
  }

  /// One paragraph: [text] then the mark.
  void para(
    String text, {
    int istd = 0,
    List<int> papx = const [],
    List<int>? chpx,
    String mark = '\r',
  }) {
    run(text, chpx: chpx);
    endPara(istd: istd, papx: papx, mark: mark);
  }

  /// A table: [rows] of cell texts. [boundaries] are the cell edges in twips
  /// (cells + 1); the row's `TAP` goes on the end-of-row mark.
  void table(
    List<List<String>> rows, {
    required List<int> boundaries,
    List<int> tapExtra = const [],
    List<int>? tcFlags,
    List<List<int>?>? tcFlagsByRow,
    List<int> cellPapx = const [],
  }) {
    for (var r = 0; r < rows.length; r++) {
      final row = rows[r];
      final flags = tcFlagsByRow != null && r < tcFlagsByRow.length
          ? tcFlagsByRow[r]
          : tcFlags;
      for (final cell in row) {
        run(cell);
        endPara(papx: [...inTable(), ...cellPapx], mark: '\x07');
      }
      endPara(
        papx: [
          ...inTable(),
          ...ttp(),
          ...sprmTDefTable(boundaries, tcFlags: flags),
          ...tapExtra,
        ],
        mark: '\x07',
      );
    }
  }
}

// --- lists ---------------------------------------------------------------------

/// A list level for [DocWriter.addList].
class LevelSpec {
  const LevelSpec({
    this.nfc = 0,
    this.text = '%1.',
    this.start = 1,
    this.left = 720,
    this.hanging = 360,
  });

  /// `nfc`: 0 arabic, 1 upper roman, 2 lower roman, 3 upper letter,
  /// 4 lower letter, 23 bullet, 255 none.
  final int nfc;

  /// Template with `%1`..`%9`; a bullet is its literal character.
  final String text;
  final int start;
  final int left;
  final int hanging;
}

class _ListDef {
  _ListDef(this.lsid, this.levels, this.simple);

  final int lsid;
  final List<LevelSpec> levels;
  final bool simple;
}

class _Override {
  _Override(this.lsid, this.startAt, this.replace);

  final int lsid;
  final Map<int, int> startAt;
  final Map<int, LevelSpec> replace;
}

// --- styles --------------------------------------------------------------------

class StyleSpec {
  const StyleSpec(
    this.name, {
    this.stk = 1,
    this.basedOn = 0xFFF,
    this.papx = const [],
    this.chpx = const [],
  });

  final String name;

  /// 1 paragraph, 2 character.
  final int stk;
  final int basedOn;
  final List<int> papx;
  final List<int> chpx;
}

// --- the writer ----------------------------------------------------------------

/// Which header/footer of a section ([DocWriter.header]).
enum HeaderKind {
  evenHeader,
  defaultHeader,
  evenFooter,
  defaultFooter,
  firstHeader,
  firstFooter,
}

class _SectionSpec {
  _SectionSpec(this.endCp, this.sprms);

  final int endCp;
  final List<int> sprms;
}

class _Bookmark {
  _Bookmark(this.name, this.start, this.end);

  final String name;
  final int start;
  final int end;
}

class _Note {
  _Note(this.refCp, this.text, this.auto);

  final int refCp;
  final String text;
  final bool auto;
}

/// Builds a `.doc` compound file.
class DocWriter {
  DocWriter({
    this.nFib = 0x00C1,
    this.table1 = true,
    this.pieceChars,
    this.forceUnicode = false,
    this.reversePieces = false,
  });

  final int nFib;

  /// Use `1Table` (true) or `0Table`.
  final bool table1;

  /// Split the text into pieces of at most this many characters.
  final int? pieceChars;

  /// Store every piece as UTF-16.
  final bool forceUnicode;

  /// Place the pieces in reverse order in the file (a fast-saved layout).
  final bool reversePieces;

  final Story main = Story();
  final List<StyleSpec> styles = [const StyleSpec('Normal')];
  final List<String> fonts = ['Times New Roman', 'Arial', 'Courier New'];
  final List<List<int>?> pieceProps = [];
  final List<_Note> _notes = [];
  final List<_Note> _endnotes = [];
  final List<_Bookmark> _bookmarks = [];
  final List<_ListDef> _lists = [];
  final List<_Override> _overrides = [];
  final List<_SectionSpec> _sections = [];
  final Map<int, Map<HeaderKind, Story>> _headers = {};
  final BytesBuilder _data = BytesBuilder();
  List<int> lastSectionSprms = const [];

  /// Extra raw FIB flag bits (encryption tests).
  int extraFlags = 0;

  /// Drops the `Data` stream from the file.
  bool omitData = false;

  /// Records a section break: ends the current paragraph with a section mark
  /// and starts a new section with [nextSprms] (the section that ends here
  /// gets [sprms]).
  void sectionBreak(List<int> sprms) {
    main.endPara(mark: '\f');
    _sections.add(_SectionSpec(main.cp, sprms));
  }

  /// Adds a header/footer story to section [section].
  void header(int section, HeaderKind kind, void Function(Story s) fill) {
    final s = Story();
    fill(s);
    (_headers[section] ??= {})[kind] = s;
  }

  /// Inserts a footnote reference at the end of the main text so far; the
  /// reference is a 0x02 character marked `fSpec`.
  void footnote(String text, {bool auto = true}) {
    final cp = main.cp;
    main.run(auto ? '\x02' : '*', chpx: auto ? fSpec() : null);
    _notes.add(_Note(cp, text, auto));
  }

  void endnote(String text) {
    final cp = main.cp;
    main.run('\x02', chpx: fSpec());
    _endnotes.add(_Note(cp, text, true));
  }

  void bookmark(String name, int startCp, int endCp) =>
      _bookmarks.add(_Bookmark(name, startCp, endCp));

  /// Defines a list; returns its `lsid`.
  int addList(List<LevelSpec> levels, {bool simple = false}) {
    final lsid = 1000 + _lists.length;
    _lists.add(_ListDef(lsid, levels, simple));
    return lsid;
  }

  /// Adds a list override; returns its `ilfo` (1-based).
  int addOverride(
    int lsid, {
    Map<int, int> startAt = const {},
    Map<int, LevelSpec> replace = const {},
  }) {
    _overrides.add(_Override(lsid, startAt, replace));
    return _overrides.length;
  }

  /// Appends a picture (PICF + OfficeArt FBSE + BLIP) to the `Data` stream
  /// and returns its offset for `sprmCPicLocation`.
  ///
  /// [blipType] is the OfficeArt record type: 0xF01E PNG, 0xF01D JPEG,
  /// 0xF01F DIB, 0xF01A EMF.
  int addPicture(
    Uint8List payload, {
    double widthPt = 72,
    double heightPt = 36,
    int blipType = 0xF01E,
  }) {
    final at = _data.length;
    final inst = switch (blipType) {
      0xF01E => 0x6E0,
      0xF01D => 0x46A,
      0xF01F => 0x7A8,
      _ => 0x3D4,
    };
    final blipBody = <int>[
      ...List<int>.filled(16, 0xAB), // rgbUid1
      if (blipType != 0xF01A) 0xFF, // tag
      ...payload,
    ];
    final blip = [
      ...u16le((inst << 4) | 0),
      ...u16le(blipType),
      ...u32le(blipBody.length),
      ...blipBody,
    ];
    final fbse = <int>[
      6, 6, // btWin32, btMacOS
      ...List<int>.filled(16, 0xCD),
      ...u16le(0xFF),
      ...u32le(blip.length),
      ...u32le(1),
      ...u32le(0),
      0, 0, 0, 0, // unused1, cbName, unused2, unused3
      ...blip,
    ];
    final fbseRec = [
      ...u16le(0x0002 | 0),
      ...u16le(0xF007),
      ...u32le(fbse.length),
      ...fbse,
    ];
    // A (skipped) SpContainer in front, like Word writes.
    final sp = [
      ...u16le(0x000F),
      ...u16le(0xF004),
      ...u32le(8),
      ...List<int>.filled(8, 0),
    ];
    final art = [...sp, ...fbseRec];
    final lcb = 68 + art.length;
    final picf = Uint8List(68);
    final d = ByteData.sublistView(picf);
    d.setUint32(0, lcb, Endian.little);
    d.setUint16(4, 68, Endian.little);
    d.setUint16(6, 0x64, Endian.little); // mm
    d.setInt16(28, (widthPt * 20).round(), Endian.little); // dxaGoal
    d.setInt16(30, (heightPt * 20).round(), Endian.little); // dyaGoal
    d.setUint16(32, 1000, Endian.little); // mx
    d.setUint16(34, 1000, Endian.little); // my
    _data.add(picf);
    _data.add(art);
    return at;
  }

  // --- build ---------------------------------------------------------------------

  /// The `WordDocument`, table and `Data` streams.
  ({Uint8List word, Uint8List table, Uint8List data}) buildStreams() {
    // 1. Stories -> one text with global CPs.
    final footnoteStory = Story();
    final refStory = <(int, bool)>[];
    final footnoteStarts = <int>[];
    for (final n in _notes) {
      footnoteStarts.add(footnoteStory.cp);
      footnoteStory.run(n.auto ? '\x02' : '*', chpx: n.auto ? fSpec() : null);
      footnoteStory.para(n.text);
      refStory.add((n.refCp, n.auto));
    }
    final endnoteStory = Story();
    final endnoteStarts = <int>[];
    for (final n in _endnotes) {
      endnoteStarts.add(endnoteStory.cp);
      endnoteStory.run('\x02', chpx: fSpec());
      endnoteStory.para(n.text);
    }
    // Headers: six separator stories, then six per section.
    final sectionCount = _sections.length + 1;
    final headerStory = Story();
    final headerCps = <int>[0];
    for (var i = 0; i < 6; i++) {
      headerCps.add(headerStory.cp);
    }
    for (var s = 0; s < sectionCount; s++) {
      for (final kind in HeaderKind.values) {
        final src = _headers[s]?[kind];
        if (src != null) {
          final base = headerStory.cp;
          headerStory.units.addAll(src.units);
          for (final r in src._charRuns) {
            headerStory._charRuns.add(
              _CharRun(base + r.start, base + r.end, r.chpx),
            );
          }
          for (final r in src._paraRuns) {
            headerStory._paraRuns.add(
              _ParaRun(base + r.start, base + r.end, r.istd, r.papx),
            );
          }
        }
        headerCps.add(headerStory.cp);
      }
    }
    final ccpText = main.cp;
    final ccpFtn = footnoteStory.cp;
    final ccpHdd = headerStory.cp;
    final ccpEdn = endnoteStory.cp;
    // Order: main, footnotes, headers, annotations (none), endnotes.
    final text = <int>[
      ...main.units,
      ...footnoteStory.units,
      ...headerStory.units,
      ...endnoteStory.units,
    ];
    final charRuns = <_CharRun>[...main._charRuns];
    final paraRuns = <_ParaRun>[...main._paraRuns];
    void append(Story s, int base) {
      for (final r in s._charRuns) {
        charRuns.add(_CharRun(base + r.start, base + r.end, r.chpx));
      }
      for (final r in s._paraRuns) {
        paraRuns.add(_ParaRun(base + r.start, base + r.end, r.istd, r.papx));
      }
    }

    append(footnoteStory, ccpText);
    append(headerStory, ccpText + ccpFtn);
    append(endnoteStory, ccpText + ccpFtn + ccpHdd);

    // 2. Pieces and the text area of the WordDocument stream.
    final total = text.length;
    final step = pieceChars ?? (total == 0 ? 1 : total);
    final bounds = <int>[0];
    for (var c = step; c < total; c += step) {
      bounds.add(c);
    }
    bounds.add(total);
    final pieceList = <_WPiece>[];
    for (var i = 0; i + 1 < bounds.length; i++) {
      final a = bounds[i], b = bounds[i + 1];
      if (a == b) continue;
      final slice = text.sublist(a, b);
      final bytes8 = forceUnicode ? null : _encode8(slice);
      pieceList.add(_WPiece(a, b, bytes8 != null, bytes8 ?? utf16le2(slice)));
    }
    const textStart = 0x800;
    final order = reversePieces ? pieceList.reversed.toList() : pieceList;
    final wordBody = BytesBuilder();
    var off = textStart;
    for (final p in order) {
      p.fcByte = off;
      wordBody.add(p.data);
      off += p.data.length;
    }
    final textEnd = off;

    // 3. FKPs.
    final fkpStart = (textEnd + 511) ~/ 512 * 512;
    final pages = BytesBuilder();
    var pageNo = fkpStart ~/ 512;

    List<_FcRun> chpxRuns() {
      final out = <_FcRun>[];
      final sorted = [...charRuns]..sort((a, b) => a.start.compareTo(b.start));
      for (final p in [
        ...pieceList,
      ]..sort((a, b) => a.fcByte.compareTo(b.fcByte))) {
        final bpc = p.compressed ? 1 : 2;
        var cp = p.start;
        void seg(int a, int b, List<int>? props) {
          if (b <= a) return;
          out.add(
            _FcRun(
              p.fcByte + (a - p.start) * bpc,
              p.fcByte + (b - p.start) * bpc,
              props,
            ),
          );
        }

        for (final r in sorted) {
          if (r.end <= p.start || r.start >= p.end) continue;
          final a = r.start < p.start ? p.start : r.start;
          final b = r.end > p.end ? p.end : r.end;
          seg(cp, a, null);
          seg(a, b, r.chpx);
          cp = b;
        }
        seg(cp, p.end, null);
      }
      return out;
    }

    List<_FcRun> papxRuns() {
      final out = <_FcRun>[];
      final sorted = [...paraRuns]..sort((a, b) => a.start.compareTo(b.start));
      for (final p in [
        ...pieceList,
      ]..sort((a, b) => a.fcByte.compareTo(b.fcByte))) {
        final bpc = p.compressed ? 1 : 2;
        for (final r in sorted) {
          if (r.end <= p.start || r.start >= p.end) continue;
          final a = r.start < p.start ? p.start : r.start;
          final b = r.end > p.end ? p.end : r.end;
          out.add(
            _FcRun(
              p.fcByte + (a - p.start) * bpc,
              p.fcByte + (b - p.start) * bpc,
              r.papx,
              istd: r.istd,
            ),
          );
        }
      }
      return out;
    }

    final chpxPlc = <int>[];
    final chpxPns = <int>[];
    for (final page in _packFkp(chpxRuns(), papx: false)) {
      chpxPlc.add(page.firstFc);
      chpxPns.add(pageNo++);
      pages.add(page.bytes);
    }
    final chpxLast = chpxRuns().isEmpty ? textEnd : chpxRuns().last.end;
    final papxPlc = <int>[];
    final papxPns = <int>[];
    for (final page in _packFkp(papxRuns(), papx: true)) {
      papxPlc.add(page.firstFc);
      papxPns.add(pageNo++);
      pages.add(page.bytes);
    }
    final papxLast = papxRuns().isEmpty ? textEnd : papxRuns().last.end;

    // 4. Section properties (Sepx) after the FKP pages.
    var wordTail = fkpStart + pages.length;
    final sepxBytes = BytesBuilder();
    final sedFc = <int>[];
    final allSections = [..._sections, _SectionSpec(ccpText, lastSectionSprms)];
    for (final s in allSections) {
      if (s.sprms.isEmpty) {
        sedFc.add(0xFFFFFFFF);
      } else {
        sedFc.add(wordTail + sepxBytes.length);
        sepxBytes.add(u16le(s.sprms.length));
        sepxBytes.add(s.sprms);
      }
    }

    // 5. The table stream.
    final t = BytesBuilder();
    int mark() => t.length;

    // STSH
    final stshFc = mark();
    final stsh = _stsh();
    t.add(stsh);
    final ffnFc = mark();
    final ffn = _sttbfFfn();
    t.add(ffn);

    // PlcfSed
    final sedFcPos = mark();
    final sedPlc = <int>[0];
    for (final s in allSections) {
      sedPlc.add(s.endCp);
    }
    for (final c in sedPlc) {
      t.add(u32le(c));
    }
    for (var i = 0; i < allSections.length; i++) {
      t.add([
        ...u16le(0),
        ...u32le(sedFc[i]),
        ...u16le(0),
        ...u32le(0xFFFFFFFF),
      ]);
    }
    final sedLen = t.length - sedFcPos;

    // PlcfBteChpx / PlcfBtePapx
    final chpxFcPos = mark();
    for (final fc in chpxPlc) {
      t.add(u32le(fc));
    }
    t.add(u32le(chpxLast));
    for (final pn in chpxPns) {
      t.add(u32le(pn));
    }
    final chpxLen = t.length - chpxFcPos;
    final papxFcPos = mark();
    for (final fc in papxPlc) {
      t.add(u32le(fc));
    }
    t.add(u32le(papxLast));
    for (final pn in papxPns) {
      t.add(u32le(pn));
    }
    final papxLen = t.length - papxFcPos;

    // PlcfHdd
    var hddPos = 0, hddLen = 0;
    if (ccpHdd > 0 || _headers.isNotEmpty) {
      hddPos = mark();
      for (final c in headerCps) {
        t.add(u32le(c));
      }
      t.add(u32le(ccpHdd)); // extra terminating CP
      hddLen = t.length - hddPos;
    }

    // Footnotes
    var fndRefPos = 0, fndRefLen = 0, fndTxtPos = 0, fndTxtLen = 0;
    if (_notes.isNotEmpty) {
      fndRefPos = mark();
      for (final r in refStory) {
        t.add(u32le(r.$1));
      }
      t.add(u32le(ccpText + 1));
      for (final r in refStory) {
        t.add(u16le(r.$2 ? 1 : 0));
      }
      fndRefLen = t.length - fndRefPos;
      fndTxtPos = mark();
      for (final c in footnoteStarts) {
        t.add(u32le(c));
      }
      t.add(u32le(ccpFtn));
      t.add(u32le(ccpFtn + 1));
      fndTxtLen = t.length - fndTxtPos;
    }
    var endRefPos = 0, endRefLen = 0, endTxtPos = 0, endTxtLen = 0;
    if (_endnotes.isNotEmpty) {
      endRefPos = mark();
      for (final n in _endnotes) {
        t.add(u32le(n.refCp));
      }
      t.add(u32le(ccpText + 1));
      for (var i = 0; i < _endnotes.length; i++) {
        t.add(u16le(1));
      }
      endRefLen = t.length - endRefPos;
      endTxtPos = mark();
      for (final c in endnoteStarts) {
        t.add(u32le(c));
      }
      t.add(u32le(ccpEdn));
      t.add(u32le(ccpEdn + 1));
      endTxtLen = t.length - endTxtPos;
    }

    // Bookmarks
    var bkmkPos = 0,
        bkmkLen = 0,
        bkfPos = 0,
        bkfLen = 0,
        bklPos = 0,
        bklLen = 0;
    if (_bookmarks.isNotEmpty) {
      bkmkPos = mark();
      t.add([...u16le(0xFFFF), ...u16le(_bookmarks.length), ...u16le(0)]);
      for (final b in _bookmarks) {
        t.add(u16le(b.name.length));
        t.add(utf16le(b.name));
      }
      bkmkLen = t.length - bkmkPos;
      // PlcfBkf: starts sorted; ibkl indexes the sorted end list.
      final ends = [for (final b in _bookmarks) b.end]..sort();
      bkfPos = mark();
      for (final b in _bookmarks) {
        t.add(u32le(b.start));
      }
      t.add(u32le(ccpText));
      for (final b in _bookmarks) {
        t.add([...u16le(ends.indexOf(b.end)), ...u16le(0)]);
      }
      bkfLen = t.length - bkfPos;
      bklPos = mark();
      for (final e in ends) {
        t.add(u32le(e));
      }
      t.add(u32le(ccpText));
      for (var i = 0; i < ends.length; i++) {
        t.add([...u16le(i), ...u16le(0)]);
      }
      bklLen = t.length - bklPos;
    }

    // Lists
    var lstPos = 0, lstLen = 0, lfoPos = 0, lfoLen = 0;
    if (_lists.isNotEmpty) {
      lstPos = mark();
      t.add(u16le(_lists.length));
      for (final l in _lists) {
        t.add([
          ...u32le(l.lsid),
          ...u32le(0x1234),
          ...List<int>.filled(18, 0xFF),
          l.simple ? 1 : 0,
          0,
        ]);
      }
      for (final l in _lists) {
        final n = l.simple ? 1 : 9;
        for (var i = 0; i < n; i++) {
          t.add(_lvl(i < l.levels.length ? l.levels[i] : l.levels.last));
        }
      }
      lstLen = t.length - lstPos;
      lfoPos = mark();
      t.add(u32le(_overrides.length));
      for (final o in _overrides) {
        t.add([
          ...u32le(o.lsid),
          ...u32le(0),
          ...u32le(0),
          {...o.startAt.keys, ...o.replace.keys}.length,
          0,
          0,
          0,
        ]);
      }
      for (final o in _overrides) {
        t.add(u32le(0xFFFFFFFF));
        final lvls = {...o.startAt.keys, ...o.replace.keys}.toList()..sort();
        for (final l in lvls) {
          final repl = o.replace[l];
          final hasStart = o.startAt.containsKey(l);
          var flags = l & 0xF;
          if (hasStart) flags |= 0x10;
          if (repl != null) flags |= 0x20;
          t.add(u32le(o.startAt[l] ?? repl?.start ?? 1));
          t.add(u32le(flags));
          if (repl != null) t.add(_lvl(repl));
        }
      }
      lfoLen = t.length - lfoPos;
    }

    // CLX
    final clxPos = mark();
    final prcs = <List<int>>[];
    for (var i = 0; i < pieceProps.length; i++) {
      final g = pieceProps[i];
      if (g != null) prcs.add(g);
    }
    for (final g in prcs) {
      t.add([0x01, ...u16le(g.length), ...g]);
    }
    final pcd = BytesBuilder();
    for (final p in pieceList) {
      pcd.add(u32le(p.start));
    }
    pcd.add(u32le(total));
    var prcIndex = 0;
    for (var i = 0; i < pieceList.length; i++) {
      final p = pieceList[i];
      final hasProps = i < pieceProps.length && pieceProps[i] != null;
      final prm = hasProps ? ((prcIndex++ << 1) | 1) : 0;
      final fcRaw = p.compressed ? (p.fcByte * 2) | 0x40000000 : p.fcByte;
      pcd.add([...u16le(0), ...u32le(fcRaw), ...u16le(prm)]);
    }
    t.add([0x02, ...u32le(pcd.length), ...pcd.toBytes()]);
    final clxLen = t.length - clxPos;

    // 6. FIB.
    final fib = BytesBuilder();
    final flags =
        (table1 ? 0x0200 : 0) |
        (pieceChars != null || reversePieces ? 0x0004 : 0) |
        extraFlags;
    fib.add([
      ...u16le(0xA5EC),
      ...u16le(nFib),
      ...u16le(0),
      ...u16le(0x0409),
      ...u16le(0),
      ...u16le(flags),
      ...u16le(0x00BF),
      ...u32le(0),
      0,
      0,
      ...u16le(0),
      ...u16le(0),
      ...u32le(textStart),
      ...u32le(textEnd),
    ]);
    fib.add(u16le(14));
    fib.add(List<int>.filled(28, 0));
    fib.add(u16le(22));
    final lw = List<int>.filled(22, 0);
    lw[0] = textEnd;
    lw[3] = ccpText;
    lw[4] = ccpFtn;
    lw[5] = ccpHdd;
    lw[8] = ccpEdn;
    for (final v in lw) {
      fib.add(u32le(v));
    }
    fib.add(u16le(93));
    final pairs = List<(int, int)>.filled(93, (0, 0));
    pairs[1] = (stshFc, stsh.length);
    pairs[2] = (fndRefPos, fndRefLen);
    pairs[3] = (fndTxtPos, fndTxtLen);
    pairs[6] = (sedFcPos, sedLen);
    pairs[11] = (hddPos, hddLen);
    pairs[12] = (chpxFcPos, chpxLen);
    pairs[13] = (papxFcPos, papxLen);
    pairs[15] = (ffnFc, ffn.length);
    pairs[21] = (bkmkPos, bkmkLen);
    pairs[22] = (bkfPos, bkfLen);
    pairs[23] = (bklPos, bklLen);
    pairs[33] = (clxPos, clxLen);
    pairs[46] = (endRefPos, endRefLen);
    pairs[47] = (endTxtPos, endTxtLen);
    pairs[73] = (lstPos, lstLen);
    pairs[74] = (lfoPos, lfoLen);
    for (final p in pairs) {
      fib.add(u32le(p.$1));
      fib.add(u32le(p.$2));
    }
    final fibBytes = fib.toBytes();
    assert(fibBytes.length <= textStart);

    final word = BytesBuilder();
    word.add(fibBytes);
    word.add(Uint8List(textStart - fibBytes.length));
    word.add(wordBody.toBytes());
    word.add(Uint8List(fkpStart - textEnd));
    word.add(pages.toBytes());
    word.add(sepxBytes.toBytes());
    return (word: word.toBytes(), table: t.toBytes(), data: _data.toBytes());
  }

  /// The complete compound file.
  Uint8List build() {
    final s = buildStreams();
    return buildCfbFile({
      'WordDocument': s.word,
      if (table1) '1Table': s.table else '0Table': s.table,
      if (!omitData && s.data.isNotEmpty) 'Data': s.data,
    });
  }

  // --- parts ---------------------------------------------------------------------

  Uint8List _stsh() {
    final b = BytesBuilder();
    // Stshi: cbStshi = 18
    final stshi = <int>[
      ...u16le(styles.length),
      ...u16le(10), // cbSTDBase
      ...u16le(1),
      ...u16le(styles.length),
      ...u16le(0),
      ...u16le(0),
      ...u16le(0), // ftcAsci (Times New Roman)
      ...u16le(0),
      ...u16le(0),
    ];
    b.add(u16le(stshi.length));
    b.add(stshi);
    for (var i = 0; i < styles.length; i++) {
      final s = styles[i];
      final std = BytesBuilder();
      std.add(u16le(i)); // sti
      std.add(u16le((s.stk & 0xF) | (s.basedOn << 4)));
      final cupx = s.stk == 1 ? 2 : 1;
      std.add(u16le(cupx | (0xFFF << 4)));
      std.add(u16le(0));
      std.add(u16le(0));
      std.add(u16le(s.name.length));
      std.add(utf16le(s.name));
      std.add(u16le(0));
      if (std.length.isOdd) std.addByte(0);
      void upx(List<int> bytes) {
        std.add(u16le(bytes.length));
        std.add(bytes);
        if (std.length.isOdd) std.addByte(0);
      }

      if (s.stk == 1) {
        upx([...u16le(i), ...s.papx]);
        upx(s.chpx);
      } else {
        upx(s.chpx);
      }
      b.add(u16le(std.length));
      b.add(std.toBytes());
    }
    return b.toBytes();
  }

  Uint8List _sttbfFfn() {
    final b = BytesBuilder();
    b.add(u16le(fonts.length));
    b.add(u16le(0));
    for (final name in fonts) {
      final entry = <int>[
        0x12, // prq/fTrueType/ff
        ...u16le(400),
        0,
        0,
        ...List<int>.filled(10, 0),
        ...List<int>.filled(24, 0),
        ...utf16le(name),
        0,
        0,
      ];
      b.addByte(entry.length);
      b.add(entry);
    }
    return b.toBytes();
  }

  List<int> _lvl(LevelSpec l) {
    // Template to xst: %n -> placeholder char (n-1) at a recorded position.
    final xst = <int>[];
    final positions = List<int>.filled(9, 0);
    var k = 0;
    final t = l.text;
    var i = 0;
    while (i < t.length) {
      if (t[i] == '%' &&
          i + 1 < t.length &&
          RegExp(r'[1-9]').hasMatch(t[i + 1])) {
        if (k < 9) positions[k++] = xst.length + 1;
        xst.add(int.parse(t[i + 1]) - 1);
        i += 2;
      } else {
        xst.add(t.codeUnitAt(i));
        i++;
      }
    }
    final papx = <int>[...indentLeft(l.left), ...indentFirst(-l.hanging)];
    final chpx = <int>[];
    return [
      ...u32le(l.start),
      l.nfc,
      0, // flags
      ...positions,
      0, // ixchFollow: tab
      ...u32le(0), // dxaIndentSav
      ...u32le(0),
      chpx.length,
      papx.length,
      0,
      0,
      ...papx,
      ...chpx,
      ...u16le(xst.length),
      for (final c in xst) ...u16le(c),
    ];
  }
}

class _WPiece {
  _WPiece(this.start, this.end, this.compressed, this.data);

  final int start;
  final int end;
  final bool compressed;
  final Uint8List data;
  int fcByte = 0;
}

class _FcRun {
  _FcRun(this.start, this.end, this.props, {this.istd = 0});

  final int start;
  final int end;
  final List<int>? props;
  final int istd;
}

class _Page {
  _Page(this.firstFc, this.bytes);

  final int firstFc;
  final Uint8List bytes;
}

const Map<int, int> _cp1252Reverse = {
  0x20AC: 0x80,
  0x201A: 0x82,
  0x0192: 0x83,
  0x201E: 0x84,
  0x2026: 0x85,
  0x2020: 0x86,
  0x2021: 0x87,
  0x02C6: 0x88,
  0x2030: 0x89,
  0x0160: 0x8A,
  0x2039: 0x8B,
  0x0152: 0x8C,
  0x017D: 0x8E,
  0x2018: 0x91,
  0x2019: 0x92,
  0x201C: 0x93,
  0x201D: 0x94,
  0x2022: 0x95,
  0x2013: 0x96,
  0x2014: 0x97,
  0x02DC: 0x98,
  0x2122: 0x99,
  0x0161: 0x9A,
  0x203A: 0x9B,
  0x0153: 0x9C,
  0x017E: 0x9E,
  0x0178: 0x9F,
};

Uint8List? _encode8(List<int> units) {
  final out = Uint8List(units.length);
  for (var i = 0; i < units.length; i++) {
    final c = units[i];
    if (c < 0x80 || (c >= 0xA0 && c <= 0xFF)) {
      out[i] = c;
    } else if (_cp1252Reverse.containsKey(c)) {
      out[i] = _cp1252Reverse[c]!;
    } else {
      return null;
    }
  }
  return out;
}

Uint8List utf16le2(List<int> units) {
  final out = Uint8List(units.length * 2);
  for (var i = 0; i < units.length; i++) {
    out[i * 2] = units[i] & 0xFF;
    out[i * 2 + 1] = units[i] >> 8;
  }
  return out;
}

/// Packs [runs] into FKP pages (CHPX or PAPX).
List<_Page> _packFkp(List<_FcRun> runs, {required bool papx}) {
  final pages = <_Page>[];
  var i = 0;
  while (i < runs.length) {
    final batch = <_FcRun>[];
    var dataSize = 0;
    int entrySize(_FcRun r) {
      final p = r.props;
      if (p == null || (p.isEmpty && !papx)) return 0;
      if (papx) {
        final len = 2 + p.length;
        return (len.isOdd ? 1 : 2) + len + 1; // + alignment slack
      }
      return 1 + p.length + 1;
    }

    while (i < runs.length) {
      final r = runs[i];
      final n = batch.length + 1;
      final header = 4 * (n + 1) + (papx ? 13 * n : n);
      final need = dataSize + entrySize(r);
      if (header + need > 510 || n > 100) break;
      batch.add(r);
      dataSize = need;
      i++;
    }
    if (batch.isEmpty) {
      // A single run that cannot fit: drop its properties.
      batch.add(_FcRun(runs[i].start, runs[i].end, null));
      i++;
    }
    final page = Uint8List(512);
    final d = ByteData.sublistView(page);
    final n = batch.length;
    page[511] = n;
    for (var k = 0; k < n; k++) {
      d.setUint32(k * 4, batch[k].start, Endian.little);
    }
    d.setUint32(n * 4, batch.last.end, Endian.little);
    var pos = 510;
    for (var k = 0; k < n; k++) {
      final r = batch[k];
      final p = r.props;
      var offByte = 0;
      if (p != null && !(p.isEmpty && !papx)) {
        final Uint8List entry;
        if (papx) {
          final len = 2 + p.length;
          entry = Uint8List.fromList(
            len.isOdd
                ? [(len + 1) ~/ 2, ...u16le(r.istd), ...p]
                : [0, len ~/ 2, ...u16le(r.istd), ...p],
          );
        } else {
          entry = Uint8List.fromList([p.length, ...p]);
        }
        pos -= entry.length;
        if (pos.isOdd) pos--;
        page.setRange(pos, pos + entry.length, entry);
        offByte = pos ~/ 2;
      }
      if (papx) {
        page[4 * (n + 1) + k * 13] = offByte;
      } else {
        page[4 * (n + 1) + k] = offByte;
      }
    }
    pages.add(_Page(batch.first.start, page));
  }
  return pages;
}
