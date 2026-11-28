import 'dart:typed_data';
import 'dart:ui' show Color, TextAlign;

import 'package:archive/archive.dart';

import '../../../../errors.dart';
import '../../container/cfb_reader.dart';
import '../../crypto/legacy_streams.dart';
import '../../fonts/font_families.dart';
import '../../limits.dart';
import '../../model/style.dart';
import '../../ooxml/docx/docx_model.dart';
import '../../ooxml/docx/docx_numbering.dart';
import '../../ooxml/docx/docx_styles.dart';
import '../../ooxml/theme/theme.dart';
import 'bookmarks.dart';
import 'fib.dart';
import 'fields.dart';
import 'fkp.dart';
import 'footnotes.dart';
import 'hdd.dart';
import 'lists.dart';
import 'pictures.dart';
import 'piece_table.dart';
import 'sections.dart';
import 'sprm.dart';
import 'stsh.dart';

/// What [DocReader] produces: the [DocxDocument] IR plus the picture bytes
/// the IR refers to and a few parsed structures the IR has no place for.
class DocReadResult {
  DocReadResult({
    required this.document,
    required this.images,
    required this.bookmarks,
    required this.sections,
    required this.warnings,
    this.unknownSprms = const {},
  });

  /// The document, ready for the DOCX paginator.
  final DocxDocument document;

  /// Picture files by the part path used in [DocImage.imagePath]
  /// (`word/media/image1.png`).
  final Map<String, Uint8List> images;

  /// All bookmarks (Word's hidden `_`-prefixed ones included).
  final List<Bookmark> bookmarks;

  /// Parsed sections, columns included (the IR does not paginate columns).
  final List<SectionInfo> sections;

  final List<String> warnings;

  /// Opcodes of property modifiers the reader skipped, with their counts
  /// (diagnostics: which formatting a file uses that is not rendered).
  final Map<int, int> unknownSprms;

  /// The pictures as a zip, laid out like an OOXML package so the existing
  /// image store reads them by [DocImage.imagePath]; null without pictures.
  /// Entries are stored (not deflated).
  Uint8List? imageZip() {
    if (images.isEmpty) return null;
    final archive = Archive();
    for (final e in images.entries) {
      archive.addFile(ArchiveFile.noCompress(e.key, e.value.length, e.value));
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }
}

/// Reads a legacy Word 97-2003 document ([MS-DOC]) into the [DocxDocument]
/// IR that the DOCX pipeline already paginates and paints.
///
/// ```dart
/// final result = DocReader().readFile(bytes); // a whole .doc file
/// final doc = result.document;                // paragraphs, tables, ...
/// ```
///
/// Supported: the piece table (8-bit and UTF-16 pieces, `Prc` modifiers),
/// character/paragraph/table/section `sprm`s, styles with inheritance, list
/// numbering, fields (results shown; `HYPERLINK` becomes a link; `PAGE` /
/// `NUMPAGES` stay live), headers and footers, footnotes and endnotes,
/// bookmarks and inline pictures (PNG, JPEG, DIB; EMF/WMF are placeholders).
///
/// Errors are typed: Word 6/95 is [UnsupportedFormatError], an RC4/CryptoAPI
/// encrypted file is decrypted with [password] ([PasswordRequiredError] /
/// [IncorrectPasswordError] otherwise; XOR obfuscation is
/// unsupported), damage is [CorruptDocumentError] and breaches of
/// [ResourceLimits] are [ResourceLimitError].
class DocReader {
  DocReader({this.limits = ResourceLimits.defaults, this.password});

  final ResourceLimits limits;

  /// The password for an encrypted document. Not stored beyond the read.
  final String? password;

  /// Reads a whole `.doc` file (a compound file with a `WordDocument` stream).
  DocReadResult readFile(Uint8List fileBytes) =>
      readCfb(CfbReader.parse(fileBytes, limits: limits));

  /// Reads an already parsed compound file.
  DocReadResult readCfb(CfbReader cfb) {
    try {
      final wd = cfb.find('WordDocument');
      if (wd == null || !wd.isStream) {
        throw const CorruptDocumentError('The file has no Word document.');
      }
      var word = cfb.read(wd, maxBytes: limits.maxUncompressedBytes);
      final fib = Fib.parse(word, allowEncrypted: true);
      final tbl = cfb.find(fib.tableStreamName);
      if (tbl == null || !tbl.isStream) {
        throw CorruptDocumentError(
          'The Word table stream (${fib.tableStreamName}) is missing.',
        );
      }
      var table = cfb.read(tbl, maxBytes: limits.maxUncompressedBytes);
      final dataEntry = cfb.find('Data');
      var data = dataEntry != null && dataEntry.isStream
          ? cfb.read(dataEntry, maxBytes: limits.maxUncompressedBytes)
          : Uint8List(0);
      var parsed = fib;
      if (fib.fEncrypted) {
        final plain = decryptDocStreams(
          word: word,
          table: table,
          data: data,
          password: password,
        );
        word = plain.word;
        table = plain.table;
        data = plain.data;
        parsed = Fib.parse(word);
      }
      return _DocBuilder(limits, parsed, word, table, data).build();
    } on OfficeError {
      rethrow;
    } catch (e, st) {
      throw CorruptDocumentError(
        'Damaged Word document.',
        cause: e,
        stackTrace: st,
      );
    }
  }
}

const int _cr = 0x0D, _cell = 0x07, _ff = 0x0C;

class _Seg {
  _Seg(this.a, this.b, this.pieceIdx, this.runIdx);

  final int a;
  final int b;
  final int pieceIdx;
  final int runIdx;
}

class _FieldState {
  final StringBuffer instr = StringBuffer();
  bool inResult = false;
  FieldInstruction? parsed;
  String? link;
  bool capture = false;
  final StringBuffer result = StringBuffer();
  ComputedRunStyle? captureStyle;
}

class _Row {
  _Row(this.cells, this.tap);

  final List<List<DocBodyBlock>> cells;
  final TableProps? tap;
}

class _TableAcc {
  final List<_Row> rows = [];
  List<List<DocBodyBlock>> cells = [];
  List<DocBodyBlock> current = [];

  void closeCell() {
    cells.add(current);
    current = [];
  }

  void closeRow(TableProps? tap) {
    if (current.isNotEmpty) closeCell();
    rows.add(_Row(cells, tap));
    cells = [];
  }

  bool get hasPending => cells.isNotEmpty || current.isNotEmpty;
}

class _DocBuilder {
  _DocBuilder(this.limits, this.fib, this.word, this.table, this.data);

  final ResourceLimits limits;
  final Fib fib;
  final Uint8List word;
  final Uint8List table;
  final Uint8List data;

  final List<String> warnings = [];
  final SprmStats stats = SprmStats();

  late final PieceTable pieces;
  late final FcRuns chpx;
  late final FcRuns papx;
  late StyleSheet styles;
  List<Bookmark> _bookmarks = const [];
  late FontTable fonts;
  late ListTables lists;
  late DocxNumbering numbering;
  late List<SectionInfo> sectionInfos;
  late HeaderStories headerStories;
  late FieldPlc fieldPlc;

  final Set<int> _sectionEnds = {};
  final Map<int, NoteRef> _noteByRef = {};
  final Map<int, String> _noteLabel = {};
  final Set<int> _endnoteCps = {};
  final Map<String, Uint8List> images = {};
  final Map<int, DocImage?> _pictureCache = {};
  final Map<String, CharProps> _charCache = {};
  final Map<String, ComputedRunStyle> _styleCache = {};
  int _cells = 0;
  int _floating = 0;

  // Per-story state.
  List<_FieldState> _stack = [];

  DocReadResult build() {
    pieces = PieceTable.parse(table, fib.pair(FibPair.clx), word);
    chpx = FcRuns.readChpx(
      word,
      table,
      fib.pair(FibPair.plcfBteChpx),
      warn: warnings.add,
    );
    papx = FcRuns.readPapx(
      word,
      table,
      fib.pair(FibPair.plcfBtePapx),
      warn: warnings.add,
    );
    try {
      styles = StyleSheet.parse(table, fib.pair(FibPair.stshf));
    } on CorruptDocumentError catch (e) {
      warnings.add('Style sheet ignored: ${e.message}');
      styles = StyleSheet(const [], 0);
    }
    fonts = FontTable.parse(table, fib.pair(FibPair.sttbfFfn));
    try {
      lists = ListTables.parse(
        table,
        fib.pair(FibPair.plfLst),
        fib.pair(FibPair.plfLfo),
      );
    } on RangeError {
      warnings.add('List tables ignored (damaged).');
      lists = const ListTables.empty();
    }
    numbering = lists.toNumbering();
    fieldPlc = FieldPlc.parse(table, fib.pair(FibPair.plcfFldMom));

    final mainEnd = fib.ccpText < pieces.length ? fib.ccpText : pieces.length;
    if (fib.ccpText > pieces.length) {
      warnings.add('The text is shorter than the header says.');
    }
    sectionInfos = parseSections(
      word,
      table,
      fib.pair(FibPair.plcfSed),
      totalCp: mainEnd,
      stats: stats,
    );
    for (var i = 0; i < sectionInfos.length - 1; i++) {
      _sectionEnds.add(sectionInfos[i].endCp);
    }
    headerStories = HeaderStories.parse(
      table,
      fib.pair(FibPair.plcfHdd),
      headerStart: fib.headerStart,
      ccpHdd: fib.ccpHdd,
      sectionCount: sectionInfos.length,
    );
    final footnoteRefs = parseNotes(
      table,
      fib.pair(FibPair.plcffndRef),
      fib.pair(FibPair.plcffndTxt),
      storyStart: fib.footnoteStart,
      storyLength: fib.ccpFtn,
    );
    final endnoteRefs = parseNotes(
      table,
      fib.pair(FibPair.plcfendRef),
      fib.pair(FibPair.plcfendTxt),
      storyStart: fib.endnoteStart,
      storyLength: fib.ccpEdn,
    );
    var n = 0;
    for (final r in footnoteRefs) {
      _noteByRef[r.refCp] = r;
      if (r.auto) _noteLabel[r.refCp] = '${++n}';
    }
    var e = 0;
    for (final r in endnoteRefs) {
      _noteByRef[r.refCp] = r;
      _endnoteCps.add(r.refCp);
      if (r.auto) _noteLabel[r.refCp] = _roman(++e);
    }
    final bookmarks = parseBookmarks(
      table,
      fib.pair(FibPair.sttbfBkmk),
      fib.pair(FibPair.plcfBkf),
      fib.pair(FibPair.plcfBkl),
    );

    _bookmarks = bookmarks;

    // The body.
    final body = _blocks(0, mainEnd, main: true);
    _applyNumbering(body);

    // Sections, headers and footers.
    final headers = <String, DocHeaderFooter>{};
    final footers = <String, DocHeaderFooter>{};
    final sections = <DocSection>[];
    String? prevHdr, prevFtr, prevFirstHdr, prevFirstFtr;
    String? prevEvenHdr, prevEvenFtr;
    // Even/odd pages differ when any section has non-empty even stories.
    var evenAndOdd = false;
    for (final hs in headerStories.sections) {
      for (final r in [hs.evenHeader, hs.evenFooter]) {
        if (r != null && r.length > 1) evenAndOdd = true;
      }
    }
    for (var i = 0; i < sectionInfos.length; i++) {
      final props = sectionInfos[i].props;
      final hs = i < headerStories.sections.length
          ? headerStories.sections[i]
          : const SectionHeaders();
      String? story(
        CpRange? r,
        String key,
        Map<String, DocHeaderFooter> into,
        String? inherited,
      ) {
        if (r == null || r.isEmpty) return inherited;
        final end = r.end < pieces.length ? r.end : pieces.length;
        if (r.start >= end) return inherited;
        into[key] = DocHeaderFooter(blocks: _blocks(r.start, end, main: false));
        return key;
      }

      prevHdr = story(hs.defaultHeader, 'hdr$i', headers, prevHdr);
      prevFtr = story(hs.defaultFooter, 'ftr$i', footers, prevFtr);
      prevFirstHdr = story(hs.firstHeader, 'hdrFirst$i', headers, prevFirstHdr);
      prevFirstFtr = story(hs.firstFooter, 'ftrFirst$i', footers, prevFirstFtr);
      prevEvenHdr = story(hs.evenHeader, 'hdrEven$i', headers, prevEvenHdr);
      prevEvenFtr = story(hs.evenFooter, 'ftrEven$i', footers, prevEvenFtr);
      sections.add(
        _sectionIr(
          props,
          header: prevHdr,
          footer: prevFtr,
          firstHeader: props.titlePage ? prevFirstHdr : null,
          firstFooter: props.titlePage ? prevFirstFtr : null,
          evenHeader: evenAndOdd ? prevEvenHdr : null,
          evenFooter: evenAndOdd ? prevEvenFtr : null,
          evenAndOdd: evenAndOdd,
        ),
      );
    }
    // Section breaks in the body refer to the section that ends there.
    final fixedBody = _bindSectionBreaks(body, sections);

    // Footnotes and endnotes.
    final notes = <DocFootnote>[];
    final endNotes = <DocFootnote>[];
    for (final r in footnoteRefs) {
      final label = _noteLabel[r.refCp] ?? '*';
      final end = r.text.end < pieces.length ? r.text.end : pieces.length;
      if (r.text.start >= end) continue;
      notes.add(
        DocFootnote(id: label, blocks: _blocks(r.text.start, end, main: false)),
      );
    }
    for (final r in endnoteRefs) {
      final label = _noteLabel[r.refCp] ?? '*';
      final end = r.text.end < pieces.length ? r.text.end : pieces.length;
      if (r.text.start >= end) continue;
      endNotes.add(
        DocFootnote(id: label, blocks: _blocks(r.text.start, end, main: false)),
      );
    }

    if (_floating > 0) {
      warnings.add(
        '$_floating floating shape(s)/text box(es) are not shown (P9).',
      );
    }
    if (stats.unknown.isNotEmpty || styles.stats.unknown.isNotEmpty) {
      final count =
          stats.unknown.values.fold<int>(0, (a, b) => a + b) +
          styles.stats.unknown.values.fold<int>(0, (a, b) => a + b);
      warnings.add('$count property modifier(s) were not decoded.');
    }

    final doc = DocxDocument(
      body: fixedBody,
      sections: sections,
      styles: DocxStyleSheet.empty(OfficeTheme.defaults),
      numbering: numbering,
      theme: OfficeTheme.defaults,
      headers: headers,
      footers: footers,
      footnotes: notes,
      endnotes: endNotes,
      warnings: List.unmodifiable(warnings),
    );
    return DocReadResult(
      document: doc,
      images: images,
      bookmarks: bookmarks,
      sections: sectionInfos,
      warnings: List.unmodifiable(warnings),
      unknownSprms: {
        for (final e in [
          ...stats.unknown.entries,
          ...styles.stats.unknown.entries,
        ])
          e.key:
              (stats.unknown[e.key] ?? 0) + (styles.stats.unknown[e.key] ?? 0),
      },
    );
  }

  // --- sections -----------------------------------------------------------------

  DocSection _sectionIr(
    SectionProps p, {
    String? header,
    String? footer,
    String? firstHeader,
    String? firstFooter,
    String? evenHeader,
    String? evenFooter,
    bool evenAndOdd = false,
  }) {
    var w = p.xaPage / 20.0, h = p.yaPage / 20.0;
    if (w <= 0 || h <= 0 || w > 5000 || h > 5000) {
      w = 612;
      h = 792;
    }
    if (p.orientation == 2 && w < h) {
      final t = w;
      w = h;
      h = t;
    }
    final left = (p.dxaLeft + p.dzaGutter) / 20.0;
    final right = p.dxaRight / 20.0;
    final top = p.dyaTop.abs() / 20.0;
    final bottom = p.dyaBottom.abs() / 20.0;
    // Margins that leave no room for text fall back to one inch.
    final ok = left + right < w - 36 && top + bottom < h - 36;
    return DocSection.withMargins(
      pageWidthPt: w,
      pageHeightPt: h,
      contentLeftPt: ok ? left : 72,
      contentTopPt: ok ? top : 72,
      contentRightPt: ok ? right : 72,
      contentBottomPt: ok ? bottom : 72,
      headerDistancePt: p.dyaHdrTop / 20.0,
      footerDistancePt: p.dyaHdrBottom / 20.0,
      headerRelId: header,
      footerRelId: footer,
      firstHeaderRelId: firstHeader,
      firstFooterRelId: firstFooter,
      evenHeaderRelId: evenHeader,
      evenFooterRelId: evenFooter,
      titlePage: p.titlePage,
      evenAndOdd: evenAndOdd,
      breakType: switch (p.bkc) {
        0 => DocSectionType.continuous,
        3 => DocSectionType.evenPage,
        4 => DocSectionType.oddPage,
        _ => DocSectionType.nextPage,
      },
      columns: p.columns > 1
          ? DocColumns(count: p.columns, spacingPt: p.columnSpace / 20.0)
          : const DocColumns(),
    );
  }

  /// Placeholders were created before the sections existed; give each
  /// [DocSectionBreak] the section that ends at it.
  List<DocBodyBlock> _bindSectionBreaks(
    List<DocBodyBlock> body,
    List<DocSection> sections,
  ) {
    var i = 0;
    return [
      for (final b in body)
        if (b is DocSectionBreak)
          DocSectionBreak(
            sections[i < sections.length ? i++ : sections.length - 1],
          )
        else
          b,
    ];
  }

  // --- story -> blocks -----------------------------------------------------------

  List<DocBodyBlock> _blocks(int start, int end, {required bool main}) {
    _stack = [];
    final blocks = <DocBodyBlock>[];
    _TableAcc? table;

    void flushTable() {
      final t = table;
      if (t == null) return;
      if (t.hasPending) t.closeRow(null);
      final built = _buildTable(t.rows);
      if (built != null) blocks.add(built);
      table = null;
    }

    var cp = start;
    while (cp < end) {
      var p = cp;
      while (p < end) {
        final c = pieces.text[p];
        if (c == _cr || c == _cell) break;
        if (c == _ff && main && _sectionEnds.contains(p + 1)) break;
        p++;
      }
      final paraEnd = p < end ? p + 1 : end;
      final term = paraEnd - 1;
      final (:pap, :istd) = _paraAt(term);
      final depth = pap.itap ?? (pap.inTable == true ? 1 : 0);
      final isCellMark = pieces.text[term] == _cell;
      final sectionEnd = main && _sectionEnds.contains(paraEnd);
      final terminated = p < end;
      final contentEnd = terminated ? term : paraEnd;

      if (depth <= 0) {
        flushTable();
        final para = _paragraph(cp, contentEnd, term, pap, istd);
        final emptySectionMark =
            sectionEnd && para.runs.every((r) => !r.hasContent);
        if (!emptySectionMark) blocks.add(para);
        if (sectionEnd) blocks.add(_placeholderBreak);
      } else if (depth == 1) {
        final t = table ??= _TableAcc();
        if (pap.ttp == true) {
          t.closeRow(pap.tap);
        } else {
          t.current.add(_paragraph(cp, contentEnd, term, pap, istd));
          if (isCellMark) t.closeCell();
        }
      } else {
        final t = table ??= _TableAcc();
        if (pap.innerTtp != true) {
          t.current.add(_paragraph(cp, contentEnd, term, pap, istd));
        }
      }
      cp = paraEnd;
    }
    flushTable();
    return blocks;
  }

  static const DocSectionBreak _placeholderBreak = DocSectionBreak(
    DocSection.withMargins(
      pageWidthPt: 612,
      pageHeightPt: 792,
      contentLeftPt: 72,
      contentTopPt: 72,
      contentRightPt: 72,
      contentBottomPt: 72,
    ),
  );

  // --- properties ----------------------------------------------------------------

  ({ParaProps pap, int istd}) _paraAt(int cp) {
    final fc = pieces.fcOf(cp);
    var istd = 0;
    var from = 0, to = 0;
    Uint8List? grp;
    if (fc != null) {
      final i = papx.indexOf(fc);
      if (i >= 0) {
        istd = papx.istdOf(i);
        grp = word;
        from = papx.grpStart(i);
        to = papx.grpEnd(i);
      }
    }
    final pap = styles.resolve(istd).pap.copy();
    final direct = ParaProps();
    if (grp != null) {
      applyParaGrpprl(direct, grp, start: from, end: to, stats: stats);
      final huge = direct.hugeFc;
      if (huge != null && huge + 2 <= data.length) {
        final cb = data[huge] | (data[huge + 1] << 8);
        if (huge + 2 + cb <= data.length) {
          grp = data;
          from = huge + 2;
          to = huge + 2 + cb;
          final replaced = ParaProps();
          applyParaGrpprl(replaced, grp, start: from, end: to, stats: stats);
          direct
            ..ilfo = replaced.ilfo ?? direct.ilfo
            ..ilvl = replaced.ilvl ?? direct.ilvl;
        }
      }
    }
    final ilfo = direct.ilfo ?? pap.ilfo;
    final ilvl = direct.ilvl ?? pap.ilvl ?? 0;
    if (ilfo != null && ilfo > 0) {
      final level = lists.levelFor(ilfo, ilvl);
      if (level != null) applyParaGrpprl(pap, level.papx, stats: stats);
    }
    if (grp != null) {
      applyParaGrpprl(pap, grp, start: from, end: to, stats: stats);
    }
    final pi = pieces.pieceIndexOf(cp);
    if (pi >= 0) {
      final prm = pieces.prmGrpprl(pieces.pieces[pi]);
      if (prm != null) applyParaGrpprl(pap, prm, stats: stats);
    }
    return (pap: pap, istd: istd);
  }

  CharProps _charProps(int istd, _Seg seg) {
    final key = '$istd/${seg.runIdx}/${seg.pieceIdx}';
    final hit = _charCache[key];
    if (hit != null) return hit;
    final c = styles.resolve(istd).chp.copy();
    Uint8List? prm;
    if (seg.pieceIdx >= 0) prm = pieces.prmGrpprl(pieces.pieces[seg.pieceIdx]);
    // A character style named by the direct formatting applies first.
    int? charStyle;
    if (seg.runIdx >= 0) {
      for (final s in readSprms(
        word,
        chpx.grpStart(seg.runIdx),
        chpx.grpEnd(seg.runIdx),
      )) {
        if (s.opcode == Sp.cIstd) charStyle = s.u16;
      }
    }
    if (prm != null) {
      for (final s in readSprms(prm)) {
        if (s.opcode == Sp.cIstd) charStyle = s.u16;
      }
    }
    if (charStyle != null) c.overlay(styles.resolve(charStyle).chp);
    if (seg.runIdx >= 0) {
      applyCharGrpprl(
        c,
        word,
        start: chpx.grpStart(seg.runIdx),
        end: chpx.grpEnd(seg.runIdx),
        stats: stats,
      );
    }
    if (prm != null) applyCharGrpprl(c, prm, stats: stats);
    _charCache[key] = c;
    return c;
  }

  ComputedRunStyle _runStyle(CharProps c) {
    final key = c.key;
    final hit = _styleCache[key];
    if (hit != null) return hit;
    var size = (c.hps ?? 20) / 2.0;
    if (size < 1) size = 10;
    if (size > 400) size = 400;
    final color = c.color;
    final style = ComputedRunStyle(
      fontFamily: BundledFonts.resolve(fonts.nameOf(c.ftcAscii)),
      fontSizePt: size,
      bold: c.bold ?? false,
      italic: c.italic ?? false,
      underline: (c.ulKind ?? 0) != 0,
      strike: c.strike ?? false,
      doubleStrike: c.dstrike ?? false,
      smallCaps: c.smallCaps ?? false,
      vertAlign: switch (c.iss) {
        1 => VertAlign.superscript,
        2 => VertAlign.subscript,
        _ => VertAlign.baseline,
      },
      letterSpacingPt: (c.dxaSpace ?? 0) / 20.0,
      highlight: c.highlight == null || c.highlight == autoColor
          ? null
          : Color(0xFF000000 | c.highlight!),
      color: color == null || color == autoColor
          ? const Color(0xFF000000)
          : Color(0xFF000000 | color),
    );
    _styleCache[key] = style;
    return style;
  }

  /// Splits [a]..[b) at character-property run and piece boundaries.
  List<_Seg> _segments(int a, int b) {
    final out = <_Seg>[];
    var cp = a;
    while (cp < b) {
      final pi = pieces.pieceIndexOf(cp);
      if (pi < 0) {
        out.add(_Seg(cp, cp + 1, -1, -1));
        cp++;
        continue;
      }
      final piece = pieces.pieces[pi];
      final bpc = piece.bytesPerChar;
      final fc = piece.fcByte + (cp - piece.cpStart) * bpc;
      var endCp = b < piece.cpEnd ? b : piece.cpEnd;
      final ri = chpx.indexOf(fc);
      int? limitFc;
      if (ri >= 0) {
        limitFc = chpx.endOf(ri);
      } else {
        limitFc = chpx.nextStartAfter(fc);
      }
      if (limitFc != null) {
        final n = ((limitFc - fc) + bpc - 1) ~/ bpc;
        final cap = cp + (n < 1 ? 1 : n);
        if (cap < endCp) endCp = cap;
      }
      out.add(_Seg(cp, endCp, pi, ri));
      cp = endCp;
    }
    return out;
  }

  // --- paragraphs ----------------------------------------------------------------

  DocParagraph _paragraph(int a, int b, int term, ParaProps pap, int istd) {
    final runs = <DocRun>[];
    final pending = StringBuffer();
    ComputedRunStyle? pendingStyle;
    String? pendingLink;
    void flush() {
      if (pending.isEmpty) return;
      runs.add(
        DocRun(
          text: pending.toString(),
          style: pendingStyle ?? const ComputedRunStyle(),
          link: pendingLink,
        ),
      );
      pending.clear();
    }

    void addText(String t, ComputedRunStyle style, String? link) {
      if (pendingStyle != null &&
          (!identical(pendingStyle, style) || pendingLink != link)) {
        flush();
      }
      pendingStyle = style;
      pendingLink = link;
      pending.write(t);
    }

    void addRun(DocRun r) {
      flush();
      runs.add(r);
    }

    for (final seg in _segments(a, b)) {
      final c = _charProps(istd, seg);
      final style = _runStyle(c);
      final hidden = (c.vanish ?? false) || (c.fldVanish ?? false);
      final upper = (c.caps ?? false) || (c.smallCaps ?? false);
      for (var cp = seg.a; cp < seg.b; cp++) {
        final ch = pieces.text[cp];
        // Field structure first: it is not subject to hiding.
        if (ch == fieldBegin) {
          _stack.add(_FieldState());
          continue;
        }
        if (ch == fieldSeparator) {
          if (_stack.isNotEmpty && !_stack.last.inResult) {
            final f = _stack.last;
            f.inResult = true;
            f.parsed = FieldInstruction.parse(f.instr.toString());
            f.link = f.parsed!.hyperlink;
            f.capture = f.parsed!.isPageNumber;
            f.captureStyle = style;
          }
          continue;
        }
        if (ch == fieldEnd) {
          if (_stack.isNotEmpty) {
            final f = _stack.removeLast();
            f.parsed ??= FieldInstruction.parse(f.instr.toString());
            if (f.parsed!.isPageNumber) {
              addRun(
                DocRun(
                  style: f.captureStyle ?? style,
                  field: DocField(
                    instruction: f.instr.toString().trim(),
                    fallback: f.result.toString(),
                  ),
                  link: _currentLink(),
                ),
              );
            }
          }
          continue;
        }
        // Text of a field instruction.
        final code = _innermostCode();
        if (code != null) {
          code.instr.writeCharCode(ch);
          continue;
        }
        final cap = _capturing();
        if (cap != null) {
          if (ch >= 0x20) cap.result.writeCharCode(ch);
          continue;
        }
        if (hidden) continue;
        final link = _currentLink();
        switch (ch) {
          case 0x01:
            if (c.fSpec == true && c.picLoc != null) {
              final img = _picture(c);
              if (img != null) addRun(DocRun(style: style, image: img));
            }
          case 0x02:
            final ref = _noteByRef[cp];
            if (ref != null) {
              final label = _noteLabel[cp];
              if (label != null) {
                // The paginator numbers the mark and places the note.
                final isEnd = _endnoteCps.contains(cp);
                addRun(
                  DocRun(
                    text: label,
                    style: _superscript(c),
                    link: link,
                    footnoteId: isEnd ? null : label,
                    endnoteId: isEnd ? label : null,
                  ),
                );
              }
            }
          case 0x08:
            if (c.fSpec == true) _floating++;
          case 0x09:
            addRun(DocRun(style: style, tab: true));
          case 0x0B:
            addRun(DocRun(style: style, brKind: DocBreakKind.line));
          case _ff:
            addRun(DocRun(style: style, brKind: DocBreakKind.page));
          case 0x0E:
            addRun(DocRun(style: style, brKind: DocBreakKind.column));
          case 0x1E:
            addText('-', style, link);
          case 0x28 when c.symChar != null:
            final sc = c.symChar! & 0xFF;
            addText(
              sc == 0xB7 || sc == 0xA7 || sc == 0xD8
                  ? '•'
                  : String.fromCharCode(sc),
              style,
              link,
            );
          default:
            if (ch < 0x20 ||
                ch == 0xFFFC ||
                ch == 0xFFFE ||
                ch == 0xFFFF ||
                ch == 0x7F) {
              break;
            }
            final ref = _noteByRef[cp];
            if (ref != null && !ref.auto) {
              addText(String.fromCharCode(ch), _superscript(c), link);
            } else if (upper) {
              addText(String.fromCharCode(ch).toUpperCase(), style, link);
            } else {
              addText(String.fromCharCode(ch), style, link);
            }
        }
      }
    }
    flush();

    // The paragraph mark's formatting sizes an empty paragraph.
    if (runs.every((r) => !r.hasContent)) {
      final ti = pieces.pieceIndexOf(term);
      CharProps mark;
      if (ti >= 0) {
        final fc = pieces.fcOf(term)!;
        mark = _charProps(istd, _Seg(term, term + 1, ti, chpx.indexOf(fc)));
      } else {
        mark = styles.resolve(istd).chp;
      }
      runs.insert(0, DocRun(style: _runStyle(mark)));
    }

    final ilfo = pap.ilfo;
    var outline = pap.outlineLevel;
    if (outline != null && (outline < 0 || outline > 8)) outline = null;
    outline ??= headingLevelFromStyleName(styles[istd]?.name);
    List<String> marks = const [];
    if (_bookmarks.isNotEmpty) {
      marks = [
        for (final bm in _bookmarks)
          if (bm.startCp >= a && bm.startCp <= term) bm.name,
      ];
    }
    return DocParagraph(
      outlineLevel: outline,
      bookmarks: marks,
      runs: runs,
      pStyleId: styles[istd]?.styleId,
      paraStyle: _paraStyle(pap),
      numId: ilfo != null && ilfo > 0 ? ilfo : null,
      ilvl: ilfo != null && ilfo > 0 ? (pap.ilvl ?? 0) : null,
      pageBreakBefore: pap.pageBreakBefore ?? false,
    );
  }

  _FieldState? _innermostCode() {
    for (var i = _stack.length - 1; i >= 0; i--) {
      if (!_stack[i].inResult) return _stack[i];
    }
    return null;
  }

  _FieldState? _capturing() {
    for (final f in _stack) {
      if (f.capture && f.inResult) return f;
    }
    return null;
  }

  String? _currentLink() {
    for (var i = _stack.length - 1; i >= 0; i--) {
      final l = _stack[i].link;
      if (l != null && _stack[i].inResult) return l;
    }
    return null;
  }

  ComputedRunStyle _superscript(CharProps c) {
    final s = c.copy()..iss = 1;
    return _runStyle(s);
  }

  ComputedParaStyle _paraStyle(ParaProps p) {
    final rtl = p.bidi ?? false;
    // In a right-to-left paragraph left/right mean start/end.
    final align = switch (p.jc) {
      1 => TextAlign.center,
      2 => rtl ? TextAlign.left : TextAlign.right,
      3 || 4 => TextAlign.justify,
      _ => rtl ? TextAlign.right : TextAlign.left,
    };
    final tabs = <TabStop>[
      for (final e in p.tabs.entries)
        if (e.value.$1 != 4)
          TabStop(
            e.key / 20.0,
            switch (e.value.$1) {
              1 => TabAlign.center,
              2 => TabAlign.right,
              3 => TabAlign.decimal,
              _ => TabAlign.left,
            },
            switch (e.value.$2) {
              1 || 5 => TabLeader.dot,
              2 => TabLeader.hyphen,
              3 || 4 => TabLeader.underscore,
              _ => TabLeader.none,
            },
          ),
    ]..sort((a, b) => a.posPt.compareTo(b.posPt));
    var multiple = 1.0;
    double? exact;
    final lv = p.lineVal;
    if (lv != null && lv != 0) {
      if (p.lineMult == true) {
        multiple = (lv.abs() / 240.0).clamp(0.2, 20.0);
      } else {
        exact = lv.abs() / 20.0;
      }
    }
    final bb = p.borderBottom;
    Color? bColor;
    var bWidth = 0.0;
    if (bb != null && !bb.isNone && bb.widthEighths > 0) {
      bColor = Color(0xFF000000 | (bb.rgb ?? 0));
      bWidth = (bb.widthEighths / 8.0).clamp(0.25, 6.0);
    }
    return ComputedParaStyle(
      alignment: align,
      lineSpacingMultiple: multiple,
      lineSpacingExactPt: exact,
      spaceBeforePt: (p.before ?? 0) / 20.0,
      spaceAfterPt: (p.after ?? 0) / 20.0,
      indentLeftPt: ((rtl ? p.right : p.left) ?? 0) / 20.0,
      indentRightPt: ((rtl ? p.left : p.right) ?? 0) / 20.0,
      indentFirstPt: (p.first ?? 0) / 20.0,
      borderBottomColor: bColor,
      borderBottomWidthPt: bWidth,
      borderBottomSpacePt: bColor == null ? 0 : 1,
      tabs: tabs,
      rtl: rtl,
    );
  }

  // --- pictures -----------------------------------------------------------------

  DocImage? _picture(CharProps c) {
    final loc = c.picLoc!;
    if (_pictureCache.containsKey(loc)) return _pictureCache[loc];
    DocImage? result;
    final pic = c.fData == true
        ? null
        : readPicture(data, loc, maxBytes: limits.maxUncompressedBytes);
    if (pic != null) {
      var w = pic.widthPt, h = pic.heightPt;
      if (w <= 0 || h <= 0) {
        w = 72;
        h = 54;
      }
      String? path;
      final bytes = pic.bytes;
      if (bytes != null) {
        path = 'word/media/image${images.length + 1}.${pic.extension}';
        images[path] = bytes;
      } else {
        warnings.add('A ${pic.kind} picture is shown as a placeholder.');
      }
      result = DocImage(
        placement: DocImagePlacement.inline,
        widthPt: w,
        heightPt: h,
        imagePath: path,
      );
    } else if (c.fOle2 == true) {
      result = const DocImage(
        placement: DocImagePlacement.inline,
        widthPt: 72,
        heightPt: 54,
      );
      warnings.add('An embedded object is shown as a placeholder.');
    }
    _pictureCache[loc] = result;
    return result;
  }

  // --- lists --------------------------------------------------------------------

  void _applyNumbering(List<DocBodyBlock> blocks) {
    // Per list, per level: the running counter, or null before the level
    // starts (its first paragraph takes the start value).
    final counters = <int, List<int?>>{};
    void walk(List<DocBodyBlock> list) {
      for (final block in list) {
        if (block is DocTable) {
          for (final row in block.rows) {
            for (final cell in row.cells) {
              walk(cell.blocks);
            }
          }
          continue;
        }
        if (block is! DocParagraph) continue;
        final numId = block.numId;
        if (numId == null) continue;
        final ilvl = (block.ilvl ?? 0).clamp(0, 8);
        final level = lists.levelFor(numId, ilvl);
        if (level == null) continue;
        final cs = counters.putIfAbsent(
          numId,
          () => List<int?>.filled(9, null),
        );
        final current = cs[ilvl];
        cs[ilvl] = current == null
            ? numbering.startFor(numId: numId, ilvl: ilvl)
            : current + 1;
        for (var i = ilvl + 1; i < cs.length; i++) {
          cs[i] = null;
        }
        final resolved = <int>[
          for (var i = 0; i < cs.length; i++)
            cs[i] ?? numbering.startFor(numId: numId, ilvl: i),
        ];
        final label = numbering.formatLabel(
          numId: numId,
          ilvl: ilvl,
          counters: resolved,
        );
        if (label != null && label.isNotEmpty) {
          block.isList = true;
          block.listLabel = label;
        }
      }
    }

    walk(blocks);
  }

  // --- tables -------------------------------------------------------------------

  DocTable? _buildTable(List<_Row> rows) {
    if (rows.isEmpty) return null;
    var cellCount = 0;
    for (final r in rows) {
      cellCount += r.cells.length;
    }
    _cells += cellCount;
    if (_cells > limits.maxTableCells) {
      throw limitBreach(
        'maxTableCells',
        _cells,
        limits.maxTableCells,
        'The document',
      );
    }

    // One grid from every row's cell boundaries.
    final all = <int>[];
    for (final r in rows) {
      final b = r.tap?.boundaries;
      if (b != null && b.length >= 2) all.addAll(b);
    }
    all.sort();
    final grid = <int>[];
    for (final v in all) {
      if (grid.isEmpty || v - grid.last > 3) grid.add(v);
    }
    int idxOf(int v) {
      var best = 0;
      var bestD = 1 << 30;
      for (var i = 0; i < grid.length; i++) {
        final d = (grid[i] - v).abs();
        if (d < bestD) {
          bestD = d;
          best = i;
        }
      }
      return best;
    }

    final widths = <double>[];
    if (grid.length >= 2) {
      for (var i = 0; i + 1 < grid.length; i++) {
        widths.add((grid[i + 1] - grid[i]) / 20.0);
      }
    }

    DocBorder? border(Brc? b) {
      if (b == null || b.type == 0 && b.widthEighths == 0) return null;
      if (b.isNone) {
        return const DocBorder(
          color: Color(0xFF000000),
          style: DocBorderStyle.none,
        );
      }
      return DocBorder(
        color: Color(0xFF000000 | (b.rgb ?? 0)),
        widthPt: (b.widthEighths / 8.0).clamp(0.5, 6.0),
        style: b.isDouble ? DocBorderStyle.double_ : DocBorderStyle.single,
      );
    }

    final outRows = <DocTableRow>[];
    for (final r in rows) {
      final tap = r.tap;
      final bs = tap?.boundaries ?? const <int>[];
      final tcs = tap?.tcs ?? const <TcInfo>[];
      final groups = <_CellGroup>[];
      final usable = bs.length >= 2 ? (bs.length - 1) : 0;
      for (var i = 0; i < r.cells.length; i++) {
        final tc = i < tcs.length ? tcs[i] : TcInfo();
        int s, e;
        if (usable > 0 && i < usable && grid.length >= 2) {
          s = idxOf(bs[i]);
          e = idxOf(bs[i + 1]);
          if (e <= s) e = s + 1;
        } else if (groups.isNotEmpty) {
          s = groups.last.end;
          e = s + 1;
        } else {
          s = 0;
          e = 1;
        }
        final joins =
            groups.isNotEmpty &&
            ((tc.merged && !tc.firstMerged) || (usable > 0 && i >= usable));
        if (joins) {
          groups.last.end = e > groups.last.end ? e : groups.last.end;
          groups.last.blocks.addAll(
            r.cells[i].where(
              (b) => !(b is DocParagraph && b.runs.every((x) => !x.hasContent)),
            ),
          );
        } else {
          groups.add(_CellGroup(s, e, tc, [...r.cells[i]]));
        }
      }
      final cells = <DocTableCell>[];
      if (groups.isNotEmpty && groups.first.start > 0) {
        cells.add(DocTableCell(blocks: const [], gridSpan: groups.first.start));
      }
      for (final g in groups) {
        final span = (g.end - g.start).clamp(1, 1000);
        final tc = g.tc;
        double? widthPt;
        if (widths.isNotEmpty) {
          var sum = 0.0;
          for (var k = g.start; k < g.start + span && k < widths.length; k++) {
            sum += widths[k];
          }
          widthPt = sum > 0 ? sum : null;
        }
        cells.add(
          DocTableCell(
            blocks: g.blocks,
            gridSpan: span,
            vMerge: tc.vertRestart
                ? DocVMerge.restart
                : tc.vertMerge
                ? DocVMerge.continue_
                : DocVMerge.none,
            widthPt: widthPt,
            shading: tc.fill == null ? null : Color(0xFF000000 | tc.fill!),
            borders: DocCellBorders(
              top: border(tc.top),
              left: border(tc.left),
              bottom: border(tc.bottom),
              right: border(tc.right),
            ),
            verticalAlign: switch (tc.vertAlign) {
              1 => DocVerticalAlign.center,
              2 => DocVerticalAlign.bottom,
              _ => DocVerticalAlign.top,
            },
          ),
        );
      }
      final h = tap?.rowHeight;
      outRows.add(
        DocTableRow(
          cells: cells,
          heightPt: h == null || h == 0 ? null : h.abs() / 20.0,
        ),
      );
    }

    final first = rows.first.tap;
    return DocTable(
      rows: outRows,
      columnWidthsPt: widths,
      borders: DocTableBorders(
        top: border(first?.top),
        left: border(first?.left),
        bottom: border(first?.bottom),
        right: border(first?.right),
        insideH: border(first?.insideH),
        insideV: border(first?.insideV),
      ),
    );
  }
}

class _CellGroup {
  _CellGroup(this.start, this.end, this.tc, this.blocks);

  final int start;
  int end;
  final TcInfo tc;
  final List<DocBodyBlock> blocks;
}

String _roman(int n) {
  const pairs = [
    (1000, 'm'),
    (900, 'cm'),
    (500, 'd'),
    (400, 'cd'),
    (100, 'c'),
    (90, 'xc'),
    (50, 'l'),
    (40, 'xl'),
    (10, 'x'),
    (9, 'ix'),
    (5, 'v'),
    (4, 'iv'),
    (1, 'i'),
  ];
  var v = n;
  final b = StringBuffer();
  for (final (d, s) in pairs) {
    while (v >= d) {
      b.write(s);
      v -= d;
    }
  }
  return b.toString();
}
