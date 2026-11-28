import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Dumps the parts of a DOCX package that the legacy DOC parity test
/// compares: the body blocks in order (paragraph text and style, tables as
/// rows of cells), the document title and the section page sizes.
///
/// The shape (stable, committed under `test/fixtures/legacy/expected/`):
///
/// ```json
/// {
///   "title": "Quarterly Report",
///   "blocks": [
///     {"kind": "p", "style": "Heading1", "text": "Hello"},
///     {"kind": "table", "rows": [[{"text": "a", "span": 1, "vMerge": ""}]]}
///   ],
///   "sections": [{"width": 12240, "height": 15840}]
/// }
/// ```
///
/// Text is the concatenation of `w:t` runs, `w:tab` as `\t` and `w:br` as
/// `\n`. `vMerge` is `""`, `"restart"` or `"continue"`. Page sizes are in
/// twips, absent when the converter wrote none.
Map<String, Object?> dumpDocx(Uint8List docx) {
  final archive = ZipDecoder().decodeBytes(docx);
  String? text(String path) {
    final f = archive.findFile(path);
    if (f == null) return null;
    return utf8.decode(f.content as List<int>, allowMalformed: true);
  }

  Iterable<XmlElement> all(XmlNode root, String local) => root.descendants
      .whereType<XmlElement>()
      .where((e) => e.name.local == local);

  final document = XmlDocument.parse(text('word/document.xml')!);
  final body = all(document, 'body').first;

  String paragraphText(XmlElement p) {
    final b = StringBuffer();
    void walk(XmlNode n) {
      if (n is XmlElement) {
        switch (n.name.local) {
          case 't':
            b.write(n.innerText);
            return;
          case 'tab':
            b.write('\t');
            return;
          case 'br':
            b.write('\n');
            return;
        }
      }
      for (final c in n.children) {
        walk(c);
      }
    }

    walk(p);
    return b.toString();
  }

  String? attr(XmlElement? e, String name) {
    if (e == null) return null;
    for (final a in e.attributes) {
      if (a.name.local == name) return a.value;
    }
    return null;
  }

  XmlElement? child(XmlElement e, String name) {
    for (final c in e.childElements) {
      if (c.name.local == name) return c;
    }
    return null;
  }

  final blocks = <Map<String, Object?>>[];
  for (final el in body.childElements) {
    switch (el.name.local) {
      case 'p':
        final style = attr(child(child(el, 'pPr') ?? el, 'pStyle'), 'val');
        blocks.add({
          'kind': 'p',
          'style': style ?? '',
          'text': paragraphText(el),
        });
      case 'tbl':
        final rows = <List<Map<String, Object?>>>[];
        for (final tr in el.childElements.where((c) => c.name.local == 'tr')) {
          final cells = <Map<String, Object?>>[];
          for (final tc in tr.childElements.where(
            (c) => c.name.local == 'tc',
          )) {
            final tcPr = child(tc, 'tcPr');
            final vm = tcPr == null ? null : child(tcPr, 'vMerge');
            cells.add({
              'text': tc.childElements
                  .where((c) => c.name.local == 'p')
                  .map(paragraphText)
                  .join('\n'),
              'span':
                  int.tryParse(
                    attr(
                          tcPr == null ? null : child(tcPr, 'gridSpan'),
                          'val',
                        ) ??
                        '',
                  ) ??
                  1,
              'vMerge': vm == null ? '' : (attr(vm, 'val') ?? 'continue'),
            });
          }
          rows.add(cells);
        }
        blocks.add({'kind': 'table', 'rows': rows});
    }
  }

  final sections = <Map<String, Object?>>[];
  for (final sp in all(document, 'sectPr')) {
    final pg = child(sp, 'pgSz');
    sections.add({
      if (pg != null) 'width': int.tryParse(attr(pg, 'w') ?? ''),
      if (pg != null) 'height': int.tryParse(attr(pg, 'h') ?? ''),
    });
  }

  String? title;
  final core = text('docProps/core.xml');
  if (core != null) {
    final t = all(XmlDocument.parse(core), 'title');
    if (t.isNotEmpty) title = t.first.innerText;
  }
  return {'title': title, 'blocks': blocks, 'sections': sections};
}
