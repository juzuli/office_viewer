import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Dumps the parts of a PPTX package that the legacy PPT parity test
/// compares: the slides in presentation order with their text paragraphs and
/// shape counts.
///
/// The shape (stable, committed under `test/fixtures/legacy/expected/`):
///
/// ```json
/// {
///   "slides": [
///     {
///       "paragraphs": ["Title text", "Body line"],
///       "shapes": 3,
///       "textShapes": 2,
///       "pictures": 1,
///       "groups": 0
///     }
///   ]
/// }
/// ```
///
/// `shapes` counts `p:sp` and `p:cxnSp` elements at any depth, `textShapes`
/// the `p:sp` with non-empty text, `pictures` the `p:pic` and `groups` the
/// `p:grpSp` (the slide's root group is not counted). `paragraphs` holds the
/// text of every non-empty `a:p` of the slide, in document order.
Map<String, Object?> dumpPptx(Uint8List pptx) {
  final archive = ZipDecoder().decodeBytes(pptx);
  String? text(String path) {
    final f = archive.findFile(path);
    if (f == null) return null;
    return String.fromCharCodes(f.content as List<int>);
  }

  final presentation = XmlDocument.parse(text('ppt/presentation.xml')!);
  final rels = XmlDocument.parse(text('ppt/_rels/presentation.xml.rels')!);
  final relTarget = <String, String>{
    for (final r in rels.findAllElements('Relationship'))
      r.getAttribute('Id')!: r.getAttribute('Target')!,
  };

  final slides = <Map<String, Object?>>[];
  for (final id in presentation.findAllElements('sldId', namespace: '*')) {
    String? rid;
    for (final a in id.attributes) {
      if (a.name.local == 'id' && a.name.prefix == 'r') rid = a.value;
    }
    final target = relTarget[rid];
    if (target == null) continue;
    final path = target.startsWith('/') ? target.substring(1) : 'ppt/$target';
    final xml = text(path);
    if (xml == null) continue;
    final doc = XmlDocument.parse(xml);

    final paragraphs = <String>[];
    for (final p in doc.findAllElements('p', namespace: '*')) {
      if (p.name.local != 'p' || p.name.prefix != 'a') continue;
      final t = p
          .findAllElements('t', namespace: '*')
          .map((e) => e.innerText)
          .join();
      if (t.isNotEmpty) paragraphs.add(t);
    }
    var shapes = 0, textShapes = 0, pictures = 0, groups = 0;
    for (final e in doc.descendants.whereType<XmlElement>()) {
      if (e.name.prefix != 'p') continue;
      switch (e.name.local) {
        case 'sp':
          shapes++;
          final body = e.getElement('txBody', namespace: '*');
          final t =
              body
                  ?.findAllElements('t', namespace: '*')
                  .map((x) => x.innerText)
                  .join() ??
              '';
          if (t.isNotEmpty) textShapes++;
        case 'cxnSp':
          shapes++;
        case 'pic':
          pictures++;
        case 'grpSp':
          groups++;
      }
    }
    slides.add({
      'paragraphs': paragraphs,
      'shapes': shapes,
      'textShapes': textShapes,
      'pictures': pictures,
      'groups': groups,
    });
  }
  return {'slides': slides};
}
