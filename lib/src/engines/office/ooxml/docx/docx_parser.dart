import 'dart:ui';

import 'package:xml/xml.dart';

import '../../../../errors.dart';
import '../../limits.dart';
import '../../model/style.dart';
import '../opc/package_reader.dart';
import '../opc/relationships.dart';
import '../drawing/charts/chart_model.dart';
import '../pptx/pptx_part_paths.dart';
import '../theme/color.dart';
import '../theme/theme.dart';
import '../xml/units.dart';
import 'docx_model.dart';
import 'docx_numbering.dart';
import 'docx_styles.dart';
import 'docx_xml.dart';

const _relImage =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/image';
const _relHeader =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/header';
const _relFooter =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer';
const _relFootnotes =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes';
const _relEndnotes =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/endnotes';
const _relOfficeDocument =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument';

class DocxParser {
  const DocxParser();

  DocxDocument parse(PackageReader package) {
    final warnings = <String>[...package.warnings];
    var theme = OfficeTheme.defaults;
    final themeText = package.readPartUtf8('word/theme/theme1.xml');
    if (themeText != null) {
      theme = OfficeTheme(
        colorScheme: ThemeColorScheme.parse(themeText),
        fontScheme: ThemeFontScheme.parse(themeText),
      );
    }

    final stylesText = package.readPartUtf8('word/styles.xml');
    final styleSheet = DocxStyleSheet.parse(stylesText, theme);
    warnings.addAll(styleSheet.warnings);
    final settingsText = package.readPartUtf8('word/settings.xml');
    var evenAndOdd = false;
    if (settingsText != null) {
      evenAndOdd =
          RegExp(r'<w:evenAndOddHeaders(\s[^>]*)?/?>').hasMatch(settingsText) &&
          !RegExp(r'<w:evenAndOddHeaders[^>]*w:val="(0|false)"')
              .hasMatch(settingsText);
      final m = RegExp(r'<w:defaultTabStop[^>]*w:val="(\d+)"')
          .firstMatch(settingsText);
      final tw = m == null ? null : int.tryParse(m.group(1)!);
      if (tw != null && tw > 0) styleSheet.defaultTabPt = twipToPt(tw);
    }

    final numberingText = package.readPartUtf8('word/numbering.xml');
    final numbering = DocxNumbering.parse(numberingText);
    warnings.addAll(numbering.warnings);

    final mainPart = _findMainDocumentPart(package);
    final documentText = package.readPartUtf8(mainPart);
    if (documentText == null) {
      warnings.add('Missing main document part');
      return DocxDocument(
        body: const [],
        sections: [_defaultSection()],
        styles: styleSheet,
        numbering: numbering,
        theme: theme,
        warnings: warnings,
      );
    }

    final docRels = package.relationshipsForPart(mainPart);
    final mediaByRelId = <String, String>{};
    for (final r in docRels.items) {
      if (r.type == _relImage && !r.external) {
        final resolved = _resolvePartTarget(mainPart, r.target);
        // Bytes are read lazily at render time (ImageStore); only the path
        // goes into the IR.
        if (package.hasPart(resolved)) mediaByRelId[r.id] = resolved;
      }
    }

    final headers = <String, DocHeaderFooter>{};
    final footers = <String, DocHeaderFooter>{};
    for (final r in docRels.items) {
      if (r.type == _relHeader && !r.external) {
        final path = _resolvePartTarget(mainPart, r.target);
        final xml = package.readPartUtf8(path);
        if (xml != null) {
          headers[r.id] = DocHeaderFooter(
            blocks: _parseBodyBlocks(
              xml,
              styleSheet,
              mediaByRelId,
              warnings,
              package,
              path,
            ),
          );
        }
      } else if (r.type == _relFooter && !r.external) {
        final path = _resolvePartTarget(mainPart, r.target);
        final xml = package.readPartUtf8(path);
        if (xml != null) {
          footers[r.id] = DocHeaderFooter(
            blocks: _parseBodyBlocks(
              xml,
              styleSheet,
              mediaByRelId,
              warnings,
              package,
              path,
            ),
          );
        }
      }
    }

    final footnotes = <DocFootnote>[];
    for (final r in docRels.items) {
      if (r.type == _relFootnotes && !r.external) {
        final path = _resolvePartTarget(mainPart, r.target);
        footnotes.addAll(
          _parseFootnotes(path, package, styleSheet, mediaByRelId, warnings),
        );
      }
    }

    final endnotes = <DocFootnote>[];
    for (final r in docRels.items) {
      if (r.type == _relEndnotes && !r.external) {
        final path = _resolvePartTarget(mainPart, r.target);
        endnotes.addAll(
          _parseFootnotes(
            path,
            package,
            styleSheet,
            mediaByRelId,
            warnings,
            element: 'endnote',
          ),
        );
      }
    }

    XmlDocument docXml;
    try {
      docXml = XmlDocument.parse(documentText);
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('document.xml invalid: $e');
      return DocxDocument(
        body: const [],
        sections: [_defaultSection()],
        styles: styleSheet,
        numbering: numbering,
        theme: theme,
        warnings: warnings,
      );
    }

    XmlElement? body;
    for (final el in docXml.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'body') {
        body = el;
        break;
      }
    }

    final sections = <DocSection>[];
    final blocks = <DocBodyBlock>[];
    var previous = _defaultSection();

    if (body != null) {
      for (final child in body.childElements) {
        final local = child.name.local;
        if (local == 'sectPr') continue;
        if (local == 'p') {
          final p = _parseParagraph(
            child,
            styleSheet,
            mediaByRelId,
            warnings,
            package,
            mainPart,
          );
          blocks.add(p);
          // A `w:sectPr` inside `w:pPr` ends a section at this paragraph.
          final pPr = docxChild(child, 'pPr');
          final inline = pPr == null ? null : docxChild(pPr, 'sectPr');
          if (inline != null) {
            previous = _parseSectPr(inline, previous);
            sections.add(previous);
            blocks.add(DocSectionBreak(previous));
          }
        } else if (local == 'tbl') {
          blocks.add(
            _parseTable(
              child,
              styleSheet,
              mediaByRelId,
              warnings,
              package,
              mainPart,
            ),
          );
        }
      }
      final sectPr = docxChild(body, 'sectPr');
      if (sectPr != null) previous = _parseSectPr(sectPr, previous);
    }
    // The last section is described by the body-level `w:sectPr`.
    sections.add(previous);
    if (evenAndOdd) {
      for (var i = 0; i < sections.length; i++) {
        sections[i] = sections[i].withEvenAndOdd();
      }
      for (var i = 0; i < blocks.length; i++) {
        final b = blocks[i];
        if (b is DocSectionBreak) {
          blocks[i] = DocSectionBreak(b.section.withEvenAndOdd());
        }
      }
    }

    _applyNumbering(blocks, numbering);

    return DocxDocument(
      body: blocks,
      sections: sections,
      styles: styleSheet,
      numbering: numbering,
      theme: theme,
      headers: headers,
      footers: footers,
      footnotes: footnotes,
      endnotes: endnotes,
      warnings: warnings,
      mediaByRelId: mediaByRelId,
    );
  }

  String _findMainDocumentPart(PackageReader package) {
    for (final name in package.partNames) {
      final ct = package.contentTypes.contentTypeForPart(name);
      if (ct != null && ct.contains('wordprocessingml.document.main+xml')) {
        return name;
      }
    }
    final root = package.rootRelationships();
    for (final r in root.items) {
      if (r.type == _relOfficeDocument) {
        return _resolvePartTarget('', r.target);
      }
    }
    return 'word/document.xml';
  }

  static String _resolvePartTarget(String partPath, String target) {
    var baseDir = '';
    if (partPath.isNotEmpty) {
      final slash = partPath.lastIndexOf('/');
      if (slash >= 0) baseDir = partPath.substring(0, slash + 1);
    }
    if (target.startsWith('/')) {
      return target.substring(1).toLowerCase();
    }
    final combined = '$baseDir$target';
    final parts = <String>[];
    for (final seg in combined.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    return parts.join('/').toLowerCase();
  }

  DocSection _defaultSection() => const DocSection.withMargins(
    pageWidthPt: 612,
    pageHeightPt: 792,
    contentLeftPt: 72,
    contentTopPt: 72,
    contentRightPt: 72,
    contentBottomPt: 72,
  );

  DocSection _parseSectPr(XmlElement sectPr, DocSection fallback) {
    var w = fallback.pageWidthPt;
    var h = fallback.pageHeightPt;
    var left = fallback.contentLeftPt;
    var top = fallback.contentTopPt;
    var right = fallback.contentRightPt;
    var bottom = fallback.contentBottomPt;
    var hdrDist = fallback.headerDistancePt;
    var ftrDist = fallback.footerDistancePt;
    String? headerRel = fallback.headerRelId;
    String? footerRel = fallback.footerRelId;
    String? firstHeaderRel = fallback.firstHeaderRelId;
    String? firstFooterRel = fallback.firstFooterRelId;
    String? evenHeaderRel = fallback.evenHeaderRelId;
    String? evenFooterRel = fallback.evenFooterRelId;

    final pgSz = docxChild(sectPr, 'pgSz');
    if (pgSz != null) {
      final twW = docxIntAttr(pgSz, 'w');
      final twH = docxIntAttr(pgSz, 'h');
      if (twW != null) w = twipToPt(twW);
      if (twH != null) h = twipToPt(twH);
    }
    final pgMar = docxChild(sectPr, 'pgMar');
    if (pgMar != null) {
      left = twipToPt(docxIntAttr(pgMar, 'left') ?? 1440);
      top = twipToPt(docxIntAttr(pgMar, 'top') ?? 1440);
      right = twipToPt(docxIntAttr(pgMar, 'right') ?? 1440);
      bottom = twipToPt(docxIntAttr(pgMar, 'bottom') ?? 1440);
      hdrDist = twipToPt(docxIntAttr(pgMar, 'header') ?? 720);
      ftrDist = twipToPt(docxIntAttr(pgMar, 'footer') ?? 720);
    }
    for (final hf in docxChildren(sectPr, 'headerReference')) {
      switch (docxAttr(hf, 'type')) {
        case 'default':
          headerRel = docxAttr(hf, 'id');
        case 'first':
          firstHeaderRel = docxAttr(hf, 'id');
        case 'even':
          evenHeaderRel = docxAttr(hf, 'id');
      }
    }
    for (final hf in docxChildren(sectPr, 'footerReference')) {
      switch (docxAttr(hf, 'type')) {
        case 'default':
          footerRel = docxAttr(hf, 'id');
        case 'first':
          firstFooterRel = docxAttr(hf, 'id');
        case 'even':
          evenFooterRel = docxAttr(hf, 'id');
      }
    }
    final type = switch (docxAttr(docxChild(sectPr, 'type'), 'val')) {
      'continuous' => DocSectionType.continuous,
      'evenPage' => DocSectionType.evenPage,
      'oddPage' => DocSectionType.oddPage,
      _ => DocSectionType.nextPage,
    };
    final titlePg = docxToggle(docxChild(sectPr, 'titlePg')) == true;
    var columns = const DocColumns();
    final cols = docxChild(sectPr, 'cols');
    if (cols != null) {
      final explicit = <DocColumn>[
        for (final c in docxChildren(cols, 'col'))
          if (docxIntAttr(c, 'w') != null)
            DocColumn(
              twipToPt(docxIntAttr(c, 'w')!),
              twipToPt(docxIntAttr(c, 'space') ?? 0),
            ),
      ];
      final equal =
          docxToggle(docxChild(cols, 'equalWidth')) ??
          docxAttr(cols, 'equalWidth') != '0';
      columns = DocColumns(
        count: docxIntAttr(cols, 'num') ?? 1,
        spacingPt: twipToPt(docxIntAttr(cols, 'space') ?? 720),
        separator:
            docxAttr(cols, 'sep') == '1' || docxAttr(cols, 'sep') == 'true',
        columns: !equal && explicit.length > 1 ? explicit : const [],
      );
    }

    return DocSection.withMargins(
      pageWidthPt: w,
      pageHeightPt: h,
      contentLeftPt: left,
      contentTopPt: top,
      contentRightPt: right,
      contentBottomPt: bottom,
      headerDistancePt: hdrDist,
      footerDistancePt: ftrDist,
      headerRelId: headerRel,
      footerRelId: footerRel,
      firstHeaderRelId: firstHeaderRel,
      firstFooterRelId: firstFooterRel,
      evenHeaderRelId: evenHeaderRel,
      evenFooterRelId: evenFooterRel,
      titlePage: titlePg,
      breakType: type,
      columns: columns,
    );
  }

  List<DocBodyBlock> _parseBodyBlocks(
    String xml,
    DocxStyleSheet sheet,
    Map<String, String> media,
    List<String> warnings,
    PackageReader package,
    String partPath,
  ) {
    try {
      final doc = XmlDocument.parse(xml);
      final blocks = <DocBodyBlock>[];
      // Header/footer parts have a `w:hdr` / `w:ftr` root with block content
      // directly beneath it; a full `w:body` is also accepted.
      final root = doc.rootElement;
      XmlElement container = root;
      if (root.name.local != 'hdr' && root.name.local != 'ftr') {
        for (final el in root.descendants.whereType<XmlElement>()) {
          if (el.name.local == 'body') {
            container = el;
            break;
          }
        }
      }
      for (final child in container.childElements) {
        final local = child.name.local;
        if (local == 'p') {
          blocks.add(
            _parseParagraph(child, sheet, media, warnings, package, partPath),
          );
        } else if (local == 'tbl') {
          blocks.add(
            _parseTable(child, sheet, media, warnings, package, partPath),
          );
        }
      }
      _applyNumbering(blocks, DocxNumbering.empty);
      return blocks;
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('Header/footer parse failed: $e');
      return const [];
    }
  }

  List<DocFootnote> _parseFootnotes(
    String path,
    PackageReader package,
    DocxStyleSheet sheet,
    Map<String, String> media,
    List<String> warnings, {
    String element = 'footnote',
  }) {
    final text = package.readPartUtf8(path);
    if (text == null) return const [];
    final out = <DocFootnote>[];
    try {
      final doc = XmlDocument.parse(text);
      for (final fn in doc.descendants.whereType<XmlElement>()) {
        if (fn.name.local != element) continue;
        final id = docxAttr(fn, 'id');
        if (id == null || id == '-1' || id == '0') continue;
        final blocks = <DocBodyBlock>[];
        for (final child in fn.childElements) {
          if (child.name.local == 'p') {
            blocks.add(
              _parseParagraph(child, sheet, media, warnings, package, path),
            );
          }
        }
        out.add(DocFootnote(id: id, blocks: blocks));
      }
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('footnotes parse: $e');
    }
    return out;
  }

  DocParagraph _parseParagraph(
    XmlElement p,
    DocxStyleSheet sheet,
    Map<String, String> media,
    List<String> warnings,
    PackageReader package,
    String partPath,
  ) {
    final pPr = docxChild(p, 'pPr');
    String? pStyleId;
    int? numId;
    int? ilvl;
    var pageBreakBefore = false;
    if (pPr != null) {
      pStyleId = docxAttr(docxChild(pPr, 'pStyle'), 'val');
      final numPr = docxChild(pPr, 'numPr');
      if (numPr != null) {
        numId = docxIntAttr(docxChild(numPr, 'numId'), 'val');
        ilvl = docxIntAttr(docxChild(numPr, 'ilvl'), 'val') ?? 0;
      }
      pageBreakBefore = docxToggle(docxChild(pPr, 'pageBreakBefore')) == true;
    }

    final paraProps = sheet.resolveParaDirect(pStyleId, pPr);
    // ListBullet / ListNumber etc. carry numPr on the style, not the paragraph.
    numId ??= paraProps.numId;
    ilvl ??= paraProps.ilvl ?? (numId != null ? 0 : null);
    final runs = <DocRun>[];
    final bookmarks = <String>[];

    void collect(XmlElement parent, String? link) {
      for (final child in parent.childElements) {
        final local = child.name.local;
        if (local == 'pPr') continue;
        if (local == 'bookmarkStart') {
          final name = docxAttr(child, 'name');
          if (name != null && name.isNotEmpty && bookmarks.length < 64) {
            bookmarks.add(name);
          }
        } else if (local == 'r') {
          final parsed = _parseRun(
            child,
            sheet,
            pStyleId,
            media,
            warnings,
            package,
            partPath,
          );
          runs.addAll(
            link == null ? parsed : parsed.map((r) => r.withLink(link)),
          );
        } else if (local == 'hyperlink') {
          collect(child, _hyperlinkTarget(child, package, partPath) ?? link);
        } else if (local == 'smartTag') {
          collect(child, link);
        } else if (local == 'fldSimple') {
          final f = _parseFldSimple(child, sheet, pStyleId);
          runs.add(link == null ? f : f.withLink(link));
        } else if (local == 'AlternateContent') {
          final branch = _selectAlternate(child, media);
          if (branch != null) collect(branch, link);
        }
      }
    }

    collect(p, null);
    if (runs.isEmpty) {
      runs.add(const DocRun(text: ''));
    }

    return DocParagraph(
      runs: runs,
      pStyleId: pStyleId,
      paraStyle: sheet.toParaStyle(paraProps),
      numId: numId,
      ilvl: ilvl,
      pageBreakBefore: pageBreakBefore,
      outlineLevel: paraProps.outlineLevel,
      bookmarks: bookmarks,
    );
  }

  /// `w:hyperlink`: an external relationship target, or `#anchor`.
  String? _hyperlinkTarget(
    XmlElement el,
    PackageReader package,
    String partPath,
  ) {
    final anchor = docxAttr(el, 'anchor');
    if (anchor != null && anchor.isNotEmpty) return '#$anchor';
    final id = docxAttr(el, 'id');
    if (id == null) return null;
    final rels = _relsCache[package] ??= {};
    final r = (rels[partPath] ??= package.relationshipsForPart(
      partPath,
    )).byId(id);
    return r == null || !r.external ? null : r.target;
  }

  static final Expando<Map<String, Relationships>> _relsCache = Expando();
  static final Expando<List<int>> _cellCounts = Expando();

  List<DocRun> _parseRun(
    XmlElement r,
    DocxStyleSheet sheet,
    String? paraStyleId,
    Map<String, String> media,
    List<String> warnings,
    PackageReader package,
    String partPath,
  ) {
    final out = <DocRun>[];
    final rPr = docxChild(r, 'rPr');
    String? rStyleId;
    DocxCharStyleProps? direct;
    if (rPr != null) {
      rStyleId = docxAttr(docxChild(rPr, 'rStyle'), 'val');
      direct = _parseInlineChar(rPr, sheet);
    }
    final base = sheet.resolveChar(paraStyleId, rStyleId);
    final style = sheet.toRunStyle(base, direct: direct);

    void addChildren(XmlElement parent) {
      for (final child in parent.childElements) {
        final local = child.name.local;
        if (local == 'AlternateContent') {
          final branch = _selectAlternate(child, media);
          if (branch != null) addChildren(branch);
        } else if (local == 't') {
          out.add(DocRun(text: child.innerText, style: style));
        } else if (local == 'footnoteReference') {
          out.add(DocRun(footnoteId: docxAttr(child, 'id'), style: style));
        } else if (local == 'endnoteReference') {
          out.add(DocRun(endnoteId: docxAttr(child, 'id'), style: style));
        } else if (local == 'tab') {
          out.add(DocRun(tab: true, style: style));
        } else if (local == 'br') {
          final brType = docxAttr(child, 'type');
          final kind = brType == 'page'
              ? DocBreakKind.page
              : brType == 'column'
              ? DocBreakKind.column
              : DocBreakKind.line;
          out.add(DocRun(brKind: kind, style: style));
        } else if (local == 'drawing') {
          final box = _parseTextBox(
            child,
            sheet,
            media,
            warnings,
            package,
            partPath,
          );
          if (box != null) {
            out.add(DocRun(textBox: box, style: style));
            continue;
          }
          final chart = _parseChartDrawing(child, warnings, package, partPath);
          if (chart != null) {
            out.add(DocRun(chart: chart, style: style));
          } else {
            final img = _parseDrawing(child, media, warnings);
            if (img != null) out.add(DocRun(image: img, style: style));
          }
        } else if (local == 'pict') {
          // legacy VML — soft-fail
        } else if (local == 'instrText' || local == 'fldChar') {
          // complex field fragments are not assembled
        } else if (local == 'sym') {
          final ch = docxAttr(child, 'char');
          if (ch != null) {
            final code = int.tryParse(ch, radix: 16);
            if (code != null) {
              out.add(DocRun(text: String.fromCharCode(code), style: style));
            }
          }
        }
      }
    }

    addChildren(r);

    return out;
  }

  /// `w:fldSimple` lives under `w:p`; its inner run supplies the formatting
  /// and the cached result text.
  DocRun _parseFldSimple(
    XmlElement fld,
    DocxStyleSheet sheet,
    String? paraStyleId,
  ) {
    final instr = docxAttr(fld, 'instr') ?? '';
    final text = fld.innerText;
    var style = sheet.toRunStyle(sheet.resolveChar(paraStyleId, null));
    final inner = docxChild(fld, 'r');
    final rPr = inner != null ? docxChild(inner, 'rPr') : null;
    if (rPr != null) {
      final rStyleId = docxAttr(docxChild(rPr, 'rStyle'), 'val');
      style = sheet.toRunStyle(
        sheet.resolveChar(paraStyleId, rStyleId),
        direct: _parseInlineChar(rPr, sheet),
      );
    }
    return DocRun(
      style: style,
      field: DocField(instruction: instr, fallback: text),
      text: _resolveFieldText(instr, text),
    );
  }

  /// Picks the `mc:Choice` branch when it holds a drawing we can render
  /// (picture or chart); otherwise the `mc:Fallback` branch.
  XmlElement? _selectAlternate(
    XmlElement alternate,
    Map<String, String> media,
  ) {
    XmlElement? fallback;
    for (final c in alternate.childElements) {
      if (c.name.local == 'Fallback') fallback = c;
    }
    for (final c in alternate.childElements) {
      if (c.name.local != 'Choice') continue;
      for (final d in c.descendants.whereType<XmlElement>()) {
        if (d.name.local == 'drawing' && _isSupportedDrawing(d, media)) {
          return c;
        }
      }
    }
    return fallback;
  }

  bool _isSupportedDrawing(XmlElement drawing, Map<String, String> media) {
    for (final el in drawing.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'txbxContent') return true;
      if (el.name.local == 'blip') {
        final embed = docxAttr(el, 'embed');
        if (embed != null && media.containsKey(embed)) return true;
      } else if (el.name.local == 'chart') {
        if ((docxAttr(el, 'id') ?? docxAttr(el, 'embed')) != null) return true;
      }
    }
    return false;
  }

  DocxCharStyleProps _parseInlineChar(XmlElement rPr, DocxStyleSheet sheet) {
    return _charFromRPr(rPr, sheet.colorResolver, sheet.fontScheme);
  }

  DocTable _parseTable(
    XmlElement tbl,
    DocxStyleSheet sheet,
    Map<String, String> media,
    List<String> warnings,
    PackageReader package,
    String partPath,
  ) {
    final colWidths = <double>[];
    final tblGrid = docxChild(tbl, 'tblGrid');
    if (tblGrid != null) {
      for (final gc in docxChildren(tblGrid, 'gridCol')) {
        final w = docxIntAttr(gc, 'w');
        if (w != null) colWidths.add(twipToPt(w));
      }
    }

    var borders = const DocTableBorders();
    var tableAlign = DocTableAlign.left;
    var tableIndent = 0.0;
    DocCellMargins? tableMargins;
    double? widthPct;
    final tblPr = docxChild(tbl, 'tblPr');
    if (tblPr != null) {
      final tblW = docxChild(tblPr, 'tblW');
      if (docxAttr(tblW, 'type') == 'pct') {
        final raw = docxAttr(tblW, 'w');
        final v = raw == null ? null : double.tryParse(raw.replaceAll('%', ''));
        if (v != null && v > 0) {
          widthPct = raw!.endsWith('%') ? v / 100 : v / 5000;
        }
      }
      switch (docxAttr(docxChild(tblPr, 'jc'), 'val')) {
        case 'center':
          tableAlign = DocTableAlign.center;
        case 'right' || 'end':
          tableAlign = DocTableAlign.right;
      }
      final ind = docxIntAttr(docxChild(tblPr, 'tblInd'), 'w');
      if (ind != null) tableIndent = twipToPt(ind);
      tableMargins = _parseMargins(docxChild(tblPr, 'tblCellMar'));
      final styleId = docxAttr(docxChild(tblPr, 'tblStyle'), 'val');
      if (styleId != null && sheet.tableBordersByStyle.containsKey(styleId)) {
        borders = sheet.tableBordersByStyle[styleId]!;
      }
      final direct = docxChild(tblPr, 'tblBorders');
      if (direct != null) {
        borders = _mergeTableBorders(
          borders,
          _parseDirectTableBorders(direct, sheet.colorResolver),
        );
      }
    }

    final rows = <DocTableRow>[];
    for (final tr in docxChildren(tbl, 'tr')) {
      double? rowH;
      var rowExact = false;
      var rowHeader = false;
      var rowCantSplit = false;
      final trPr = docxChild(tr, 'trPr');
      if (trPr != null) {
        final hEl = docxChild(trPr, 'trHeight');
        final h = docxIntAttr(hEl, 'val');
        if (h != null) rowH = twipToPt(h);
        rowExact = docxAttr(hEl, 'hRule') == 'exact';
        rowHeader = docxToggle(docxChild(trPr, 'tblHeader')) == true;
        rowCantSplit = docxToggle(docxChild(trPr, 'cantSplit')) == true;
      }
      final cells = <DocTableCell>[];
      for (final tc in docxChildren(tr, 'tc')) {
        cells.add(_parseCell(tc, sheet, media, warnings, package, partPath));
      }
      rows.add(
        DocTableRow(
          cells: cells,
          heightPt: rowH,
          heightExact: rowExact,
          isHeader: rowHeader,
          cantSplit: rowCantSplit,
        ),
      );
      final counter = _cellCounts[package] ??= [0];
      counter[0] += cells.length;
      if (counter[0] > package.limits.maxTableCells) {
        throw limitBreach(
          'maxTableCells',
          counter[0],
          package.limits.maxTableCells,
          'Document table cells',
        );
      }
    }

    return DocTable(
      rows: rows,
      columnWidthsPt: colWidths,
      borders: borders,
      alignment: tableAlign,
      indentPt: tableIndent,
      cellMargins: tableMargins,
      widthPct: widthPct,
    );
  }

  DocCellMargins? _parseMargins(XmlElement? mar) {
    if (mar == null) return null;
    double? side(List<String> names) {
      for (final n in names) {
        final el = docxChild(mar, n);
        final w = docxIntAttr(el, 'w');
        if (w != null) return twipToPt(w);
      }
      return null;
    }

    return DocCellMargins(
      left: side(const ['left', 'start']),
      top: side(const ['top']),
      right: side(const ['right', 'end']),
      bottom: side(const ['bottom']),
    );
  }

  /// `w:tcBorders`: each side is a border, an explicit "no border", or unset.
  DocCellBorders _parseCellBorders(
    XmlElement bordersEl,
    ThemeColorResolver resolver,
  ) {
    DocBorder? side(List<String> names) {
      for (final n in names) {
        final el = docxChild(bordersEl, n);
        if (el == null) continue;
        final val = docxAttr(el, 'val');
        if (val == null || val == 'nil' || val == 'none') {
          return const DocBorder(
            color: Color(0xFF000000),
            style: DocBorderStyle.none,
          );
        }
        final sz = docxIntAttr(el, 'sz') ?? 4;
        return DocBorder(
          color: docxBorderColor(el, resolver),
          widthPt: (sz / 8.0).clamp(0.5, 6.0),
          style: val == 'double'
              ? DocBorderStyle.double_
              : DocBorderStyle.single,
        );
      }
      return null;
    }

    return DocCellBorders(
      top: side(const ['top']),
      left: side(const ['left', 'start']),
      bottom: side(const ['bottom']),
      right: side(const ['right', 'end']),
    );
  }

  DocTableBorders _parseDirectTableBorders(
    XmlElement bordersEl,
    ThemeColorResolver resolver,
  ) {
    DocBorder? side(String name) {
      final el = docxChild(bordersEl, name);
      if (el == null) return null;
      final val = docxAttr(el, 'val');
      if (val == null || val == 'nil' || val == 'none') {
        return const DocBorder(
          color: Color(0xFF000000),
          style: DocBorderStyle.none,
        );
      }
      final sz = docxIntAttr(el, 'sz') ?? 4;
      return DocBorder(
        color: docxBorderColor(el, resolver),
        widthPt: (sz / 8.0).clamp(0.5, 6.0),
      );
    }

    return DocTableBorders(
      top: side('top'),
      left: side('left'),
      bottom: side('bottom'),
      right: side('right'),
      insideH: side('insideH'),
      insideV: side('insideV'),
    );
  }

  DocTableBorders _mergeTableBorders(
    DocTableBorders base,
    DocTableBorders over,
  ) {
    return DocTableBorders(
      top: over.top ?? base.top,
      left: over.left ?? base.left,
      bottom: over.bottom ?? base.bottom,
      right: over.right ?? base.right,
      insideH: over.insideH ?? base.insideH,
      insideV: over.insideV ?? base.insideV,
    );
  }

  DocTableCell _parseCell(
    XmlElement tc,
    DocxStyleSheet sheet,
    Map<String, String> media,
    List<String> warnings,
    PackageReader package,
    String partPath,
  ) {
    var gridSpan = 1;
    DocVMerge vMerge = DocVMerge.none;
    final tcPr = docxChild(tc, 'tcPr');
    double? widthPt;
    Color? shading;
    var cellBorders = const DocCellBorders();
    var vAlign = DocVerticalAlign.top;
    DocCellMargins? cellMargins;

    if (tcPr != null) {
      final tcBorders = docxChild(tcPr, 'tcBorders');
      if (tcBorders != null) {
        cellBorders = _parseCellBorders(tcBorders, sheet.colorResolver);
      }
      vAlign = switch (docxAttr(docxChild(tcPr, 'vAlign'), 'val')) {
        'center' => DocVerticalAlign.center,
        'bottom' => DocVerticalAlign.bottom,
        _ => DocVerticalAlign.top,
      };
      cellMargins = _parseMargins(docxChild(tcPr, 'tcMar'));
      gridSpan = docxIntAttr(docxChild(tcPr, 'gridSpan'), 'val') ?? 1;
      final vm = docxChild(tcPr, 'vMerge');
      if (vm != null) {
        final val = docxAttr(vm, 'val');
        vMerge = val == 'restart' ? DocVMerge.restart : DocVMerge.continue_;
      }
      final tcW = docxChild(tcPr, 'tcW');
      if (tcW != null) {
        final w = docxIntAttr(tcW, 'w');
        if (w != null) widthPt = twipToPt(w);
      }
      final shd = docxChild(tcPr, 'shd');
      if (shd != null) {
        final fill = docxAttr(shd, 'fill');
        if (fill != null && fill.length == 6) {
          shading = Color(0xFF000000 | int.parse(fill, radix: 16));
        }
      }
    }

    final blocks = <DocBodyBlock>[];
    for (final child in tc.childElements) {
      if (child.name.local == 'tcPr') continue;
      if (child.name.local == 'p') {
        blocks.add(
          _parseParagraph(child, sheet, media, warnings, package, partPath),
        );
      } else if (child.name.local == 'tbl') {
        blocks.add(
          _parseTable(child, sheet, media, warnings, package, partPath),
        );
      }
    }
    if (blocks.isEmpty) {
      blocks.add(DocParagraph(runs: const [DocRun(text: '')]));
    }

    return DocTableCell(
      blocks: blocks,
      gridSpan: gridSpan,
      vMerge: vMerge,
      widthPt: widthPt,
      shading: shading,
      borders: cellBorders,
      verticalAlign: vAlign,
      margins: cellMargins,
    );
  }

  DocChart? _parseChartDrawing(
    XmlElement drawing,
    List<String> warnings,
    PackageReader package,
    String partPath,
  ) {
    try {
      XmlElement? container;
      var placement = DocImagePlacement.inline;
      for (final el in drawing.descendants.whereType<XmlElement>()) {
        if (el.name.local == 'inline') {
          container = el;
          placement = DocImagePlacement.inline;
          break;
        }
        if (el.name.local == 'anchor') {
          container = el;
          placement = DocImagePlacement.anchor;
          break;
        }
      }
      if (container == null) return null;

      String? chartRid;
      for (final el in container.descendants.whereType<XmlElement>()) {
        if (el.name.local != 'chart') continue;
        chartRid = docxAttr(el, 'id') ?? docxAttr(el, 'embed');
        if (chartRid == null) {
          for (final a in el.attributes) {
            if (a.name.local == 'id' || a.name.local == 'embed') {
              chartRid = a.value;
              break;
            }
          }
        }
        if (chartRid != null) break;
      }
      if (chartRid == null) return null;

      final rels = package.relationshipsForPart(partPath);
      final rel = rels.byId(chartRid);
      if (rel == null || rel.external) {
        warnings.add('Unresolved chart relationship $chartRid in $partPath');
        return null;
      }
      final chartPath = resolveOpcTarget(partPath, rel.target);
      final chartXml = package.readPartUtf8(chartPath);
      if (chartXml == null) {
        warnings.add('Missing chart part $chartPath');
        return null;
      }

      double wPt = 100;
      double hPt = 100;
      for (final ext in container.descendants.whereType<XmlElement>()) {
        if (ext.name.local == 'extent') {
          final cx = docxIntAttr(ext, 'cx');
          final cy = docxIntAttr(ext, 'cy');
          if (cx != null) wPt = emuToPt(cx);
          if (cy != null) hPt = emuToPt(cy);
        }
      }

      var wrap = DocWrapType.none;
      var offsetL = 0.0;
      var offsetT = 0.0;
      if (placement == DocImagePlacement.anchor) {
        for (final wp in container.descendants.whereType<XmlElement>()) {
          if (wp.name.local == 'wrapSquare') wrap = DocWrapType.square;
          if (wp.name.local == 'wrapTopAndBottom') {
            wrap = DocWrapType.topBottom;
          }
          if (wp.name.local == 'positionH') {
            final pos = docxChild(wp, 'posOffset');
            if (pos != null) {
              final emu = int.tryParse(pos.innerText);
              if (emu != null) offsetL = emuToPt(emu);
            }
          }
          if (wp.name.local == 'positionV') {
            final pos = docxChild(wp, 'posOffset');
            if (pos != null) {
              final emu = int.tryParse(pos.innerText);
              if (emu != null) offsetT = emuToPt(emu);
            }
          }
        }
      }

      return DocChart(
        placement: placement,
        widthPt: wPt,
        heightPt: hPt,
        model: ChartModel.parse(chartXml, titleFallback: 'Chart'),
        wrap: wrap,
        offsetLeftPt: offsetL,
        offsetTopPt: offsetT,
        float: placement == DocImagePlacement.anchor
            ? _parseFloat(container)
            : null,
      );
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('chart drawing parse: $e');
      return null;
    }
  }

  DocImage? _parseDrawing(
    XmlElement drawing,
    Map<String, String> media,
    List<String> warnings,
  ) {
    try {
      for (final el in drawing.descendants.whereType<XmlElement>()) {
        if (el.name.local == 'inline') {
          return _parseInlineOrAnchor(el, media, DocImagePlacement.inline);
        }
        if (el.name.local == 'anchor') {
          return _parseInlineOrAnchor(el, media, DocImagePlacement.anchor);
        }
      }
    } on ResourceLimitError {
      rethrow;
    } catch (e) {
      warnings.add('drawing parse: $e');
    }
    return null;
  }

  DocImage? _parseInlineOrAnchor(
    XmlElement container,
    Map<String, String> media,
    DocImagePlacement placement,
  ) {
    double wPt = 100;
    double hPt = 100;
    for (final ext in container.descendants.whereType<XmlElement>()) {
      if (ext.name.local == 'extent') {
        final cx = docxIntAttr(ext, 'cx');
        final cy = docxIntAttr(ext, 'cy');
        if (cx != null) wPt = emuToPt(cx);
        if (cy != null) hPt = emuToPt(cy);
      }
    }

    String? imagePath;
    for (final blip in container.descendants.whereType<XmlElement>()) {
      if (blip.name.local == 'blip') {
        var embed = docxAttr(blip, 'embed');
        if (embed == null) {
          for (final a in blip.attributes) {
            if (a.name.local == 'embed') {
              embed = a.value;
              break;
            }
          }
        }
        if (embed != null) imagePath = media[embed];
      }
    }

    DocWrapType wrap = DocWrapType.none;
    double offsetL = 0;
    double offsetT = 0;
    if (placement == DocImagePlacement.anchor) {
      for (final wp in container.descendants.whereType<XmlElement>()) {
        if (wp.name.local == 'wrapSquare') wrap = DocWrapType.square;
        if (wp.name.local == 'wrapTopAndBottom') wrap = DocWrapType.topBottom;
        if (wp.name.local == 'positionH') {
          final pos = docxChild(wp, 'posOffset');
          if (pos != null) {
            final emu = int.tryParse(pos.innerText);
            if (emu != null) offsetL = emuToPt(emu);
          }
        }
        if (wp.name.local == 'positionV') {
          final pos = docxChild(wp, 'posOffset');
          if (pos != null) {
            final emu = int.tryParse(pos.innerText);
            if (emu != null) offsetT = emuToPt(emu);
          }
        }
      }
    }

    return DocImage(
      placement: placement,
      widthPt: wPt,
      heightPt: hPt,
      imagePath: imagePath,
      wrap: wrap,
      offsetLeftPt: offsetL,
      offsetTopPt: offsetT,
      behindDoc: docxAttr(container, 'behindDoc') == '1',
      float: placement == DocImagePlacement.anchor
          ? _parseFloat(container)
          : null,
    );
  }

  /// `wp:anchor`: position (relativeFrom, offset or alignment), wrap and
  /// distances from text.
  DocFloat _parseFloat(XmlElement anchor) {
    DocRelFrom rel(String? v, DocRelFrom fallback) => switch (v) {
      'page' => DocRelFrom.page,
      'margin' ||
      'leftMargin' ||
      'rightMargin' ||
      'topMargin' ||
      'bottomMargin' ||
      'insideMargin' ||
      'outsideMargin' => DocRelFrom.margin,
      'column' || 'character' => DocRelFrom.column,
      'paragraph' || 'line' => DocRelFrom.paragraph,
      _ => fallback,
    };
    DocFloatAlign align(String? v) => switch (v) {
      'left' || 'top' || 'inside' => DocFloatAlign.start,
      'center' => DocFloatAlign.center,
      'right' || 'bottom' || 'outside' => DocFloatAlign.end,
      _ => DocFloatAlign.none,
    };
    double emu(String? v) {
      final n = int.tryParse(v ?? '');
      return n == null ? 0 : emuToPt(n);
    }

    final h = docxChild(anchor, 'positionH');
    final v = docxChild(anchor, 'positionV');
    var wrap = DocWrapType.none;
    for (final c in anchor.childElements) {
      switch (c.name.local) {
        case 'wrapSquare' || 'wrapTight' || 'wrapThrough':
          wrap = DocWrapType.square;
        case 'wrapTopAndBottom':
          wrap = DocWrapType.topBottom;
      }
    }
    double dist(String name, double d) {
      final raw = docxAttr(anchor, name);
      return raw == null ? d : emu(raw);
    }

    return DocFloat(
      relH: rel(docxAttr(h, 'relativeFrom'), DocRelFrom.column),
      offsetH: emu(h == null ? null : docxChild(h, 'posOffset')?.innerText),
      alignH: align(h == null ? null : docxChild(h, 'align')?.innerText),
      relV: rel(docxAttr(v, 'relativeFrom'), DocRelFrom.paragraph),
      offsetV: emu(v == null ? null : docxChild(v, 'posOffset')?.innerText),
      alignV: align(v == null ? null : docxChild(v, 'align')?.innerText),
      wrap: wrap,
      behindDoc: docxAttr(anchor, 'behindDoc') == '1',
      distLeft: dist('distL', 9),
      distRight: dist('distR', 9),
      distTop: dist('distT', 0),
      distBottom: dist('distB', 0),
    );
  }

  /// A DrawingML text box (`wps:txbx` / `w:txbxContent`) in a `w:drawing`.
  DocTextBox? _parseTextBox(
    XmlElement drawing,
    DocxStyleSheet sheet,
    Map<String, String> media,
    List<String> warnings,
    PackageReader package,
    String partPath,
  ) {
    XmlElement? content;
    XmlElement? container;
    var anchored = false;
    for (final el in drawing.descendants.whereType<XmlElement>()) {
      switch (el.name.local) {
        case 'inline':
          container ??= el;
        case 'anchor':
          container ??= el;
          anchored = true;
        case 'txbxContent':
          content ??= el;
      }
    }
    if (content == null || container == null) return null;
    var w = 100.0, hgt = 50.0;
    for (final e in container.childElements) {
      if (e.name.local == 'extent') {
        final cx = docxIntAttr(e, 'cx');
        final cy = docxIntAttr(e, 'cy');
        if (cx != null) w = emuToPt(cx);
        if (cy != null) hgt = emuToPt(cy);
      }
    }
    final blocks = <DocBodyBlock>[];
    for (final c in content.childElements) {
      if (c.name.local == 'p') {
        blocks.add(
          _parseParagraph(c, sheet, media, warnings, package, partPath),
        );
      } else if (c.name.local == 'tbl') {
        blocks.add(_parseTable(c, sheet, media, warnings, package, partPath));
      }
    }
    Color? fill;
    Color? line;
    var lineW = 0.75;
    for (final sp in container.descendants.whereType<XmlElement>()) {
      if (sp.name.local != 'spPr') continue;
      for (final c in sp.childElements) {
        if (c.name.local == 'solidFill') {
          fill = _solid(c, sheet);
        } else if (c.name.local == 'ln') {
          final lw = docxIntAttr(c, 'w');
          if (lw != null) lineW = emuToPt(lw);
          final lf = docxChild(c, 'solidFill');
          if (lf != null) line = _solid(lf, sheet);
          if (docxChild(c, 'noFill') != null) line = null;
        }
      }
      break;
    }
    double inset(XmlElement? bp, String name, double d) {
      final v = int.tryParse(docxAttr(bp, name) ?? '');
      return v == null ? d : emuToPt(v);
    }

    XmlElement? bodyPr;
    for (final el in container.descendants.whereType<XmlElement>()) {
      if (el.name.local == 'bodyPr') {
        bodyPr = el;
        break;
      }
    }
    return DocTextBox(
      widthPt: w,
      heightPt: hgt,
      blocks: blocks,
      float: anchored ? _parseFloat(container) : null,
      fill: fill,
      lineColor: line,
      lineWidthPt: lineW,
      insetLeftPt: inset(bodyPr, 'lIns', 7.2),
      insetTopPt: inset(bodyPr, 'tIns', 3.6),
      insetRightPt: inset(bodyPr, 'rIns', 7.2),
      insetBottomPt: inset(bodyPr, 'bIns', 3.6),
    );
  }

  Color? _solid(XmlElement fill, DocxStyleSheet sheet) {
    for (final c in fill.childElements) {
      final attrs = {for (final a in c.attributes) a.name.local: a.value};
      if (c.name.local == 'srgbClr' || c.name.local == 'schemeClr') {
        return sheet.colorResolver.resolveColorElement(
          attrs,
          docxColorChildren(c),
        );
      }
    }
    return null;
  }

  String _resolveFieldText(String instr, String fallback) {
    final upper = instr.trim().toUpperCase();
    if (upper.contains('PAGE')) return '';
    if (upper.contains('NUMPAGES')) return '';
    return fallback;
  }

  void _applyNumbering(List<DocBodyBlock> blocks, DocxNumbering numbering) {
    // Per numId, per level: current counter, or null while the level has not
    // started (its first paragraph takes `w:start` / `startOverride`).
    final counters = <int, List<int?>>{};
    for (final block in blocks) {
      if (block is! DocParagraph) continue;
      final numId = block.numId;
      if (numId == null) continue;
      final ilvl = block.ilvl ?? 0;
      final list = counters.putIfAbsent(
        numId,
        () => List<int?>.filled(9, null),
      );
      while (list.length <= ilvl) {
        list.add(null);
      }
      final current = list[ilvl];
      list[ilvl] = current == null
          ? numbering.startFor(numId: numId, ilvl: ilvl)
          : current + 1;
      for (var i = ilvl + 1; i < list.length; i++) {
        list[i] = null;
      }
      final resolved = <int>[
        for (var i = 0; i < list.length; i++)
          list[i] ?? numbering.startFor(numId: numId, ilvl: i),
      ];
      final label = numbering.formatLabel(
        numId: numId,
        ilvl: ilvl,
        counters: resolved,
      );
      if (label != null) {
        block.isList = true;
        block.listLabel = label;
        final ind = numbering.levelIndent(numId: numId, ilvl: ilvl);
        if (ind != null &&
            block.paraStyle.indentLeftPt == 0 &&
            block.paraStyle.indentFirstPt == 0) {
          final leftPt = ind.left != null ? twipToPt(ind.left!) : 0.0;
          final hangPt = ind.hanging != null ? twipToPt(ind.hanging!) : 0.0;
          final ps = block.paraStyle;
          block.paraStyle = ComputedParaStyle(
            alignment: ps.alignment,
            lineSpacingMultiple: ps.lineSpacingMultiple,
            lineSpacingExactPt: ps.lineSpacingExactPt,
            spaceBeforePt: ps.spaceBeforePt,
            spaceAfterPt: ps.spaceAfterPt,
            indentLeftPt: leftPt,
            indentRightPt: ps.indentRightPt,
            indentFirstPt: hangPt > 0 ? -hangPt : ps.indentFirstPt,
            contextualSpacing: ps.contextualSpacing,
            borderBottomColor: ps.borderBottomColor,
            borderBottomWidthPt: ps.borderBottomWidthPt,
            borderBottomSpacePt: ps.borderBottomSpacePt,
            tabs: ps.tabs,
            defaultTabPt: ps.defaultTabPt,
            rtl: ps.rtl,
          );
        }
      }
    }
  }
}

DocxCharStyleProps _charFromRPr(
  XmlElement rPr,
  ThemeColorResolver resolver,
  ThemeFontScheme fonts,
) {
  String? family;
  final rFonts = docxChild(rPr, 'rFonts');
  if (rFonts != null) {
    family = docxAttr(rFonts, 'ascii') ?? docxAttr(rFonts, 'hAnsi');
  }
  Color? color;
  final colorEl = docxChild(rPr, 'color');
  if (colorEl != null) {
    final attrs = {for (final a in colorEl.attributes) a.name.local: a.value};
    color = resolver.resolveColorElement(attrs, docxColorChildren(colorEl));
  }
  final extras = parseRunExtras(rPr, resolver);
  return DocxCharStyleProps(
    fontFamily: family,
    fontSizeHalfPt: docxIntAttr(docxChild(rPr, 'sz'), 'val'),
    bold: docxToggle(docxChild(rPr, 'b')),
    italic: docxToggle(docxChild(rPr, 'i')),
    underline: docxUnderline(docxChild(rPr, 'u')),
    strike: docxToggle(docxChild(rPr, 'strike')),
    color: color,
    doubleStrike: extras.doubleStrike,
    highlight: extras.highlight,
    spacingTwip: extras.spacingTwip,
    smallCaps: extras.smallCaps,
    vertAlign: extras.vertAlign,
  );
}
