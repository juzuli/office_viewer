import 'dart:math' as math;
import 'dart:ui' as ui;

import '../../fonts/font_registry.dart';
import '../../model/display_list.dart';
import '../../model/geometry.dart';
import '../../model/part_content.dart';
import '../../model/style.dart';
import '../../model/text_block.dart';
import '../../paint/text_layout.dart';
import 'docx_model.dart';
import 'docx_table_layout.dart';

/// Where a bookmark landed: page index and y in page points.
class DocAnchor {
  const DocAnchor(this.page, this.y);

  final int page;
  final double y;
}

/// A heading found while paginating (the outline), with where it landed.
class DocHeading {
  const DocHeading({
    required this.level,
    required this.title,
    required this.page,
    required this.y,
  });

  /// 0-based nesting level (0 = top-level heading).
  final int level;
  final String title;
  final int page;
  final double y;
}

/// Progressive DOCX pagination (UI isolate: it measures text with real
/// paragraphs).
///
/// The paginator is a **resumable cursor** over the body: [step] works for a
/// time budget (the engine runs 4 ms steps through `scheduleTask`) and can be
/// called again to continue. Pages are published as soon as they are final
/// ([pages] grows; [takeNewPages] reports them). Paragraphs split across
/// pages **by line** (a `TextBlock` with a `LineRange`; orphan/widow control),
/// every section gets its own page geometry, `PAGE` comes from the cursor, and
/// `NUMPAGES` is settled by [finalize], which patches the affected pages and
/// bumps their `revision`.
class DocxPaginator {
  DocxPaginator(this.doc, this.fonts) {
    _numberNotes();
    _sectionIndex = 0;
    _startPage(force: true);
  }

  final DocxDocument doc;
  final FontRegistry fonts;

  /// Pages produced so far (the last one may still be filling).
  final List<PageContent> pages = [];

  /// Bookmark name -> where it landed (filled as pagination proceeds).
  final Map<String, DocAnchor> anchors = {};

  /// Headings in document order (filled as pagination proceeds).
  final List<DocHeading> headings = [];

  DocParagraph? _pendingAnchors;

  int _bi = 0;
  int _sectionIndex = 0;
  late DocSection _sec;
  late PageContent _page;
  double _y = 0;
  bool _pageHasBody = false;
  bool _forceNewPage = false;
  bool _finished = false;
  DocParagraph? _prevParagraph;
  int _published = 0;

  _TableState? _table;

  // Columns of the section being filled: left edges and widths, the current
  // one, where the multi-column region starts and the lowest point reached.
  List<double> _colLefts = const [0];
  List<double> _colWidths = const [0];
  int _col = 0;
  double _regionTop = 0;
  double _colMaxY = 0;
  int _sectionStartPage = 0;
  DocSectionType _pendingBreak = DocSectionType.nextPage;

  /// Floating objects of the page that text wraps around.
  final List<_Exclusion> _exclusions = [];
  double _paraTop = 0;
  double _bottomExtra = 0;

  // Footnotes: numbers by order of reference, the notes of the page being
  // filled and the height they take at its bottom.
  final Map<String, int> _noteNumber = {};
  final Map<String, int> _endnoteNumber = {};
  final Map<String, DocFootnote> _noteById = {};
  final Map<String, DocFootnote> _endnoteById = {};
  final List<String> _pageNotes = [];
  double _reserve = 0;
  final Map<(String, double), double> _noteHeights = {};

  /// `(page, opIndex, builder)`: ops that mention `NUMPAGES`.
  final List<_Fixup> _fixups = [];

  /// Total pages, once [isDone].
  int get pageCount => pages.length;

  /// True once the whole body (and footnotes) is paginated.
  bool get isDone => _finished;

  /// Fraction of the body consumed, for page-count estimates.
  double get progress =>
      doc.body.isEmpty ? 1 : (_bi / doc.body.length).clamp(0.0, 1.0);

  /// A best-effort total page count while paginating.
  int get estimatedPageCount => _finished || progress <= 0
      ? pages.length
      : math.max(pages.length, (pages.length / progress).ceil());

  /// Whether [takeNewPages] would return something.
  bool get hasNewPages =>
      (_finished ? pages.length : pages.length - 1) > _published;

  /// Pages that became final since the last call (the page being filled is
  /// not included until it is complete).
  List<PageContent> takeNewPages() {
    final complete = _finished ? pages.length : pages.length - 1;
    if (complete <= _published) return const [];
    final out = pages.sublist(_published, complete);
    _published = complete;
    return out;
  }

  /// Paginates until [budget] is used up or the body is done. Returns [isDone].
  bool step({Duration budget = const Duration(milliseconds: 4)}) {
    if (_finished) return true;
    final sw = Stopwatch()..start();
    while (!_finished) {
      _advance(sw, budget);
      if (!_finished && sw.elapsed >= budget) break;
    }
    return _finished;
  }

  /// Runs to completion (tests and tools): [step] without a budget, then
  /// [finalize].
  void runToCompletion() {
    while (!step(budget: const Duration(hours: 1))) {}
    finalize();
  }

  void _advance(Stopwatch sw, Duration budget) {
    final table = _table;
    if (table != null) {
      if (_tableRows(table, sw, budget)) {
        _table = null;
        _y += 8;
        _bi++;
      }
      return;
    }
    if (_bi >= doc.body.length) {
      _finishBody();
      return;
    }
    final block = doc.body[_bi];
    switch (block) {
      case DocSectionBreak():
        _sectionIndex = math.min(_sectionIndex + 1, doc.sections.length - 1);
        _prevParagraph = null;
        final next = _sectionNow();
        final sameSize =
            (next.pageWidthPt - _sec.pageWidthPt).abs() < 0.5 &&
            (next.pageHeightPt - _sec.pageHeightPt).abs() < 0.5;
        if (next.breakType == DocSectionType.continuous &&
            sameSize &&
            !_forceNewPage) {
          _switchSectionInPlace(next);
        } else {
          _forceNewPage = true;
          _pendingBreak = next.breakType;
        }
        _bi++;
      case DocParagraph():
        _paragraph(block);
        _bi++;
      case DocTable():
        _beginTable(block);
    }
  }

  // --- geometry ------------------------------------------------------------

  DocSection _sectionNow() => doc.sections.isEmpty
      ? const DocSection.withMargins(
          pageWidthPt: 612,
          pageHeightPt: 792,
          contentLeftPt: 72,
          contentTopPt: 72,
          contentRightPt: 72,
          contentBottomPt: 72,
        )
      : doc.sections[math.min(_sectionIndex, doc.sections.length - 1)];

  /// The bottom of the text area, above the footnotes of the page.
  double get _bottom => _pageBottom - _reserve;

  double get _pageBottom =>
      _sec.pageHeightPt - _sec.contentBottomPt - _bottomExtra;

  /// Left edge and width of the column being filled.
  double get _left => _colLefts[_col.clamp(0, _colLefts.length - 1)];
  double get _width => _colWidths[_col.clamp(0, _colWidths.length - 1)];

  void _initColumns() {
    final cols = _sec.columns.layout(_sec.contentWidthPt);
    _colLefts = [for (final c in cols) _sec.contentLeftPt + c.$1];
    _colWidths = [for (final c in cols) c.$2];
    _col = 0;
  }

  void _startPage({bool force = false}) {
    if (pages.isNotEmpty) {
      _closeRegion();
      _emitNotes();
    }
    final startsSection = pages.isEmpty || _forceNewPage;
    _reserve = 0;
    _bottomExtra = 0;
    _exclusions.clear();
    _pageNotes.clear();
    _sec = _sectionNow();
    if (startsSection) _sectionStartPage = pages.length;
    _page = PageContent(
      size: ui.Size(_sec.pageWidthPt, _sec.pageHeightPt),
      index: pages.length,
    );
    pages.add(_page);
    _page.ops.add(
      FillRectOp(
        ui.Rect.fromLTWH(0, 0, _sec.pageWidthPt, _sec.pageHeightPt),
        const ui.Color(0xFFFFFFFF),
      ),
    );
    _y = _sec.contentTopPt;
    _pageHasBody = false;
    _forceNewPage = false;
    _prevParagraph = null;
    _initColumns();
    _headerFooter();
    _regionTop = _y;
    _colMaxY = _y;
  }

  void _newPage() => _startPage();

  /// The next column of the section, or the next page after the last one.
  void _advanceColumn() {
    if (_col + 1 < _colLefts.length) {
      _colMaxY = math.max(_colMaxY, _y);
      _col++;
      _y = _regionTop;
      _pageHasBody = false;
      _prevParagraph = null;
    } else {
      _newPage();
    }
  }

  /// Draws the rules between the columns of the region being left.
  void _closeRegion() {
    _colMaxY = math.max(_colMaxY, _y);
    if (_colLefts.length > 1 &&
        _sec.columns.separator &&
        _colMaxY > _regionTop + 1) {
      for (var i = 0; i + 1 < _colLefts.length; i++) {
        final x = (_colLefts[i] + _colWidths[i] + _colLefts[i + 1]) / 2;
        _page.ops.add(
          FillRectOp(
            ui.Rect.fromLTWH(x - 0.25, _regionTop, 0.5, _colMaxY - _regionTop),
            const ui.Color(0xFF000000),
          ),
        );
      }
    }
  }

  /// A continuous section break: the next section continues on this page,
  /// below the lowest column of the one that ended.
  void _switchSectionInPlace(DocSection next) {
    _closeRegion();
    final bottom = math.max(_colMaxY, _y);
    _sec = next;
    _initColumns();
    _y = bottom;
    _regionTop = bottom;
    _colMaxY = bottom;
  }

  /// Called before body content is placed: honours a pending section break.
  void _beginContent() {
    if (!_forceNewPage) return;
    final pending = _pendingBreak;
    _pendingBreak = DocSectionType.nextPage;
    if (_pageHasBody) {
      _newPage();
    } else {
      // An empty page can simply take the new section's geometry.
      pages.removeLast();
      _fixups.removeWhere((f) => f.page == _page.index);
      _startPage();
    }
    // `evenPage` / `oddPage` sections start on a page of that parity.
    final number = _page.index + 1;
    if ((pending == DocSectionType.evenPage && number.isOdd) ||
        (pending == DocSectionType.oddPage && number.isEven)) {
      _newPage();
    }
  }

  void _breakPageIfNeeded() {
    if (_pageHasBody || _col > 0 || _y > _regionTop + 0.5) {
      _newPage();
    } else {
      _y = _regionTop;
    }
  }

  void _ensureSpace(double need) {
    if (_y + need > _bottom && _pageHasBody) _advanceColumn();
  }

  // --- headers and footers ---------------------------------------------------

  void _headerFooter() {
    final sec = _sec;
    final first = sec.titlePage && _page.index == _sectionStartPage;
    final even = sec.evenAndOdd && (_page.index + 1).isEven;
    final hdrRel = first
        ? sec.firstHeaderRelId
        : even
        ? sec.evenHeaderRelId
        : sec.headerRelId;
    final ftrRel = first
        ? sec.firstFooterRelId
        : even
        ? sec.evenFooterRelId
        : sec.footerRelId;
    final hdr = hdrRel == null ? null : doc.headers[hdrRel];
    final ftr = ftrRel == null ? null : doc.footers[ftrRel];
    final number = _page.index + 1;
    if (hdr != null) {
      final h = _bandOp(
        hdr.blocks,
        number,
        top: sec.headerDistancePt,
        height: math.max(14, sec.contentTopPt - sec.headerDistancePt),
        vAlign: TextVAlign.top,
        left: sec.contentLeftPt,
        width: sec.contentWidthPt,
      );
      // A header taller than the top margin pushes the body down.
      _y = math.max(_y, sec.headerDistancePt + h);
    }
    if (ftr != null) {
      final band = math.max(14.0, sec.contentBottomPt - sec.footerDistancePt);
      final h = _bandOp(
        ftr.blocks,
        number,
        top: sec.pageHeightPt - sec.footerDistancePt - band,
        height: band,
        vAlign: TextVAlign.bottom,
        left: sec.contentLeftPt,
        width: sec.contentWidthPt,
      );
      _bottomExtra = math.max(
        0,
        sec.footerDistancePt + h - sec.contentBottomPt,
      );
    }
  }

  /// Adds a header/footer band; returns the height its text takes.
  double _bandOp(
    List<DocBodyBlock> blocks,
    int pageNumber, {
    required double top,
    required double height,
    required TextVAlign vAlign,
    required double left,
    required double width,
  }) {
    final rect = ui.Rect.fromLTWH(left, top, width, height);
    var usesTotal = false;
    TextOp build(int? total) {
      final paras = <TextPara>[];
      for (final b in blocks) {
        if (b is! DocParagraph) continue;
        final r = _textPara(b, pageNumber: pageNumber, total: total);
        usesTotal |= r.usesTotal;
        if (r.para.text.trim().isEmpty && blocks.length > 1) continue;
        paras.add(r.para);
      }
      return TextOp(
        TextBlock(paras: paras, vAlign: vAlign, spill: TextSpill.below),
        rect,
      );
    }

    final op = build(null);
    if (op.block.paras.isEmpty ||
        op.block.paras.every((p) => p.text.trim().isEmpty)) {
      return 0;
    }
    _page.ops.add(op);
    if (usesTotal) {
      _fixups.add(_Fixup(_page.index, _page.ops.length - 1, build));
    }
    var h = 0.0;
    for (final p in op.block.paras) {
      h += _measure(p, width).fold<double>(0, (a, v) => a + v);
    }
    return h;
  }

  // --- paragraphs ------------------------------------------------------------

  ({TextPara para, bool usesTotal, bool usesPage, List<(int, String)> refs})
  _textPara(DocParagraph p, {required int pageNumber, int? total}) {
    final refs = <(int, String)>[];
    final text = StringBuffer();
    final runs = <StyledRun>[];
    final links = <LinkSpan>[];
    var usesTotal = false;
    var usesPage = false;
    ComputedRunStyle? first;
    void add(String t, ComputedRunStyle style, String? link) {
      if (t.isEmpty) return;
      first ??= style;
      final start = text.length;
      text.write(t);
      final end = text.length;
      if (runs.isNotEmpty &&
          runs.last.end == start &&
          identical(runs.last.style, style)) {
        runs[runs.length - 1] = StyledRun(
          start: runs.last.start,
          end: end,
          style: style,
        );
      } else {
        runs.add(StyledRun(start: start, end: end, style: style));
      }
      if (link != null) {
        if (links.isNotEmpty &&
            links.last.end == start &&
            links.last.target == link) {
          links[links.length - 1] = LinkSpan(
            start: links.last.start,
            end: end,
            target: link,
          );
        } else {
          links.add(LinkSpan(start: start, end: end, target: link));
        }
      }
    }

    for (final r in p.runs) {
      final noteId = r.footnoteId ?? r.endnoteId;
      if (noteId != null) {
        final isFoot = r.footnoteId != null;
        final n = (isFoot ? _noteNumber : _endnoteNumber)[noteId];
        if (n != null) {
          if (isFoot) refs.add((text.length, noteId));
          add(
            isFoot ? '$n' : _roman(n),
            r.style.vertAlign == VertAlign.baseline
                ? r.style.copyWith(vertAlign: VertAlign.superscript)
                : r.style,
            null,
          );
        }
        continue;
      }
      final field = r.field;
      if (field != null) {
        final instr = field.instruction.toUpperCase();
        if (instr.contains('NUMPAGES')) {
          usesTotal = true;
          add(
            total?.toString() ??
                (field.fallback.trim().isEmpty ? '1' : field.fallback.trim()),
            r.style,
            r.link,
          );
        } else if (instr.contains('PAGE')) {
          usesPage = true;
          add('$pageNumber', r.style, r.link);
        } else {
          add(r.text, r.style, r.link);
        }
        continue;
      }
      if (r.brKind == DocBreakKind.line) {
        add('\n', r.style, null);
      } else if (r.tab) {
        add('\t', r.style, null);
      } else if (r.text.isNotEmpty) {
        add(r.text, r.style, r.link);
      }
    }

    final base = p.paraStyle;
    final runStyle =
        first ??
        (p.runs.isNotEmpty ? p.runs.first.style : const ComputedRunStyle());
    final style = ComputedParaStyle(
      alignment: base.alignment,
      lineSpacingMultiple: base.lineSpacingMultiple,
      lineSpacingExactPt: base.lineSpacingExactPt,
      indentLeftPt: base.indentLeftPt,
      indentRightPt: base.indentRightPt,
      indentFirstPt: base.indentFirstPt,
      tabs: base.tabs,
      defaultTabPt: base.defaultTabPt,
      rtl: base.rtl,
    );
    final label = p.isList ? p.listLabel : null;
    TextMarker? marker;
    if (label != null) {
      final gutter = base.indentFirstPt < 0
          ? (-base.indentFirstPt).clamp(10.0, 48.0)
          : 18.0;
      marker = TextMarker(text: label, style: runStyle, gutterPt: gutter);
    }
    return (
      para: TextPara(
        text: text.toString(),
        runs: runs.isEmpty
            ? [StyledRun(start: 0, end: 0, style: runStyle)]
            : runs,
        style: style,
        links: links,
        marker: marker,
      ),
      usesTotal: usesTotal,
      usesPage: usesPage,
      refs: refs,
    );
  }

  /// Line heights of [para] laid out in [width] (the block width).
  List<double> _measure(TextPara para, double width) {
    final laid = layoutTextBlock(TextBlock(paras: [para]), width, fonts);
    try {
      return lineHeights(laid.paras.first.paragraph);
    } finally {
      laid.dispose();
    }
  }

  /// Line heights plus, for each line, the footnotes referenced on it.
  (List<double>, List<List<String>>) _measureWithNotes(
    TextPara para,
    double width,
    List<(int, String)> refs,
  ) {
    final laid = layoutTextBlock(TextBlock(paras: [para]), width, fonts);
    try {
      final paragraph = laid.paras.first.paragraph;
      final heights = lineHeights(paragraph);
      final notes = List.generate(heights.length, (_) => <String>[]);
      final shift = para.style.indentFirstPt > 0.5 ? 1 : 0;
      for (final (offset, id) in refs) {
        final line = paragraph.getLineNumberAt(offset + shift) ?? 0;
        notes[line.clamp(0, notes.length - 1)].add(id);
      }
      return (heights, notes);
    } finally {
      laid.dispose();
    }
  }

  // --- footnotes and endnotes ---------------------------------------------------

  static const double _noteSeparatorH = 12;

  /// Numbers the notes in the order they are referenced (body, tables).
  void _numberNotes() {
    for (final f in doc.footnotes) {
      _noteById[f.id] = f;
    }
    for (final f in doc.endnotes) {
      _endnoteById[f.id] = f;
    }
    void walk(List<DocBodyBlock> blocks) {
      for (final b in blocks) {
        switch (b) {
          case DocParagraph():
            for (final r in b.runs) {
              final fid = r.footnoteId;
              if (fid != null && _noteById.containsKey(fid)) {
                _noteNumber.putIfAbsent(fid, () => _noteNumber.length + 1);
              }
              final eid = r.endnoteId;
              if (eid != null && _endnoteById.containsKey(eid)) {
                _endnoteNumber.putIfAbsent(
                  eid,
                  () => _endnoteNumber.length + 1,
                );
              }
            }
          case DocTable():
            for (final row in b.rows) {
              for (final c in row.cells) {
                walk(c.blocks);
              }
            }
          case DocSectionBreak():
            break;
        }
      }
    }

    walk(doc.body);
  }

  String _roman(int n) {
    const marks = [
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
    final b = StringBuffer();
    var v = n;
    for (final (value, sym) in marks) {
      while (v >= value) {
        b.write(sym);
        v -= value;
      }
    }
    return b.toString();
  }

  /// The paragraphs of a note: its mark (superscript) then its text.
  List<TextPara> _noteParas(DocFootnote note, String label) {
    final out = <TextPara>[];
    var first = true;
    for (final b in note.blocks) {
      if (b is! DocParagraph) continue;
      var runs = b.runs;
      if (first) {
        first = false;
        final base = runs.isNotEmpty
            ? runs.first.style
            : const ComputedRunStyle();
        final mark = DocRun(
          text: label,
          style: base.copyWith(vertAlign: VertAlign.superscript),
        );
        final lead = b.runs.map((r) => r.text).join().startsWith(RegExp(r'\s'))
            ? const <DocRun>[]
            : [DocRun(text: ' ', style: base)];
        runs = [mark, ...lead, ...runs];
      }
      final r = _textPara(
        DocParagraph(runs: runs, pStyleId: b.pStyleId, paraStyle: b.paraStyle),
        pageNumber: _page.index + 1,
      );
      if (r.para.text.trim().isEmpty) continue;
      out.add(r.para);
    }
    return out;
  }

  /// Height of footnote [id] at the current text width.
  double _noteHeight(String id) {
    final note = _noteById[id];
    if (note == null) return 0;
    final w = _sec.contentWidthPt;
    return _noteHeights.putIfAbsent((id, w), () {
      var h = 0.0;
      for (final p in _noteParas(note, '${_noteNumber[id]}')) {
        h += _measure(p, w).fold<double>(0, (a, v) => a + v);
      }
      return math.min(h, _sec.contentHeightPt * 0.4);
    });
  }

  /// What reserving the notes [ids] (those not yet on the page) costs.
  double _noteCost(Iterable<String> ids) {
    var cost = 0.0;
    var first = _pageNotes.isEmpty;
    final seen = <String>{};
    for (final id in ids) {
      if (_pageNotes.contains(id) || !seen.add(id)) continue;
      cost += _noteHeight(id) + (first ? _noteSeparatorH : 0);
      first = false;
    }
    return cost;
  }

  void _addPageNotes(Iterable<String> ids) {
    final cost = _noteCost(ids);
    for (final id in ids) {
      if (!_pageNotes.contains(id)) _pageNotes.add(id);
    }
    _reserve += cost;
  }

  /// Draws the footnotes of the page being finished at its bottom.
  void _emitNotes() {
    if (_pageNotes.isEmpty) return;
    final paras = <TextPara>[];
    for (final id in _pageNotes) {
      final note = _noteById[id];
      if (note != null) paras.addAll(_noteParas(note, '${_noteNumber[id]}'));
    }
    if (paras.isEmpty) return;
    final w = _sec.contentWidthPt;
    var h = 0.0;
    for (final p in paras) {
      h += _measure(p, w).fold<double>(0, (a, v) => a + v);
    }
    h = math.min(h, math.max(0.0, _reserve - _noteSeparatorH));
    final top = _pageBottom - h;
    _page.ops
      ..add(
        FillRectOp(
          ui.Rect.fromLTWH(
            _sec.contentLeftPt,
            top - 6,
            math.min(144, w * 0.4),
            0.5,
          ),
          const ui.Color(0xFF000000),
        ),
      )
      ..add(
        TextOp(
          TextBlock(paras: paras, vAlign: TextVAlign.top),
          ui.Rect.fromLTWH(_sec.contentLeftPt, top, w, h),
        ),
      );
    _pageNotes.clear();
  }

  bool _contextualSuppress(DocParagraph? a, DocParagraph? b) {
    if (a == null || b == null) return false;
    if (!a.paraStyle.contextualSpacing && !b.paraStyle.contextualSpacing) {
      return false;
    }
    if (a.isList && b.isList && a.numId != null && a.numId == b.numId) {
      return true;
    }
    return a.pStyleId != null && a.pStyleId == b.pStyleId;
  }

  /// The next body paragraph directly after index [_bi] (O(1): stops at the
  /// first non-paragraph block).
  DocParagraph? _nextParagraph() {
    final i = _bi + 1;
    if (i >= doc.body.length) return null;
    final b = doc.body[i];
    return b is DocParagraph ? b : null;
  }

  /// Records the bookmarks and the heading of the paragraph being placed at
  /// the current position (called when its first content lands).
  void _flushAnchors() {
    final p = _pendingAnchors;
    if (p == null) return;
    _pendingAnchors = null;
    for (final name in p.bookmarks) {
      anchors.putIfAbsent(name, () => DocAnchor(_page.index, _y));
    }
    final level = p.outlineLevel;
    if (level != null) {
      final title = p.plainText;
      if (title.isNotEmpty) {
        headings.add(
          DocHeading(level: level, title: title, page: _page.index, y: _y),
        );
      }
    }
  }

  void _paragraph(DocParagraph p) {
    _beginContent();
    if (p.pageBreakBefore) _breakPageIfNeeded();
    _pendingAnchors = (p.bookmarks.isEmpty && p.outlineLevel == null)
        ? null
        : p;

    final suppressBefore = _contextualSuppress(_prevParagraph, p);
    if (!suppressBefore) _y += p.paraStyle.spaceBeforePt;
    _paraTop = _y;
    final items = _items(p);
    var sawBreak = false;
    var emitted = false;
    for (final item in items) {
      switch (item) {
        case _PageBreakItem():
          _breakPageIfNeeded();
          sawBreak = true;
        case _ColumnBreakItem():
          if (_colLefts.length > 1) {
            _advanceColumn();
          } else {
            _breakPageIfNeeded();
          }
          sawBreak = true;
        case _SegItem(:final src):
          _placeText(src, _left, _width);
          emitted = true;
        case _ImageItem(:final image):
          _placeImage(image, _left + p.paraStyle.indentLeftPt);
          emitted = image.float == null;
        case _ChartItem(:final chart):
          _placeChart(chart, _left + p.paraStyle.indentLeftPt);
          emitted = chart.float == null;
        case _TextBoxItem(:final box):
          _placeTextBox(box, _left + p.paraStyle.indentLeftPt);
          emitted = box.float == null;
      }
    }

    _flushAnchors();
    final pageBreakOnly = sawBreak && !emitted;
    if (!pageBreakOnly) {
      final borderW = p.paraStyle.borderBottomWidthPt;
      final borderColor = p.paraStyle.borderBottomColor;
      if (borderW > 0 && borderColor != null) {
        _y += p.paraStyle.borderBottomSpacePt;
        _page.ops.add(
          FillRectOp(ui.Rect.fromLTWH(_left, _y, _width, borderW), borderColor),
        );
        _y += borderW + 2;
      }
      final suppressAfter =
          suppressBefore || _contextualSuppress(p, _nextParagraph());
      if (!suppressAfter) _y += p.paraStyle.spaceAfterPt;
    }
    _prevParagraph = p;
  }

  List<_Item> _items(DocParagraph p) {
    final items = <_Item>[];
    final floats = <_Item>[];
    // Split the paragraph at images, charts and page breaks; each text part
    // is one TextPara built from the runs between them.
    var group = <DocRun>[];
    void flush({bool force = false}) {
      if (group.isEmpty && !force) return;
      final fake = DocParagraph(
        runs: group.isEmpty ? [const DocRun()] : group,
        pStyleId: p.pStyleId,
        paraStyle: p.paraStyle,
        numId: p.numId,
        ilvl: p.ilvl,
        isList: p.isList && items.isEmpty,
        listLabel: p.listLabel,
      );
      items.add(_SegItem(fake));
      group = <DocRun>[];
    }

    for (final run in p.runs) {
      if (run.brKind == DocBreakKind.column) {
        if (group.any((r) => r.hasContent)) flush();
        group = <DocRun>[];
        items.add(const _ColumnBreakItem());
      } else if (run.brKind == DocBreakKind.page) {
        if (group.any((r) => r.hasContent)) flush();
        group = <DocRun>[];
        items.add(const _PageBreakItem());
      } else if (run.textBox != null) {
        if (run.textBox!.float != null) {
          floats.add(_TextBoxItem(run.textBox!));
        } else {
          if (group.any((r) => r.hasContent)) flush();
          group = <DocRun>[];
          items.add(_TextBoxItem(run.textBox!));
        }
      } else if (run.image != null || run.chart != null) {
        // Anchored objects float: they do not split the paragraph's text.
        final anchored =
            (run.image?.float != null) || (run.chart?.float != null);
        if (anchored) {
          floats.add(
            run.chart != null ? _ChartItem(run.chart!) : _ImageItem(run.image!),
          );
        } else {
          if (group.any((r) => r.hasContent)) flush();
          group = <DocRun>[];
          items.add(
            run.chart != null ? _ChartItem(run.chart!) : _ImageItem(run.image!),
          );
        }
      } else {
        group.add(run);
      }
    }
    if (group.any((r) => r.hasContent)) {
      flush();
    } else if (items.isEmpty) {
      flush(force: true); // an empty paragraph still takes a line
    }
    return [...floats, ...items];
  }

  void _placeText(DocParagraph src, double left, double width) {
    // (left and width are reassigned when a float narrows the text)
    var builtFor = _page.index + 1;
    var built = _textPara(src, pageNumber: builtFor);
    var para = built.para;
    // Text wraps around the floats of the page (square) or moves below them.
    var narrowL = 0.0, narrowW = 0.0;
    if (_exclusions.isNotEmpty) {
      final h0 = _measure(para, width).fold<double>(0, (a, v) => a + v);
      final r = _avoid(left, width, h0);
      narrowL = r.$1 - left;
      narrowW = r.$2 - width;
      left = r.$1;
      width = r.$2;
    }
    final measured = _measureWithNotes(para, width, built.refs);
    final heights = measured.$1;
    final lineNotes = measured.$2;
    final n = heights.length;
    var i = 0;
    while (i < n) {
      final avail = _bottom - _y;
      var k = 0;
      var sum = 0.0;
      while (i + k < n) {
        final cost = _noteCost([
          for (var j = 0; j <= k; j++) ...lineNotes[i + j],
        ]);
        if (sum + heights[i + k] + cost > avail + 0.01) break;
        sum += heights[i + k];
        k++;
      }
      if (k == 0) {
        if (_pageHasBody) {
          _advanceColumn();
          narrowL = 0;
          narrowW = 0;
          continue;
        }
        k = 1;
        sum = heights[i];
      }
      // Orphan: do not leave a single first line at the bottom.
      if (i == 0 && k == 1 && n > 1 && _pageHasBody) {
        _advanceColumn();
        narrowL = 0;
        narrowW = 0;
        continue;
      }
      // Widow: do not leave a single last line on the next page.
      if (i + k < n && n - (i + k) == 1 && k > 1) {
        sum -= heights[i + k - 1];
        k--;
      }
      // `PAGE` shows the page the text really lands on.
      if (built.usesPage && builtFor != _page.index + 1) {
        builtFor = _page.index + 1;
        built = _textPara(src, pageNumber: builtFor);
        para = built.para;
      }
      final whole = i == 0 && k == n;
      _flushAnchors();
      // The paragraph may continue in another column.
      final box = ui.Rect.fromLTWH(
        _left + narrowL,
        _y,
        math.max(24, _width + narrowW),
        sum,
      );
      _page.ops.add(
        TextOp(
          TextBlock(
            paras: [para],
            lineRange: whole ? null : LineRange(i, i + k),
          ),
          box,
        ),
      );
      _addPageNotes([for (var j = 0; j < k; j++) ...lineNotes[i + j]]);
      _pageHasBody = true;
      if (built.usesTotal && whole) {
        // NUMPAGES inside body text: patched in [finalize].
        final pageNo = _page.index + 1;
        _fixups.add(
          _Fixup(_page.index, _page.ops.length - 1, (total) {
            final patched = _textPara(src, pageNumber: pageNo, total: total);
            return TextOp(TextBlock(paras: [patched.para]), box);
          }),
        );
      }
      _y += sum;
      i += k;
      if (i < n) {
        _advanceColumn();
        narrowL = 0;
        narrowW = 0;
      }
    }
  }

  void _placeImage(DocImage img, double x) {
    var w = img.widthPt, h = img.heightPt;
    final maxH = _sec.contentHeightPt;
    if (h > maxH && maxH > 0) {
      w = w * maxH / h;
      h = maxH;
    }
    final f = img.float;
    if (f != null) {
      final r = _floatRect(f, w, h);
      if (img.imagePath != null) {
        _addFloatOp(ImageOp(image: ImageRef(img.imagePath!), dst: r), f);
      } else {
        _addFloatOp(FillRectOp(r, const ui.Color(0xFFE0E0E0)), f);
      }
      _exclude(r, f);
      return;
    }
    _ensureSpace(h);
    final dst = ui.Rect.fromLTWH(x + img.offsetLeftPt, _y, w, h);
    if (img.imagePath != null) {
      _page.ops.add(ImageOp(image: ImageRef(img.imagePath!), dst: dst));
    } else {
      _page.ops.add(FillRectOp(dst, const ui.Color(0xFFE0E0E0)));
    }
    _pageHasBody = true;
    if (img.placement == DocImagePlacement.inline ||
        img.wrap == DocWrapType.topBottom) {
      _y += h;
    }
  }

  void _placeChart(DocChart chart, double x) {
    final h = math.min(chart.heightPt, _sec.contentHeightPt);
    final f = chart.float;
    if (f != null) {
      final r = _floatRect(f, chart.widthPt, h);
      _addFloatOp(ChartOp(chart.model, r), f);
      _exclude(r, f);
      return;
    }
    _ensureSpace(h);
    _page.ops.add(
      ChartOp(
        chart.model,
        ui.Rect.fromLTWH(
          x + chart.offsetLeftPt,
          _y + chart.offsetTopPt,
          chart.widthPt,
          h,
        ),
      ),
    );
    _pageHasBody = true;
    if (chart.placement == DocImagePlacement.inline ||
        chart.wrap == DocWrapType.topBottom) {
      _y += h;
    }
  }

  // --- floating objects and text boxes -----------------------------------------

  /// The page rectangle of a floating object of size [w] x [h].
  ui.Rect _floatRect(DocFloat f, double w, double h) {
    final (baseL, baseW) = switch (f.relH) {
      DocRelFrom.page => (0.0, _sec.pageWidthPt),
      DocRelFrom.margin => (_sec.contentLeftPt, _sec.contentWidthPt),
      _ => (_left, _width),
    };
    var x = switch (f.alignH) {
      DocFloatAlign.start => baseL,
      DocFloatAlign.center => baseL + (baseW - w) / 2,
      DocFloatAlign.end => baseL + baseW - w,
      DocFloatAlign.none => baseL + f.offsetH,
    };
    final (baseT, baseH) = switch (f.relV) {
      DocRelFrom.page => (0.0, _sec.pageHeightPt),
      DocRelFrom.margin => (_sec.contentTopPt, _sec.contentHeightPt),
      _ => (_paraTop, h),
    };
    var y = switch (f.alignV) {
      DocFloatAlign.start => baseT,
      DocFloatAlign.center => baseT + (baseH - h) / 2,
      DocFloatAlign.end => baseT + baseH - h,
      DocFloatAlign.none => baseT + f.offsetV,
    };
    x = x.clamp(0.0, math.max(0.0, _sec.pageWidthPt - w)).toDouble();
    y = y.clamp(0.0, math.max(0.0, _sec.pageHeightPt - h)).toDouble();
    return ui.Rect.fromLTWH(x, y, w, h);
  }

  /// Floats behind the text go under everything but the page background.
  void _addFloatOp(DisplayOp op, DocFloat f) {
    if (f.behindDoc) {
      _page.ops.insert(1, op);
    } else {
      _page.ops.add(op);
    }
    _pageHasBody = true;
  }

  void _exclude(ui.Rect r, DocFloat f) {
    if (f.wrap == DocWrapType.none || f.behindDoc) return;
    _exclusions.add(_Exclusion(r, f));
  }

  /// Fits text of height [h] at [_y] around the floats: narrows it beside a
  /// square-wrapped one, moves it below a top-and-bottom one. Returns the new
  /// left and width.
  (double, double) _avoid(double left, double width, double h) {
    for (var pass = 0; pass < 8; pass++) {
      var moved = false;
      for (final e in _exclusions) {
        final f = e.float;
        final l = e.rect.left - f.distLeft;
        final r = e.rect.right + f.distRight;
        final t = e.rect.top - f.distTop;
        final b = e.rect.bottom + f.distBottom;
        if (_y >= b || _y + h <= t || r <= left || l >= left + width) {
          continue;
        }
        if (f.wrap == DocWrapType.topBottom) {
          _y = b;
          moved = true;
          continue;
        }
        final spaceLeft = l - left;
        final spaceRight = left + width - r;
        if (spaceLeft >= spaceRight && spaceLeft >= 36) {
          width = spaceLeft;
        } else if (spaceRight >= 36) {
          left = r;
          width = spaceRight;
        } else {
          _y = b;
          moved = true;
        }
      }
      if (!moved) break;
    }
    return (left, width);
  }

  void _placeTextBox(DocTextBox box, double x) {
    final f = box.float;
    var w = box.widthPt, h = box.heightPt;
    final maxH = _sec.contentHeightPt;
    if (h > maxH && maxH > 0) h = maxH;
    ui.Rect r;
    if (f != null) {
      r = _floatRect(f, w, h);
    } else {
      _ensureSpace(h);
      w = math.min(w, _width);
      r = ui.Rect.fromLTWH(x, _y, w, h);
    }
    final ops = <DisplayOp>[];
    if (box.fill != null) ops.add(FillRectOp(r, box.fill!));
    final lc = box.lineColor;
    if (lc != null) {
      final lw = math.max(0.5, box.lineWidthPt);
      ops
        ..add(FillRectOp(ui.Rect.fromLTWH(r.left, r.top, r.width, lw), lc))
        ..add(
          FillRectOp(ui.Rect.fromLTWH(r.left, r.bottom - lw, r.width, lw), lc),
        )
        ..add(FillRectOp(ui.Rect.fromLTWH(r.left, r.top, lw, r.height), lc))
        ..add(
          FillRectOp(ui.Rect.fromLTWH(r.right - lw, r.top, lw, r.height), lc),
        );
    }
    final innerW = math.max(1.0, r.width - box.insetLeftPt - box.insetRightPt);
    final innerH = math.max(1.0, r.height - box.insetTopPt - box.insetBottomPt);
    final content = <DisplayOp>[];
    var y = 0.0;
    for (final b in box.blocks) {
      if (b is DocParagraph) {
        final res = _textPara(b, pageNumber: _page.index + 1);
        final hh = _measure(res.para, innerW).fold<double>(0, (a, v) => a + v);
        if (res.para.text.isNotEmpty) {
          content.add(
            TextOp(
              TextBlock(paras: [res.para]),
              ui.Rect.fromLTWH(0, y, innerW, hh),
            ),
          );
        }
        y += hh;
      } else if (b is DocTable) {
        final (tops, th) = _tableLocal(b, innerW, 1);
        content.add(
          GroupOp(
            bounds: ui.Rect.fromLTWH(0, y, innerW, th),
            children: tops,
            transform: translationMatrix(0, y),
          ),
        );
        y += th;
      }
    }
    ops.add(
      GroupOp(
        bounds: r,
        children: content,
        transform: translationMatrix(
          r.left + box.insetLeftPt,
          r.top + box.insetTopPt,
        ),
        clip: ui.Rect.fromLTWH(0, 0, innerW, innerH),
      ),
    );
    for (final op in ops) {
      if (f != null) {
        _addFloatOp(op, f);
      } else {
        _page.ops.add(op);
      }
    }
    _pageHasBody = true;
    if (f != null) {
      _exclude(r, f);
    } else {
      _y += h;
    }
  }

  // --- tables ----------------------------------------------------------------

  /// Word's default cell margins (`Normal Table`): 5.4 pt left and right,
  /// none above and below.
  static const double _defaultPadX = 5.4;
  static const int _maxNestedTables = 4;

  void _beginTable(DocTable table) {
    _beginContent();
    _prevParagraph = null;
    final widths = const DocxTableLayout().resolveColumnWidths(
      table,
      _width - math.max(0, table.indentPt),
    );
    if (widths.isEmpty || table.rows.isEmpty) {
      _bi++;
      return;
    }
    var total = 0.0;
    for (final w in widths) {
      total += w;
    }
    final room = _width;
    final left =
        _left +
        switch (table.alignment) {
          DocTableAlign.left => table.indentPt,
          DocTableAlign.center => math.max(0, (room - total) / 2),
          DocTableAlign.right => math.max(0, room - total),
        };
    var header = 0;
    while (header < table.rows.length && table.rows[header].isHeader) {
      header++;
    }
    _table = _TableState(table, widths, _gridColumns(table), left, header);
  }

  int _gridColumns(DocTable table) {
    var maxCol = 0;
    for (final row in table.rows) {
      var n = 0;
      for (final c in row.cells) {
        n += c.gridSpan;
      }
      maxCol = math.max(maxCol, n);
    }
    return maxCol;
  }

  /// Places rows until the budget is spent. Returns true when done.
  bool _tableRows(_TableState t, Stopwatch sw, Duration budget) {
    final table = t.table;
    while (t.row < table.rows.length) {
      _placeTableRow(t);
      if (sw.elapsed >= budget && t.row < table.rows.length) return false;
    }
    return true;
  }

  double _span(List<double> w, int from, int to) {
    var s = 0.0;
    for (var i = from; i < to && i < w.length; i++) {
      s += w[i];
    }
    return s;
  }

  /// Grid columns a row continues a vertical merge in.
  Set<int> _continuedCols(DocTable table, int rowIndex, int gridCols) {
    final out = <int>{};
    var col = 0;
    for (final cell in table.rows[rowIndex].cells) {
      if (col >= gridCols) break;
      final span = cell.gridSpan.clamp(1, gridCols - col);
      if (cell.vMerge == DocVMerge.continue_) {
        for (var c = col; c < col + span; c++) {
          out.add(c);
        }
      }
      col += span;
    }
    return out;
  }

  /// The model of row [i] (measured once, on demand): its cells, the lines of
  /// their paragraphs and its height.
  _TRow _rowModel(_TableState t, int i, int depth) {
    final cached = t.models[i];
    if (cached != null) return cached;
    final table = t.table;
    final row = table.rows[i];
    final widths = t.widths;
    final gridCols = widths.length;
    final cells = <_TCell>[];
    var col = 0;
    for (final cell in row.cells) {
      if (col >= gridCols) break;
      final span = cell.gridSpan.clamp(1, gridCols - col);
      if (cell.vMerge != DocVMerge.continue_) {
        cells.add(_modelCell(t, cell, col, span, depth));
      }
      col += span;
    }
    // Vertical merges: how many rows below continue each restart cell.
    for (final c in cells) {
      if (c.cell.vMerge != DocVMerge.restart) continue;
      var n = 1;
      while (i + n < table.rows.length &&
          _continuedCols(table, i + n, gridCols).contains(c.col)) {
        n++;
      }
      c.rowSpan = n;
    }
    var h = row.heightPt ?? 0.0;
    if (!row.heightExact) {
      for (final c in cells) {
        if (c.rowSpan == 1) h = math.max(h, c.contentH + c.padT + c.padB);
      }
    }
    final model = _TRow(row, i, cells, h);
    t.models[i] = model;
    return model;
  }

  _TCell _modelCell(
    _TableState t,
    DocTableCell cell,
    int col,
    int span,
    int depth,
  ) {
    final table = t.table;
    final w = _span(t.widths, col, col + span);
    final tm = table.cellMargins;
    final cm = cell.margins;
    var padL = cm?.left ?? tm?.left ?? _defaultPadX;
    var padR = cm?.right ?? tm?.right ?? _defaultPadX;
    final padT = cm?.top ?? tm?.top ?? 0;
    final padB = cm?.bottom ?? tm?.bottom ?? 0;
    if (padL + padR > w * 0.8) {
      padL = 0;
      padR = 0;
    }
    final inner = math.max(1.0, w - padL - padR);
    final flow = <_FlowItem>[];
    var contentH = 0.0;
    for (final b in cell.blocks) {
      if (b is DocParagraph) {
        final r = _textPara(b, pageNumber: _page.index + 1);
        final lines = _measure(r.para, inner);
        flow.add(
          _FlowItem.paragraph(r.para, lines, b, [
            for (final (_, id) in r.refs) id,
          ]),
        );
        contentH += lines.fold<double>(0, (a, v) => a + v);
      } else if (b is DocTable && depth < _maxNestedTables) {
        final (ops, h) = _tableLocal(b, inner, depth + 1);
        flow.add(_FlowItem.nested(ops, h));
        contentH += h;
      }
    }
    return _TCell(
      cell,
      col,
      span,
      flow,
      contentH,
      padL: padL,
      padR: padR,
      padT: padT,
      padB: padB,
    );
  }

  /// A table laid out in its own coordinate frame (no page breaks): the ops
  /// and the height. Used for tables nested in cells.
  (List<DisplayOp>, double) _tableLocal(
    DocTable table,
    double width,
    int depth,
  ) {
    final widths = const DocxTableLayout().resolveColumnWidths(table, width);
    if (widths.isEmpty || table.rows.isEmpty) return (const [], 0);
    final t = _TableState(table, widths, _gridColumns(table), 0, 0);
    final ops = <DisplayOp>[];
    var y = 0.0;
    for (var i = 0; i < table.rows.length; i++) {
      final r = _rowModel(t, i, depth);
      _fitMergedRows(t, r, depth);
      _emitRow(t, r, _RowState(r), ops, 0, y, r.height, depth: depth);
      y += r.height;
    }
    return (ops, y);
  }

  /// Grows the last row of a vertical merge so the merged cell's content fits.
  void _fitMergedRows(_TableState t, _TRow r, int depth) {
    for (final c in r.cells) {
      if (c.rowSpan <= 1) continue;
      var sum = 0.0;
      for (var k = 0; k < c.rowSpan; k++) {
        sum += _rowModel(t, r.index + k, depth).height;
      }
      final need = c.contentH + c.padT + c.padB;
      if (need > sum) {
        _rowModel(t, r.index + c.rowSpan - 1, depth).height += need - sum;
      }
    }
  }

  /// Height of the rows [r] merges over (the unit that must not be split).
  double _unitHeight(_TableState t, _TRow r) {
    var span = 1;
    for (final c in r.cells) {
      span = math.max(span, c.rowSpan);
    }
    var h = 0.0;
    for (var k = 0; k < span; k++) {
      h += _rowModel(t, r.index + k, 0).height;
    }
    return h;
  }

  void _placeTableRow(_TableState t) {
    final r = _rowModel(t, t.row, 0);
    _fitMergedRows(t, r, 0);
    final unit = _unitHeight(t, r);
    var avail = _bottom - _y;

    bool freshPage() => !_pageHasBody || t.onlyHeaders;

    if (unit > avail + 0.01 && !freshPage()) {
      final splittable =
          !r.row.cantSplit &&
          r.cells.every((c) => c.rowSpan == 1) &&
          r.height > 80 &&
          avail >= 36;
      if (!splittable) {
        _tablePageBreak(t);
        avail = _bottom - _y;
      }
    }
    if (r.height <= avail + 0.01 || r.cells.any((c) => c.rowSpan > 1)) {
      _emitRow(t, r, _RowState(r), _page.ops, t.left, _y, r.height, depth: 0);
      _registerRowAnchors(r, _y);
      _y += r.height;
      _pageHasBody = true;
      t.onlyHeaders = false;
      t.row++;
      return;
    }
    // The row is taller than the room left: split it across pages.
    final st = _RowState(r);
    var guard = 0;
    while (!st.done && guard++ < 200) {
      if (_bottom - _y < 24 && !freshPage()) _tablePageBreak(t);
      final room = math.max(24.0, _bottom - _y);
      final used = _emitRow(
        t,
        r,
        st,
        _page.ops,
        t.left,
        _y,
        room,
        depth: 0,
        split: true,
      );
      _registerRowAnchors(r, _y);
      _y += used;
      _pageHasBody = true;
      t.onlyHeaders = false;
      if (!st.done) _tablePageBreak(t);
    }
    t.row++;
  }

  void _registerRowAnchors(_TRow r, double top) {
    for (final c in r.cells) {
      for (final it in c.flow) {
        for (final name in it.source?.bookmarks ?? const <String>[]) {
          anchors.putIfAbsent(name, () => DocAnchor(_page.index, top));
        }
        if (it.notes.isNotEmpty) _addPageNotes(it.notes);
      }
    }
  }

  /// A page break inside a table: repeats the `tblHeader` rows.
  void _tablePageBreak(_TableState t) {
    _advanceColumn();
    t.onlyHeaders = false;
    if (t.headerCount == 0 || t.row < t.headerCount) return;
    for (var i = 0; i < t.headerCount; i++) {
      final h = _rowModel(t, i, 0);
      _emitRow(t, h, _RowState(h), _page.ops, t.left, _y, h.height, depth: 0);
      _y += h.height;
    }
    _pageHasBody = true;
    t.onlyHeaders = true;
  }

  /// Emits (a part of) row [r] at [left], [top] into [ops]. With [split] the
  /// cells show only what fits [height] and resume from [st] on the next call;
  /// returns the height used.
  double _emitRow(
    _TableState t,
    _TRow r,
    _RowState st,
    List<DisplayOp> ops,
    double left,
    double top,
    double height, {
    required int depth,
    bool split = false,
  }) {
    final text = <DisplayOp>[];
    var used = 0.0;
    var allDone = true;
    final spanH = <_TCell, double>{};
    for (final c in r.cells) {
      var h = height;
      if (c.rowSpan > 1 && !split) {
        h = 0;
        for (var k = 0; k < c.rowSpan; k++) {
          h += _rowModel(t, r.index + k, depth).height;
        }
      }
      spanH[c] = h;
    }
    for (final c in r.cells) {
      final cs = st.cells[c]!;
      final x = left + _span(t.widths, 0, c.col);
      final w = _span(t.widths, c.col, c.col + c.span);
      final h = spanH[c]!;
      final firstPart = !cs.started;
      final padTop = firstPart ? c.padT : 2.0;
      var usable = h - padTop - (split ? 0 : c.padB);
      var yOff = 0.0;
      if (!split && cs.item == 0 && cs.line == 0 && usable > c.contentH) {
        yOff = switch (c.cell.verticalAlign) {
          DocVerticalAlign.top => 0,
          DocVerticalAlign.center => (usable - c.contentH) / 2,
          DocVerticalAlign.bottom => usable - c.contentH,
        };
      }
      if (usable < 1) usable = 1;
      final taken = _emitFlow(
        c,
        cs,
        text,
        x + c.padL,
        top + padTop + yOff,
        math.max(1.0, w - c.padL - c.padR),
        usable,
      );
      cs.started = true;
      used = math.max(used, padTop + taken + c.padB);
      if (!cs.done) allDone = false;
    }
    st.done = allDone;
    final partH = split ? (allDone ? math.max(used, 14.0) : height) : height;

    // Backgrounds, then text, then borders.
    final borders = <DisplayBorderOp>[];
    for (final c in r.cells) {
      final x = left + _span(t.widths, 0, c.col);
      final w = _span(t.widths, c.col, c.col + c.span);
      final h = split ? partH : spanH[c]!;
      final abs = ui.Rect.fromLTWH(x, top, w, h);
      if (c.cell.shading != null) ops.add(FillRectOp(abs, c.cell.shading!));
      paintTableBorders(
        borders,
        DocTableLayoutCell(
          cell: c.cell,
          rect: RectD.fromRect(abs),
          row: r.index,
          col: c.col,
          colSpan: c.span,
        ),
        tableBorders: t.table.borders,
        rowCount: t.table.rows.length,
        colCount: t.gridCols,
      );
    }
    ops.addAll(text);
    for (final b in borders) {
      ops.add(FillRectOp(b.rect.toRect(), b.border.color));
    }
    return partH;
  }

  /// Emits the part of [c]'s flow that fits [usable], from [st]; returns the
  /// height taken.
  double _emitFlow(
    _TCell c,
    _CellState st,
    List<DisplayOp> ops,
    double x,
    double y,
    double w,
    double usable,
  ) {
    var cur = 0.0;
    while (st.item < c.flow.length) {
      final it = c.flow[st.item];
      final para = it.para;
      if (para != null) {
        final n = it.lines.length;
        var k = 0;
        var sum = 0.0;
        while (st.line + k < n &&
            cur + sum + it.lines[st.line + k] <= usable + 0.01) {
          sum += it.lines[st.line + k];
          k++;
        }
        if (k == 0) {
          if (cur > 0) break;
          k = 1; // always make progress
          sum = it.lines[st.line];
        }
        if (para.text.isNotEmpty) {
          final whole = st.line == 0 && st.line + k == n;
          ops.add(
            TextOp(
              TextBlock(
                paras: [para],
                clip: true,
                lineRange: whole ? null : LineRange(st.line, st.line + k),
              ),
              ui.Rect.fromLTWH(x, y + cur, w, sum),
            ),
          );
        }
        cur += sum;
        st.line += k;
        if (st.line >= n) {
          st.item++;
          st.line = 0;
        } else {
          break;
        }
      } else {
        if (cur > 0 && cur + it.height > usable + 0.01) break;
        ops.add(
          GroupOp(
            bounds: ui.Rect.fromLTWH(x, y + cur, w, it.height),
            children: it.ops!,
            transform: translationMatrix(x, y + cur),
          ),
        );
        cur += it.height;
        st.item++;
      }
    }
    st.done = st.item >= c.flow.length;
    return cur;
  }

  // --- end of body -----------------------------------------------------------

  void _finishBody() {
    _endnotes();
    _closeRegion();
    _emitNotes();
    _finished = true;
  }

  /// Endnotes follow the last body content, after a separator.
  void _endnotes() {
    if (_endnoteNumber.isEmpty) return;
    final ids = _endnoteNumber.keys.toList()
      ..sort((a, b) => _endnoteNumber[a]!.compareTo(_endnoteNumber[b]!));
    _ensureSpace(36);
    _y += 8;
    _page.ops.add(
      FillRectOp(
        ui.Rect.fromLTWH(
          _sec.contentLeftPt,
          _y,
          math.min(144, _sec.contentWidthPt * 0.4),
          0.5,
        ),
        const ui.Color(0xFF000000),
      ),
    );
    _y += 6;
    for (final id in ids) {
      final note = _endnoteById[id]!;
      var first = true;
      for (final b in note.blocks) {
        if (b is! DocParagraph) continue;
        var runs = b.runs;
        if (first) {
          first = false;
          final base = runs.isNotEmpty
              ? runs.first.style
              : const ComputedRunStyle();
          runs = [
            DocRun(
              text: _roman(_endnoteNumber[id]!),
              style: base.copyWith(vertAlign: VertAlign.superscript),
            ),
            DocRun(text: ' ', style: base),
            ...runs,
          ];
        }
        _paragraph(
          DocParagraph(
            runs: runs,
            pStyleId: b.pStyleId,
            paraStyle: b.paraStyle,
          ),
        );
      }
    }
  }

  /// Settles `NUMPAGES` now that the page count is known: patches the
  /// affected ops and bumps those pages' `revision`. Returns the indices of
  /// the pages that changed. Call once, after [isDone].
  Set<int> finalize() {
    final total = pages.length;
    final changed = <int>{};
    for (final f in _fixups) {
      if (f.page >= pages.length) continue;
      final page = pages[f.page];
      if (f.op >= page.ops.length) continue;
      page.ops[f.op] = f.build(total);
      if (changed.add(f.page)) page.revision++;
    }
    _fixups.clear();
    return changed;
  }
}

class _Fixup {
  _Fixup(this.page, this.op, this.build);
  final int page;
  final int op;
  final TextOp Function(int? total) build;
}

class _TableState {
  _TableState(
    this.table,
    this.widths,
    this.gridCols,
    this.left,
    this.headerCount,
  );

  final DocTable table;
  final List<double> widths;
  final int gridCols;

  /// Left edge of the table in page space.
  final double left;

  /// Leading `tblHeader` rows, repeated on every page of the table.
  final int headerCount;
  final Map<int, _TRow> models = {};
  int row = 0;

  /// True while the page holds nothing of the table but repeated headers.
  bool onlyHeaders = false;
}

/// A measured table row.
class _TRow {
  _TRow(this.row, this.index, this.cells, this.height);

  final DocTableRow row;
  final int index;
  final List<_TCell> cells;
  double height;
}

/// A measured cell: its content as a flow of paragraphs and nested tables.
class _TCell {
  _TCell(
    this.cell,
    this.col,
    this.span,
    this.flow,
    this.contentH, {
    required this.padL,
    required this.padR,
    required this.padT,
    required this.padB,
  });

  final DocTableCell cell;
  final int col;
  final int span;
  final List<_FlowItem> flow;
  final double contentH;
  final double padL;
  final double padR;
  final double padT;
  final double padB;

  /// Rows this cell covers (vertical merge).
  int rowSpan = 1;
}

class _FlowItem {
  _FlowItem.paragraph(
    TextPara p,
    this.lines,
    DocParagraph this.source,
    this.notes,
  ) : para = p,
      ops = null,
      height = 0;
  _FlowItem.nested(this.ops, this.height)
    : para = null,
      lines = const [],
      source = null,
      notes = const [];

  /// Footnotes referenced in the paragraph.
  final List<String> notes;

  final TextPara? para;
  final List<double> lines;
  final DocParagraph? source;
  final List<DisplayOp>? ops;
  final double height;
}

/// How far a row has been placed (it can span pages).
class _RowState {
  _RowState(_TRow r) : cells = {for (final c in r.cells) c: _CellState()};

  final Map<_TCell, _CellState> cells;
  bool done = false;
}

class _CellState {
  int item = 0;
  int line = 0;
  bool started = false;
  bool done = false;
}

sealed class _Item {
  const _Item();
}

class _SegItem extends _Item {
  const _SegItem(this.src);

  /// A paragraph holding just this segment's runs.
  final DocParagraph src;
}

class _ImageItem extends _Item {
  const _ImageItem(this.image);
  final DocImage image;
}

class _ChartItem extends _Item {
  const _ChartItem(this.chart);
  final DocChart chart;
}

class _PageBreakItem extends _Item {
  const _PageBreakItem();
}

class _ColumnBreakItem extends _Item {
  const _ColumnBreakItem();
}

class _TextBoxItem extends _Item {
  const _TextBoxItem(this.box);
  final DocTextBox box;
}

/// A floating object text must go around.
class _Exclusion {
  const _Exclusion(this.rect, this.float);
  final ui.Rect rect;
  final DocFloat float;
}
