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
        _forceNewPage = true;
        _prevParagraph = null;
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

  double get _bottom => _sec.pageHeightPt - _sec.contentBottomPt;

  void _startPage({bool force = false}) {
    _sec = _sectionNow();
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
    _headerFooter();
  }

  void _newPage() => _startPage();

  /// Called before body content is placed: honours a pending section break.
  void _beginContent() {
    if (!_forceNewPage) return;
    if (_pageHasBody) {
      _newPage();
    } else {
      // An empty page can simply take the new section's geometry.
      pages.removeLast();
      _fixups.removeWhere((f) => f.page == _page.index);
      _startPage();
    }
  }

  void _breakPageIfNeeded() {
    if (_pageHasBody || _y > _sec.contentTopPt + 0.5) {
      _newPage();
    } else {
      _y = _sec.contentTopPt;
    }
  }

  void _ensureSpace(double need) {
    if (_y + need > _bottom && _pageHasBody) _newPage();
  }

  // --- headers and footers ---------------------------------------------------

  void _headerFooter() {
    final s = _sec;
    final hdr = s.headerRelId == null ? null : doc.headers[s.headerRelId!];
    final ftr = s.footerRelId == null ? null : doc.footers[s.footerRelId!];
    final number = _page.index + 1;
    if (hdr != null) {
      _bandOp(
        hdr.blocks,
        number,
        top: s.headerDistancePt,
        height: math.max(14, s.contentTopPt - s.headerDistancePt),
        vAlign: TextVAlign.top,
        left: s.contentLeftPt,
        width: s.contentWidthPt,
      );
    }
    if (ftr != null) {
      final h = math.max(14.0, s.contentBottomPt - s.footerDistancePt);
      _bandOp(
        ftr.blocks,
        number,
        top: s.pageHeightPt - s.footerDistancePt - h,
        height: h,
        vAlign: TextVAlign.bottom,
        left: s.contentLeftPt,
        width: s.contentWidthPt,
      );
    }
  }

  void _bandOp(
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
      return TextOp(TextBlock(paras: paras, vAlign: vAlign), rect);
    }

    final op = build(null);
    if (op.block.paras.isEmpty ||
        op.block.paras.every((p) => p.text.trim().isEmpty)) {
      return;
    }
    _page.ops.add(op);
    if (usesTotal) {
      _fixups.add(_Fixup(_page.index, _page.ops.length - 1, build));
    }
  }

  // --- paragraphs ------------------------------------------------------------

  ({TextPara para, bool usesTotal, bool usesPage}) _textPara(
    DocParagraph p, {
    required int pageNumber,
    int? total,
  }) {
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

    final width = _sec.contentWidthPt;
    final left = _sec.contentLeftPt;
    final items = _items(p);
    var sawBreak = false;
    var emitted = false;
    for (final item in items) {
      switch (item) {
        case _PageBreakItem():
          _breakPageIfNeeded();
          sawBreak = true;
        case _SegItem(:final src):
          _placeText(src, left, width);
          emitted = true;
        case _ImageItem(:final image):
          _placeImage(image, left + p.paraStyle.indentLeftPt);
          emitted = true;
        case _ChartItem(:final chart):
          _placeChart(chart, left + p.paraStyle.indentLeftPt);
          emitted = true;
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
          FillRectOp(ui.Rect.fromLTWH(left, _y, width, borderW), borderColor),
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
      if (run.brKind == DocBreakKind.page) {
        if (group.any((r) => r.hasContent)) flush();
        group = <DocRun>[];
        items.add(const _PageBreakItem());
      } else if (run.image != null || run.chart != null) {
        if (group.any((r) => r.hasContent)) flush();
        group = <DocRun>[];
        items.add(
          run.chart != null ? _ChartItem(run.chart!) : _ImageItem(run.image!),
        );
      } else {
        group.add(run);
      }
    }
    if (group.any((r) => r.hasContent)) {
      flush();
    } else if (items.isEmpty) {
      flush(force: true); // an empty paragraph still takes a line
    }
    return items;
  }

  void _placeText(DocParagraph src, double left, double width) {
    var builtFor = _page.index + 1;
    var built = _textPara(src, pageNumber: builtFor);
    var para = built.para;
    final heights = _measure(para, width);
    final n = heights.length;
    var i = 0;
    while (i < n) {
      final avail = _bottom - _y;
      var k = 0;
      var sum = 0.0;
      while (i + k < n && sum + heights[i + k] <= avail + 0.01) {
        sum += heights[i + k];
        k++;
      }
      if (k == 0) {
        if (_pageHasBody) {
          _newPage();
          continue;
        }
        k = 1;
        sum = heights[i];
      }
      // Orphan: do not leave a single first line at the bottom.
      if (i == 0 && k == 1 && n > 1 && _pageHasBody) {
        _newPage();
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
      final box = ui.Rect.fromLTWH(left, _y, width, sum);
      _page.ops.add(
        TextOp(
          TextBlock(
            paras: [para],
            lineRange: whole ? null : LineRange(i, i + k),
          ),
          box,
        ),
      );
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
      if (i < n) _newPage();
    }
  }

  void _placeImage(DocImage img, double x) {
    var w = img.widthPt, h = img.heightPt;
    final maxH = _sec.contentHeightPt;
    if (h > maxH && maxH > 0) {
      w = w * maxH / h;
      h = maxH;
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

  // --- tables ----------------------------------------------------------------

  void _beginTable(DocTable table) {
    _beginContent();
    _prevParagraph = null;
    final widths = const DocxTableLayout().resolveColumnWidths(
      table,
      _sec.contentWidthPt,
    );
    var maxCol = 0;
    for (final row in table.rows) {
      var n = 0;
      for (final c in row.cells) {
        n += c.gridSpan;
      }
      maxCol = math.max(maxCol, n);
    }
    _table = _TableState(table, widths, maxCol);
    if (widths.isEmpty || table.rows.isEmpty) {
      _table = null;
      _bi++;
    }
  }

  /// Places rows until the budget is spent. Returns true when done.
  bool _tableRows(_TableState t, Stopwatch sw, Duration budget) {
    final table = t.table;
    while (t.row < table.rows.length) {
      _placeRow(t, t.row);
      t.row++;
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

  void _placeRow(_TableState t, int rowIndex) {
    final table = t.table;
    final row = table.rows[rowIndex];
    final widths = t.widths;
    final gridCols = widths.length;
    final left = _sec.contentLeftPt;

    // Cells of the row with their column spans.
    final cells = <_RowCell>[];
    var col = 0;
    for (final cell in row.cells) {
      if (col >= gridCols) break;
      final span = cell.gridSpan.clamp(1, gridCols - col);
      if (cell.vMerge != DocVMerge.continue_) {
        cells.add(_RowCell(cell, col, span));
      }
      col += span;
    }

    // Measure content.
    var rowH = math.max(14.0, row.heightPt ?? 0);
    final prepared = <(_RowCell, List<TextPara>, double)>[];
    for (final rc in cells) {
      final w = _span(widths, rc.col, rc.col + rc.span);
      final inner = math.max(1.0, w <= 8 ? w : w - 8);
      final paras = <TextPara>[];
      var h = 0.0;
      for (final b in rc.cell.blocks) {
        if (b is! DocParagraph) continue;
        final r = _textPara(b, pageNumber: _page.index + 1);
        paras.add(r.para);
        h += _measure(r.para, inner).fold<double>(0, (a, v) => a + v);
      }
      prepared.add((rc, paras, h));
      rowH = math.max(rowH, h + 8);
    }

    if (_y + rowH > _bottom && _pageHasBody) _newPage();
    final top = _y;
    for (final rc in cells) {
      for (final b in rc.cell.blocks) {
        if (b is! DocParagraph) continue;
        for (final name in b.bookmarks) {
          anchors.putIfAbsent(name, () => DocAnchor(_page.index, top));
        }
      }
    }
    final inRow = <DocTableLayoutCell>[];
    for (final (rc, paras, _) in prepared) {
      final x = left + _span(widths, 0, rc.col);
      final w = _span(widths, rc.col, rc.col + rc.span);
      final abs = ui.Rect.fromLTWH(x, top, w, rowH);
      if (rc.cell.shading != null) {
        _page.ops.add(FillRectOp(abs, rc.cell.shading!));
      }
      final textPas = [
        for (final p in paras)
          if (p.text.isNotEmpty) p,
      ];
      if (textPas.isNotEmpty) {
        final inner = abs.deflate(abs.width <= 8 ? 0 : 4);
        _page.ops.add(
          TextOp(
            TextBlock(
              paras: textPas,
              clip: true,
              vAlign: switch (rc.cell.verticalAlign) {
                DocVerticalAlign.top => TextVAlign.top,
                DocVerticalAlign.center => TextVAlign.middle,
                DocVerticalAlign.bottom => TextVAlign.bottom,
              },
            ),
            ui.Rect.fromLTWH(
              inner.left,
              abs.top + 4,
              inner.width,
              math.max(1.0, rowH - 8),
            ),
          ),
        );
      }
      inRow.add(
        DocTableLayoutCell(
          cell: rc.cell,
          rect: RectD.fromRect(abs),
          row: rowIndex,
          col: rc.col,
          colSpan: rc.span,
        ),
      );
    }
    final borders = <DisplayBorderOp>[];
    for (final placement in inRow) {
      paintTableBorders(
        borders,
        placement,
        tableBorders: table.borders,
        rowCount: table.rows.length,
        colCount: t.maxCol,
      );
    }
    for (final b in borders) {
      _page.ops.add(FillRectOp(b.rect.toRect(), b.border.color));
    }
    _pageHasBody = true;
    _y = top + rowH;
  }

  // --- end of body -----------------------------------------------------------

  void _finishBody() {
    _footnotes();
    _finished = true;
  }

  void _footnotes() {
    if (doc.footnotes.isEmpty) return;
    final paras = <TextPara>[];
    for (final fn in doc.footnotes) {
      for (final b in fn.blocks) {
        if (b is! DocParagraph) continue;
        final r = _textPara(b, pageNumber: _page.index + 1);
        if (r.para.text.trim().isEmpty) continue;
        final label = '${fn.id}. ';
        paras.add(
          TextPara(
            text: '$label${r.para.text}',
            runs: [
              StyledRun(
                start: 0,
                end: label.length + r.para.text.length,
                style: ComputedRunStyle(
                  fontFamily: r.para.firstStyle.fontFamily,
                  fontSizePt: 9,
                  color: r.para.firstStyle.color,
                ),
              ),
            ],
            style: const ComputedParaStyle(lineSpacingMultiple: 1.1),
          ),
        );
      }
    }
    if (paras.isEmpty) return;
    final w = _sec.contentWidthPt;
    var h = 0.0;
    for (final p in paras) {
      h += _measure(p, w).fold<double>(0, (a, v) => a + v);
    }
    h = math.min(h, _sec.contentHeightPt);
    if (_y + h > _bottom && _pageHasBody) _newPage();
    _page.ops.add(
      TextOp(
        TextBlock(paras: paras, vAlign: TextVAlign.bottom),
        ui.Rect.fromLTWH(_sec.contentLeftPt, _bottom - h, w, h),
      ),
    );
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
  _TableState(this.table, this.widths, this.maxCol);
  final DocTable table;
  final List<double> widths;
  final int maxCol;
  int row = 0;
}

class _RowCell {
  _RowCell(this.cell, this.col, this.span);
  final DocTableCell cell;
  final int col;
  final int span;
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
