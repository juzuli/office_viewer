import 'dart:ui' show TextAlign;

import 'package:xml/xml.dart';

import '../limits.dart';
import '../model/style.dart';
import '../ooxml/docx/docx_model.dart';
import '../ooxml/docx/docx_numbering.dart';
import '../ooxml/docx/docx_styles.dart';
import '../ooxml/theme/theme.dart';
import 'odf_common.dart';
import 'odf_package.dart';
import 'odf_styles.dart';

/// Maps an OpenDocument text document (`.odt`) to the [DocxDocument] IR, so it
/// is paginated and painted like a DOCX.
///
/// Supported: paragraphs and headings (`pStyleId` is `Heading1`..`Heading9`
/// from `text:outline-level`, so outline code can find them), spans with
/// automatic and common text styles (bold, italic, underline, strike, size,
/// colour, font, text transform), `text:s` / `text:tab` / `text:line-break`
/// with ODF whitespace collapsing, lists (bullets and numbers, nesting,
/// `text:start-value`, `continue-numbering`), tables with column and row
/// spans, cell fills, borders and vertical alignment, inline images from the
/// package, hyperlinks (`xlink:href`, `#bookmark`), page and column breaks
/// (`fo:break-before/after`), master pages (page size, margins, headers and
/// footers, a new section whenever a paragraph style names another master
/// page), `PAGE`/`NUMPAGES` fields, text-box frames (their paragraphs follow
/// the anchor paragraph) and sections / indexes (their bodies).
///
/// Not read: annotations, floating image wrap, charts and embedded objects,
/// change tracking marks (both versions' text show). Each kind is counted in
/// the document's warnings.
class OdtConverter {
  OdtConverter(this.package, {ResourceLimits? limits})
    : limits = limits ?? package.limits;

  final OdfPackage package;
  final ResourceLimits limits;

  final List<String> _warnings = [];
  final Set<String> _warned = {};

  late final OdfStyles _content = OdfStyles.build(
    common: package.styles,
    auto: package.content,
  );
  late final OdfStyles _master = OdfStyles.build(
    common: package.styles,
    auto: package.styles ?? package.content,
  );

  // Body state.
  final List<DocBodyBlock> _body = [];
  final List<DocSection> _sections = [];
  final Map<String, DocHeaderFooter> _headers = {};
  final Map<String, DocHeaderFooter> _footers = {};
  final List<DocFootnote> _footnotes = [];
  final List<DocFootnote> _endnotes = [];
  var _noteSeq = 0;
  bool _nextContinuous = false;
  String? _currentMaster;
  bool _pageBreakPending = false;
  var _cells = 0;
  var _listIds = 0;

  void _warnOnce(String message) {
    if (_warned.add(message)) _warnings.add(message);
  }

  DocxDocument convert() {
    final theme = OfficeTheme.defaults;
    final text = package.bodyElement;
    _currentMaster = _content.masterOrder.isNotEmpty
        ? _content.masterOrder.first
        : (_master.masterOrder.isNotEmpty ? _master.masterOrder.first : null);
    if (text != null) {
      _blocks(_content, text, _body, null);
    }
    if (_body.isEmpty) {
      _body.add(
        DocParagraph(
          runs: [DocRun(style: _defaultRun(_content))],
          paraStyle: const ComputedParaStyle(),
        ),
      );
    }
    _sections.add(_sectionFor(_currentMaster));
    _fixSectionBreaks();
    return DocxDocument(
      body: _body,
      sections: _sections,
      styles: DocxStyleSheet.empty(theme),
      numbering: DocxNumbering.empty,
      theme: theme,
      headers: _headers,
      footers: _footers,
      footnotes: _footnotes,
      endnotes: _endnotes,
      warnings: List.unmodifiable(_warnings),
    );
  }

  // ---- blocks -------------------------------------------------------------

  void _blocks(
    OdfStyles styles,
    XmlElement parent,
    List<DocBodyBlock> out,
    _ListCtx? list,
  ) {
    for (final e in oKids(parent)) {
      switch (e.name.local) {
        case 'p':
          _paragraph(styles, e, out, list, heading: false);
        case 'h':
          _paragraph(styles, e, out, list, heading: true);
        case 'list':
          _list(styles, e, out, list, 1);
        case 'table':
          _noteMaster(styles, oAttr(e, 'style-name'), table: true);
          final t = _table(styles, e);
          if (t != null) out.add(t);
        case 'section':
        case 'index-body':
        case 'index-title':
        case 'table-of-content':
        case 'illustration-index':
        case 'table-index':
        case 'object-index':
        case 'user-index':
        case 'alphabetical-index':
        case 'bibliography':
          final body =
              e.name.local.endsWith('index') ||
                  e.name.local == 'table-of-content' ||
                  e.name.local == 'bibliography'
              ? (oKid(e, 'index-body') ?? e)
              : e;
          final cols = e.name.local == 'section' && identical(out, _body)
              ? _sectionColumns(styles, e)
              : null;
          if (cols == null) {
            _blocks(styles, body, out, list);
          } else {
            // Columns apply to a continuous section of their own.
            if (_body.isNotEmpty) {
              _sections.add(_sectionFor(_currentMaster));
              _body.add(DocSectionBreak(_sections.last));
            }
            _nextContinuous = true;
            _blocks(styles, body, out, list);
            _sections.add(_sectionFor(_currentMaster, columns: cols));
            _body.add(DocSectionBreak(_sections.last));
            _nextContinuous = true;
          }
        case 'soft-page-break' ||
            'tracked-changes' ||
            'sequence-decls' ||
            'variable-decls' ||
            'user-field-decls' ||
            'user-field-decl' ||
            'dde-connection-decls' ||
            'alphabetical-index-auto-mark-file' ||
            'forms':
          break;
        case 'frame':
          _frameBlock(styles, e, out);
        case 'region-left' || 'region-center' || 'region-right':
          _blocks(styles, e, out, list);
        default:
          break;
      }
    }
  }

  void _frameBlock(OdfStyles styles, XmlElement frame, List<DocBodyBlock> out) {
    final extra = <DocBodyBlock>[];
    final run = _frameRun(styles, frame, extra);
    if (run != null) {
      out.add(DocParagraph(runs: [run], paraStyle: const ComputedParaStyle()));
    }
    out.addAll(extra);
  }

  // ---- paragraphs -----------------------------------------------------------

  /// Records the master page change a paragraph or table style asks for: a
  /// section break before it.
  void _noteMaster(OdfStyles styles, String? styleName, {bool table = false}) {
    final String? m;
    if (table) {
      final st = styles.find('table', styleName);
      m = st?.masterPage;
    } else {
      m = styles.masterPageOf(styleName);
    }
    if (m == null || m.isEmpty) return;
    if (_body.isEmpty && _currentMaster != m) {
      _currentMaster = m;
      return;
    }
    if (_body.isEmpty) return;
    _sections.add(_sectionFor(_currentMaster));
    _body.add(DocSectionBreak(_sections.last));
    _currentMaster = m;
    _pageBreakPending = false;
  }

  void _paragraph(
    OdfStyles styles,
    XmlElement p,
    List<DocBodyBlock> out,
    _ListCtx? list, {
    required bool heading,
    _ItemLabel? label,
  }) {
    final styleName = oAttr(p, 'style-name');
    if (identical(out, _body)) _noteMaster(styles, styleName);
    final resolved = styles.resolve('paragraph', styleName);
    final props = resolved.paragraph;
    final baseText = Map<String, String>.of(resolved.text);

    final level = heading
        ? (int.tryParse(oAttr(p, 'outline-level') ?? '') ??
                  resolved.style?.defaultOutlineLevel ??
                  1)
              .clamp(1, 9)
        : 0;

    final acc = _RunAcc(this, styles);
    final hoisted = <DocBodyBlock>[];
    acc.inline(p, baseText, null, hoisted);
    acc.finish();

    var para = _paraStyle(props, baseText);
    if (label != null) {
      para = ComputedParaStyle(
        alignment: para.alignment,
        lineSpacingMultiple: para.lineSpacingMultiple,
        lineSpacingExactPt: para.lineSpacingExactPt,
        spaceBeforePt: para.spaceBeforePt,
        spaceAfterPt: para.spaceAfterPt,
        indentLeftPt: label.leftPt,
        indentRightPt: para.indentRightPt,
        indentFirstPt: label.firstPt,
        borderBottomColor: para.borderBottomColor,
        borderBottomWidthPt: para.borderBottomWidthPt,
        borderBottomSpacePt: para.borderBottomSpacePt,
        tabs: para.tabs,
        rtl: para.rtl,
      );
    }
    final breakBefore = props['break-before'] == 'page' || _pageBreakPending;
    _pageBreakPending = props['break-after'] == 'page';

    final runs = acc.runs.isEmpty
        ? [DocRun(style: _runStyle(baseText, _defaultRun(styles)))]
        : acc.runs;
    out.add(
      DocParagraph(
        runs: runs,
        pStyleId: heading ? 'Heading$level' : styleName,
        paraStyle: para,
        numId: label?.numId,
        ilvl: label?.ilvl,
        pageBreakBefore: breakBefore && !(out.isEmpty && identical(out, _body)),
        isList: label?.text != null,
        listLabel: label?.text,
      ),
    );
    out.addAll(hoisted);
  }

  ComputedParaStyle _paraStyle(
    Map<String, String> p,
    Map<String, String> text,
  ) {
    final wm = p['writing-mode'];
    final rtl = wm == 'rl-tb' || wm == 'rl' || wm == 'tb-rl';
    // `start`/`end` follow the paragraph direction; `left`/`right` do not.
    TextAlign align = rtl ? TextAlign.right : TextAlign.left;
    switch (p['text-align']) {
      case 'center':
        align = TextAlign.center;
      case 'end':
        align = rtl ? TextAlign.left : TextAlign.right;
      case 'right':
        align = TextAlign.right;
      case 'left':
        align = TextAlign.left;
      case 'justify':
        align = TextAlign.justify;
    }
    var multiple = 1.15;
    double? exact;
    final lh = p['line-height'];
    if (lh != null) {
      final pct = oPercent(lh);
      if (pct != null) {
        multiple = 1.15 * pct;
      } else {
        exact = oLength(lh);
      }
    }
    final atLeast = oLength(p['line-height-at-least']);
    if (exact == null && atLeast != null && atLeast > 0) exact = atLeast;
    final border = oBorder(p['border-bottom'] ?? p['border']);
    return ComputedParaStyle(
      alignment: align,
      lineSpacingMultiple: multiple,
      lineSpacingExactPt: exact,
      spaceBeforePt: oLength(p['margin-top']) ?? 0,
      spaceAfterPt: oLength(p['margin-bottom']) ?? 0,
      indentLeftPt: oLength(p['margin-left']) ?? 0,
      indentRightPt: oLength(p['margin-right']) ?? 0,
      indentFirstPt: oLength(p['text-indent']) ?? 0,
      borderBottomColor: border?.color,
      borderBottomWidthPt: border?.widthPt ?? 0,
      borderBottomSpacePt: oLength(p['padding-bottom']) ?? 0,
      tabs: _tabStops(p['@tabs']),
      rtl: rtl,
    );
  }

  /// Decodes the `@tabs` entry [OdfStyle.readProperties] stores.
  List<TabStop> _tabStops(String? encoded) {
    if (encoded == null || encoded.isEmpty) return const [];
    final out = <TabStop>[];
    for (final entry in encoded.split(';')) {
      final f = entry.split(':');
      final pos = oLength(f[0]);
      if (pos == null) continue;
      final align = switch (f.length > 1 ? f[1] : 'left') {
        'center' => TabAlign.center,
        'right' => TabAlign.right,
        _ => TabAlign.left,
      };
      final leader = f.length > 2 ? f[2] : '';
      out.add(
        TabStop(pos, align, switch (leader) {
          '.' || 'dotted' => TabLeader.dot,
          '-' || 'dash' || 'long-dash' || 'dot-dash' => TabLeader.hyphen,
          '_' || 'solid' => TabLeader.underscore,
          _ => TabLeader.none,
        }),
      );
    }
    out.sort((a, b) => a.posPt.compareTo(b.posPt));
    return out;
  }

  /// The columns a `text:section` asks for, or null for one column.
  DocColumns? _sectionColumns(OdfStyles styles, XmlElement section) {
    final enc = styles
        .find('section', oAttr(section, 'style-name'))
        ?.section['@columns'];
    if (enc == null) return null;
    final f = enc.split(':');
    final n = int.tryParse(f[0]) ?? 1;
    if (n < 2) return null;
    return DocColumns(
      count: n,
      spacingPt: (f.length > 1 ? oLength(f[1]) : null) ?? 18,
      separator: f.length > 2 && f[2] == '1',
    );
  }

  // ---- text styles ----------------------------------------------------------

  static const double _defaultSizePt = 12;

  final Map<OdfStyles, ComputedRunStyle> _defaultRuns = {};

  ComputedRunStyle _defaultRun(OdfStyles styles) =>
      _defaultRuns[styles] ??= _runStyle(
        styles.resolve('paragraph', null).text,
        const ComputedRunStyle(
          fontFamily: 'Liberation Serif',
          fontSizePt: _defaultSizePt,
        ),
        styles: styles,
      );

  ComputedRunStyle _runStyle(
    Map<String, String> t,
    ComputedRunStyle base, {
    OdfStyles? styles,
  }) {
    final reg = styles ?? _content;
    var size = base.fontSizePt;
    final fs = t['font-size'];
    if (fs != null) {
      final pct = oPercent(fs);
      size = pct != null ? base.fontSizePt * pct : (oLength(fs) ?? size);
    }
    final weight = t['font-weight'];
    final bold = weight == null
        ? base.bold
        : (weight == 'bold' || (int.tryParse(weight) ?? 0) >= 600);
    final fstyle = t['font-style'];
    final italic = fstyle == null
        ? base.italic
        : (fstyle == 'italic' || fstyle == 'oblique');
    final ul = t['text-underline-style'];
    final underline = ul == null ? base.underline : ul != 'none';
    final st = t['text-line-through-style'];
    final strike = st == null ? base.strike : st != 'none';
    final dstrike = t['text-line-through-type'] == 'double'
        ? (st != null && st != 'none')
        : base.doubleStrike;
    final color = oColor(t['color']) ?? base.color;
    // `fo:background-color` on a text style is a highlight.
    final bg = t['background-color'];
    final highlight = bg == null
        ? base.highlight
        : (bg == 'transparent' ? null : oColor(bg));
    final spacing = t['letter-spacing'];
    final spacingPt = spacing == null
        ? base.letterSpacingPt
        : (spacing == 'normal' ? 0.0 : (oLength(spacing) ?? 0.0));
    final variant = t['font-variant'];
    final smallCaps = variant == null
        ? base.smallCaps
        : variant == 'small-caps';
    // `style:text-position`: "super 58%", "sub", "33% 58%", "-33%".
    var vert = base.vertAlign;
    final pos = t['text-position'];
    if (pos != null) {
      final head = pos.trim().split(RegExp(r'\s+')).first;
      if (head == 'super') {
        vert = VertAlign.superscript;
      } else if (head == 'sub') {
        vert = VertAlign.subscript;
      } else {
        final pct = double.tryParse(head.replaceAll('%', ''));
        vert = pct == null || pct == 0
            ? VertAlign.baseline
            : (pct > 0 ? VertAlign.superscript : VertAlign.subscript);
      }
    }
    return ComputedRunStyle(
      fontFamily: reg.fontFamily(t) ?? base.fontFamily,
      fontSizePt: size,
      bold: bold,
      italic: italic,
      underline: underline,
      strike: strike,
      doubleStrike: dstrike,
      color: color,
      highlight: highlight,
      letterSpacingPt: spacingPt,
      smallCaps: smallCaps,
      vertAlign: vert,
    );
  }

  // ---- lists ----------------------------------------------------------------

  final Map<String, List<int>> _counters = {};

  void _list(
    OdfStyles styles,
    XmlElement list,
    List<DocBodyBlock> out,
    _ListCtx? parent,
    int requestedLevel,
  ) {
    final level = requestedLevel > 9 ? 9 : requestedLevel;
    final ownStyle = oAttr(list, 'style-name');
    final styleName = ownStyle ?? parent?.styleName;
    final ctx = parent == null
        ? _ListCtx(
            styleName: styleName,
            numId: ++_listIds,
            keyName: styleName ?? '',
          )
        : _ListCtx(
            styleName: styleName,
            numId: parent.numId,
            keyName: parent.keyName,
          );
    if (parent == null) {
      final key = ctx.keyName;
      if (oAttr(list, 'continue-numbering') != 'true' ||
          !_counters.containsKey(key)) {
        _counters[key] = List<int>.filled(10, 0);
      }
    }
    final counters = _counters[ctx.keyName] ??= List<int>.filled(10, 0);
    final levels = styleName == null
        ? const <OdfListLevel>[]
        : (styles.lists[styleName] ?? const <OdfListLevel>[]);
    OdfListLevel? levelStyle(int l) {
      for (final s in levels) {
        if (s.level == l) return s;
      }
      return null;
    }

    for (final item in oKids(list)) {
      final kind = item.name.local;
      if (kind != 'list-item' && kind != 'list-header') continue;
      final ls =
          levelStyle(level) ??
          OdfListLevel(
            level: level,
            bullet: styleName == null || !styles.lists.containsKey(styleName),
            marginLeftPt: 18.0 * level,
            indentPt: -18,
          );
      String? labelText;
      if (kind == 'list-item') {
        final start = int.tryParse(oAttr(item, 'start-value') ?? '');
        counters[level] =
            start ?? (counters[level] == 0 ? ls.start : counters[level] + 1);
        for (var i = level + 1; i < counters.length; i++) {
          counters[i] = 0;
        }
        labelText = _label(ls, levels, counters, level);
      }
      var first = true;
      for (final c in oKids(item)) {
        switch (c.name.local) {
          case 'p' || 'h':
            final lab = _ItemLabel(
              numId: ctx.numId,
              ilvl: level - 1,
              text: first ? labelText : null,
              leftPt: ls.marginLeftPt,
              firstPt: first ? ls.indentPt : 0,
            );
            _paragraph(
              styles,
              c,
              out,
              ctx,
              heading: c.name.local == 'h',
              label: lab,
            );
            first = false;
          case 'list':
            _list(styles, c, out, ctx, level + 1);
          default:
            break;
        }
      }
    }
  }

  String _label(
    OdfListLevel ls,
    List<OdfListLevel> levels,
    List<int> counters,
    int level,
  ) {
    if (ls.bullet) return ls.bulletChar;
    final parts = <String>[];
    final from = (level - ls.displayLevels + 1).clamp(1, level);
    for (var l = from; l <= level; l++) {
      OdfListLevel? lv;
      for (final s in levels) {
        if (s.level == l) lv = s;
      }
      parts.add(
        _formatNumber(
          counters[l] == 0 ? 1 : counters[l],
          lv?.numFormat ?? ls.numFormat,
        ),
      );
    }
    return '${ls.prefix}${parts.join('.')}${ls.suffix}';
  }

  static String _formatNumber(int n, String fmt) {
    switch (fmt) {
      case 'a':
        return _letters(n, false);
      case 'A':
        return _letters(n, true);
      case 'i':
        return _roman(n).toLowerCase();
      case 'I':
        return _roman(n);
      case '':
        return '';
      default:
        return '$n';
    }
  }

  static String _letters(int n, bool upper) {
    var v = n <= 0 ? 1 : n;
    final sb = StringBuffer();
    while (v > 0) {
      v--;
      sb.writeCharCode((upper ? 65 : 97) + v % 26);
      v ~/= 26;
    }
    return sb.toString().split('').reversed.join();
  }

  static String _roman(int n) {
    if (n <= 0 || n > 3999) return '$n';
    const pairs = [
      (1000, 'M'), (900, 'CM'), (500, 'D'), (400, 'CD'), (100, 'C'), //
      (90, 'XC'), (50, 'L'), (40, 'XL'), (10, 'X'), (9, 'IX'), (5, 'V'),
      (4, 'IV'), (1, 'I'),
    ];
    var v = n;
    final sb = StringBuffer();
    for (final (d, s) in pairs) {
      while (v >= d) {
        sb.write(s);
        v -= d;
      }
    }
    return sb.toString();
  }

  // ---- tables ---------------------------------------------------------------

  static const int _maxColumns = 1024;
  static const int _maxRepeatedRows = 1000;

  DocTable? _table(OdfStyles styles, XmlElement table) {
    final widths = <double>[];
    final colStyles = <String?>[];
    void columns(XmlElement e) {
      for (final c in oKids(e)) {
        switch (c.name.local) {
          case 'table-column':
            final rep =
                (int.tryParse(oAttr(c, 'number-columns-repeated') ?? '') ?? 1)
                    .clamp(1, _maxColumns);
            final st = oAttr(c, 'style-name');
            final w = oLength(
              styles.find('table-column', st)?.column['column-width'],
            );
            for (var i = 0; i < rep && widths.length < _maxColumns; i++) {
              widths.add(w ?? 0);
              colStyles.add(st);
            }
          case 'table-column-group' ||
              'table-header-columns' ||
              'table-columns':
            columns(c);
        }
      }
    }

    columns(table);
    final rows = <DocTableRow>[];
    final pending = <_Pending?>[];
    var inHeader = false;
    void rowGroup(XmlElement e) {
      for (final r in oKids(e)) {
        switch (r.name.local) {
          case 'table-row':
            final rep =
                (int.tryParse(oAttr(r, 'number-rows-repeated') ?? '') ?? 1)
                    .clamp(1, _maxRepeatedRows);
            final built = _row(styles, r, widths, pending, header: inHeader);
            // Repeated rows exist in tables for identical rows; an empty
            // repeated tail has no cells and costs nothing.
            final times = _rowHasContent(built) ? rep : rep.clamp(1, 20);
            for (var i = 0; i < times; i++) {
              rows.add(
                i == 0
                    ? built
                    : _row(styles, r, widths, pending, header: inHeader),
              );
            }
          case 'table-header-rows':
            final saved = inHeader;
            inHeader = true;
            rowGroup(r);
            inHeader = saved;
          case 'table-row-group' || 'table-rows':
            rowGroup(r);
        }
      }
    }

    rowGroup(table);
    if (rows.isEmpty) return null;
    // Column widths that were never declared share what is left evenly.
    final known = widths.where((w) => w > 0).toList();
    if (known.length != widths.length && widths.isNotEmpty) {
      final avg = known.isEmpty
          ? 72.0
          : known.reduce((a, b) => a + b) / known.length;
      for (var i = 0; i < widths.length; i++) {
        if (widths[i] <= 0) widths[i] = avg;
      }
    }
    return DocTable(
      rows: rows,
      columnWidthsPt: widths,
      // LibreOffice's default cell padding is about 0.1 cm.
      cellMargins: const DocCellMargins(
        left: 2.8,
        right: 2.8,
        top: 1.4,
        bottom: 1.4,
      ),
    );
  }

  static bool _rowHasContent(DocTableRow row) {
    for (final c in row.cells) {
      for (final b in c.blocks) {
        if (b is DocTable) return true;
        if (b is DocParagraph) {
          for (final r in b.runs) {
            if (r.text.isNotEmpty || r.image != null) return true;
          }
        }
      }
    }
    return false;
  }

  DocTableRow _row(
    OdfStyles styles,
    XmlElement row,
    List<double> widths,
    List<_Pending?> pending, {
    bool header = false,
  }) {
    final cells = <DocTableCell>[];
    var col = 0;
    var skip = 0;
    final rowStyle = styles.find('table-row', oAttr(row, 'style-name'));
    final height = oLength(
      rowStyle?.row['row-height'] ?? rowStyle?.row['min-row-height'],
    );
    for (final c in oKids(row)) {
      final kind = c.name.local;
      if (kind != 'table-cell' && kind != 'covered-table-cell') continue;
      var rep = (int.tryParse(oAttr(c, 'number-columns-repeated') ?? '') ?? 1)
          .clamp(1, _maxColumns);
      // A repeat can not reach past the columns the table declares.
      if (widths.isNotEmpty && col + rep > widths.length) {
        rep = (widths.length - col).clamp(1, rep);
      }
      for (var r = 0; r < rep; r++) {
        if (skip > 0) {
          skip--;
          continue;
        }
        while (pending.length <= col) {
          pending.add(null);
        }
        final p = pending[col];
        if (p != null && p.remaining > 0) {
          cells.add(
            DocTableCell(
              blocks: const [],
              gridSpan: p.colSpan,
              vMerge: DocVMerge.continue_,
            ),
          );
          for (var k = 0; k < p.colSpan; k++) {
            if (col + k < pending.length) pending[col + k]?.remaining--;
          }
          col += p.colSpan;
          skip = p.colSpan - 1;
          continue;
        }
        if (kind == 'covered-table-cell') {
          col++;
          continue;
        }
        _cells++;
        if (_cells > limits.maxTableCells) {
          throw limitBreach(
            'maxTableCells',
            _cells,
            limits.maxTableCells,
            'The document',
          );
        }
        final cs = (int.tryParse(oAttr(c, 'number-columns-spanned') ?? '') ?? 1)
            .clamp(1, _maxColumns);
        final rs = (int.tryParse(oAttr(c, 'number-rows-spanned') ?? '') ?? 1)
            .clamp(1, _maxRepeatedRows);
        final blocks = <DocBodyBlock>[];
        _blocks(styles, c, blocks, null);
        if (blocks.isEmpty) {
          blocks.add(DocParagraph(runs: [DocRun(style: _defaultRun(styles))]));
        }
        final cell = styles.resolve('table-cell', oAttr(c, 'style-name')).cell;
        final shade = oColor(cell['background-color']);
        DocBorder? b(String side) {
          final v = oBorder(cell['border-$side'] ?? cell['border']);
          return v == null
              ? null
              : DocBorder(color: v.color, widthPt: v.widthPt);
        }

        cells.add(
          DocTableCell(
            blocks: blocks,
            gridSpan: cs,
            vMerge: rs > 1 ? DocVMerge.restart : DocVMerge.none,
            widthPt: _spanWidth(widths, col, cs),
            shading: shade,
            borders: DocCellBorders(
              top: b('top'),
              left: b('left'),
              bottom: b('bottom'),
              right: b('right'),
            ),
            verticalAlign: switch (cell['vertical-align']) {
              'middle' => DocVerticalAlign.center,
              'bottom' => DocVerticalAlign.bottom,
              _ => DocVerticalAlign.top,
            },
            margins: _cellPadding(cell),
          ),
        );
        if (rs > 1) {
          while (pending.length < col + cs) {
            pending.add(null);
          }
          for (var k = 0; k < cs; k++) {
            pending[col + k] = _Pending(rs - 1, cs);
          }
        }
        col += cs;
        skip = cs - 1;
      }
    }
    return DocTableRow(cells: cells, heightPt: height, isHeader: header);
  }

  /// `fo:padding` and its sides on a cell style.
  static DocCellMargins? _cellPadding(Map<String, String> cell) {
    final all = oLength(cell['padding']);
    final l = oLength(cell['padding-left']) ?? all;
    final r = oLength(cell['padding-right']) ?? all;
    final t = oLength(cell['padding-top']) ?? all;
    final b = oLength(cell['padding-bottom']) ?? all;
    if (l == null && r == null && t == null && b == null) return null;
    return DocCellMargins(left: l, right: r, top: t, bottom: b);
  }

  static double? _spanWidth(List<double> widths, int col, int span) {
    if (col >= widths.length) return null;
    var w = 0.0;
    for (var i = col; i < col + span && i < widths.length; i++) {
      w += widths[i];
    }
    return w > 0 ? w : null;
  }

  // ---- images and frames ----------------------------------------------------

  DocRun? _frameRun(
    OdfStyles styles,
    XmlElement frame,
    List<DocBodyBlock> hoist,
  ) {
    final width = oLength(oAttr(frame, 'width')) ?? 0;
    final height = oLength(oAttr(frame, 'height')) ?? 0;
    for (final c in oKids(frame)) {
      switch (c.name.local) {
        case 'image':
          final href = oAttr(c, 'href');
          final path = href != null && package.zip.contains(href) ? href : null;
          if (path == null) {
            _warnOnce('Images that are not stored in the file are not shown.');
          }
          return DocRun(
            image: DocImage(
              placement: DocImagePlacement.inline,
              widthPt: width > 0 ? width : 72,
              heightPt: height > 0 ? height : 72,
              imagePath: path,
            ),
          );
        case 'text-box':
          _blocks(styles, c, hoist, null);
          return null;
        case 'object' ||
            'object-ole' ||
            'plugin' ||
            'applet' ||
            'floating-frame':
          _warnOnce('Embedded objects and charts are not shown.');
          return null;
      }
    }
    return null;
  }

  // ---- sections and headers/footers ----------------------------------------

  DocSection _sectionFor(String? masterName, {DocColumns? columns}) {
    final continuous = _nextContinuous || columns != null;
    _nextContinuous = false;
    final master =
        _master.masterPages[masterName] ?? _content.masterPages[masterName];
    final layoutName = master?.layoutName;
    final layout =
        (layoutName == null
            ? null
            : (_master.pageLayouts[layoutName] ??
                  _content.pageLayouts[layoutName])) ??
        const OdfPageLayout();
    String? hdr, ftr, firstHdr, firstFtr, evenHdr, evenFtr;
    var top = layout.marginTopPt;
    var bottom = layout.marginBottomPt;
    if (master != null) {
      final headerEl = oKid(master.element, 'header');
      final footerEl = oKid(master.element, 'footer');
      if (headerEl != null) {
        hdr = _headerFor(master.name, headerEl, header: true);
        top += (layout.headerHeightPt ?? 14.4) + layout.headerGapPt;
      }
      if (footerEl != null) {
        ftr = _headerFor(master.name, footerEl, header: false);
        bottom += (layout.footerHeightPt ?? 14.4) + layout.footerGapPt;
      }
      // `header-first` / `header-left`: the first page and even (left) pages.
      final hf = oKid(master.element, 'header-first');
      final ff = oKid(master.element, 'footer-first');
      final hl = oKid(master.element, 'header-left');
      final fl = oKid(master.element, 'footer-left');
      if (hf != null) {
        firstHdr = _headerFor('${master.name}_first', hf, header: true);
      }
      if (ff != null) {
        firstFtr = _headerFor('${master.name}_first', ff, header: false);
      }
      if (hl != null) {
        evenHdr = _headerFor('${master.name}_left', hl, header: true);
      }
      if (fl != null) {
        evenFtr = _headerFor('${master.name}_left', fl, header: false);
      }
      if (hdr == null && (hf != null || hl != null)) {
        top += (layout.headerHeightPt ?? 14.4) + layout.headerGapPt;
      }
      if (ftr == null && (ff != null || fl != null)) {
        bottom += (layout.footerHeightPt ?? 14.4) + layout.footerGapPt;
      }
    }
    final pageColumns = layout.columnCount > 1
        ? DocColumns(
            count: layout.columnCount,
            spacingPt: layout.columnGapPt,
            separator: layout.columnSeparator,
          )
        : const DocColumns();
    return DocSection.withMargins(
      pageWidthPt: layout.widthPt,
      pageHeightPt: layout.heightPt,
      contentLeftPt: layout.marginLeftPt,
      contentTopPt: top,
      contentRightPt: layout.marginRightPt,
      contentBottomPt: bottom,
      headerDistancePt: layout.marginTopPt,
      footerDistancePt: layout.marginBottomPt,
      headerRelId: hdr,
      footerRelId: ftr,
      firstHeaderRelId: firstHdr,
      firstFooterRelId: firstFtr,
      evenHeaderRelId: evenHdr,
      evenFooterRelId: evenFtr,
      titlePage: firstHdr != null || firstFtr != null,
      evenAndOdd: evenHdr != null || evenFtr != null,
      breakType: continuous
          ? DocSectionType.continuous
          : DocSectionType.nextPage,
      columns: columns ?? pageColumns,
    );
  }

  String _headerFor(String master, XmlElement el, {required bool header}) {
    final key = '${header ? 'hdr' : 'ftr'}_$master';
    final map = header ? _headers : _footers;
    if (map.containsKey(key)) return key;
    map[key] = const DocHeaderFooter(blocks: []); // guards recursion
    final blocks = <DocBodyBlock>[];
    final saved = _pageBreakPending;
    _blocks(_master, el, blocks, null);
    _pageBreakPending = saved;
    map[key] = DocHeaderFooter(blocks: blocks);
    return key;
  }

  /// Section breaks were created before every section existed; nothing to
  /// patch (each break was built from its own section), kept for clarity.
  void _fixSectionBreaks() {}
}

class _ListCtx {
  _ListCtx({
    required this.styleName,
    required this.numId,
    required this.keyName,
  });

  final String? styleName;
  final int numId;
  final String keyName;
}

class _ItemLabel {
  const _ItemLabel({
    required this.numId,
    required this.ilvl,
    required this.text,
    required this.leftPt,
    required this.firstPt,
  });

  final int numId;
  final int ilvl;
  final String? text;
  final double leftPt;
  final double firstPt;
}

class _Pending {
  _Pending(this.remaining, this.colSpan);

  int remaining;
  final int colSpan;
}

/// Accumulates the runs of one paragraph (ODF whitespace collapsing, spans).
class _RunAcc {
  _RunAcc(this.owner, this.styles);

  final OdtConverter owner;
  final OdfStyles styles;
  final List<DocRun> runs = [];
  final StringBuffer _buf = StringBuffer();
  ComputedRunStyle? _bufStyle;
  String? _bufLink;
  bool _lastSpace = true;

  void _flush() {
    if (_buf.isEmpty) return;
    runs.add(
      DocRun(
        text: _buf.toString(),
        style: _bufStyle ?? const ComputedRunStyle(),
        link: _bufLink,
      ),
    );
    _buf.clear();
  }

  void _emit(String text, ComputedRunStyle style, String? link) {
    if (_bufStyle != null && (!_same(_bufStyle!, style) || _bufLink != link)) {
      _flush();
    }
    _bufStyle = style;
    _bufLink = link;
    _buf.write(text);
  }

  static bool _same(ComputedRunStyle a, ComputedRunStyle b) =>
      a.fontFamily == b.fontFamily &&
      a.fontSizePt == b.fontSizePt &&
      a.bold == b.bold &&
      a.italic == b.italic &&
      a.underline == b.underline &&
      a.strike == b.strike &&
      a.color == b.color;

  void _special(DocRun run) {
    _flush();
    runs.add(run);
    _lastSpace = false;
  }

  /// Walks [e], appending text and runs. [props] are the effective text
  /// properties; [link] the enclosing hyperlink.
  void inline(
    XmlElement e,
    Map<String, String> props,
    String? link,
    List<DocBodyBlock> hoist,
  ) {
    final base = owner._defaultRun(styles);
    final style = owner._runStyle(props, base, styles: styles);
    final transform = props['text-transform'];
    for (final c in e.children) {
      if (c is XmlText) {
        for (final u in c.value.runes) {
          final ws = u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D;
          if (ws) {
            if (!_lastSpace) _emit(' ', style, link);
            _lastSpace = true;
          } else {
            var ch = String.fromCharCode(u);
            if (transform == 'uppercase') ch = ch.toUpperCase();
            if (transform == 'lowercase') ch = ch.toLowerCase();
            _emit(ch, style, link);
            _lastSpace = false;
          }
        }
        continue;
      }
      if (c is! XmlElement) continue;
      switch (c.name.local) {
        case 's':
          final n = (int.tryParse(oAttr(c, 'c') ?? '1') ?? 1).clamp(0, 1000);
          _emit(' ' * n, style, link);
          _lastSpace = true;
        case 'tab':
          _flush();
          runs.add(DocRun(tab: true, style: style));
          _lastSpace = true;
        case 'line-break':
          _flush();
          runs.add(DocRun(brKind: DocBreakKind.line, style: style));
          _lastSpace = true;
        case 'span':
          final merged = Map<String, String>.of(props)
            ..addAll(styles.resolve('text', oAttr(c, 'style-name')).text);
          inline(c, merged, link, hoist);
        case 'a':
          final href = oAttr(c, 'href');
          final merged = Map<String, String>.of(props)
            ..addAll(styles.resolve('text', oAttr(c, 'style-name')).text);
          inline(c, merged, href ?? link, hoist);
        case 'page-number':
          _special(
            DocRun(
              field: DocField(
                instruction: 'PAGE',
                fallback: oPlainText(c).trim(),
              ),
              style: style,
            ),
          );
        case 'page-count':
          _special(
            DocRun(
              field: DocField(
                instruction: 'NUMPAGES',
                fallback: oPlainText(c).trim(),
              ),
              style: style,
            ),
          );
        case 'frame':
          _flush();
          final run = owner._frameRun(styles, c, hoist);
          if (run != null) _special(run);
        case 'note':
          final body = oKid(c, 'note-body');
          if (body == null) break;
          final endnote = oAttr(c, 'note-class') == 'endnote';
          final id = '${endnote ? 'e' : 'f'}${owner._noteSeq++}';
          final blocks = <DocBodyBlock>[];
          owner._blocks(styles, body, blocks, null);
          (endnote ? owner._endnotes : owner._footnotes).add(
            DocFootnote(id: id, blocks: blocks),
          );
          _flush();
          _special(
            DocRun(
              text: oPlainText(oKid(c, 'note-citation') ?? c).trim(),
              style: style,
              footnoteId: endnote ? null : id,
              endnoteId: endnote ? id : null,
            ),
          );
        case 'annotation' ||
            'annotation-end' ||
            'bookmark' ||
            'bookmark-start' ||
            'bookmark-end' ||
            'soft-page-break' ||
            'ruby-text' ||
            'toc-mark' ||
            'toc-mark-start' ||
            'toc-mark-end' ||
            'index-mark' ||
            'change-start' ||
            'change-end' ||
            'change':
          break;
        case 'custom-shape' ||
            'line' ||
            'rect' ||
            'ellipse' ||
            'g' ||
            'polygon' ||
            'path':
          owner._warnOnce('Drawing shapes in text are not shown.');
        default:
          inline(c, props, link, hoist);
      }
    }
  }

  /// Ends the paragraph: a trailing collapsed space is dropped.
  void finish() {
    if (_buf.isNotEmpty) {
      final s = _buf.toString();
      if (s.endsWith(' ') && _lastSpace && !_endsWithExplicit) {
        _buf
          ..clear()
          ..write(s.substring(0, s.length - 1));
      }
    }
    _flush();
  }

  bool get _endsWithExplicit => false;
}
