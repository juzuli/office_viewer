import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Rect;
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

const _emu = 12700; // per point
const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const _p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
const _r =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _rels = 'http://schemas.openxmlformats.org/package/2006/relationships';
const _type = 'application/vnd.openxmlformats-officedocument.presentationml';

/// Character, list and body properties of a slide's text: capitals, letter
/// spacing, superscript / subscript and `anchorCtr`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String run(String text, [String props = '', String fill = '']) =>
      '<a:r><a:rPr sz="4000" $props>$fill</a:rPr><a:t>$text</a:t></a:r>';

  const red = '<a:solidFill><a:srgbClr val="FF0000"/></a:solidFill>';

  String para(String runs, [String pPr = '']) => '<a:p>$pPr$runs</a:p>';

  /// A 500 x 200 pt box at (100, 100).
  String box(
    String paragraphs, {
    String body = '',
    String lstStyle = '',
    String ph = '',
  }) =>
      '''
<p:sp><p:nvSpPr><p:cNvPr id="2" name="t"/><p:cNvSpPr/><p:nvPr>$ph</p:nvPr>
</p:nvSpPr><p:spPr><a:xfrm><a:off x="${100 * _emu}" y="${100 * _emu}"/>
<a:ext cx="${500 * _emu}" cy="${200 * _emu}"/></a:xfrm>
<a:prstGeom prst="rect"/></p:spPr>
<p:txBody><a:bodyPr $body/><a:lstStyle>$lstStyle</a:lstStyle>
$paragraphs</p:txBody></p:sp>''';

  String table(String paragraphs) =>
      '''
<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="4" name="tbl"/>
<p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
<p:xfrm><a:off x="${100 * _emu}" y="${100 * _emu}"/>
<a:ext cx="${500 * _emu}" cy="${200 * _emu}"/></p:xfrm>
<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"><a:tbl>
<a:tblGrid><a:gridCol w="${500 * _emu}"/></a:tblGrid>
<a:tr h="${200 * _emu}"><a:tc><a:txBody><a:bodyPr/><a:lstStyle/>$paragraphs
</a:txBody><a:tcPr/></a:tc></a:tr></a:tbl></a:graphicData></a:graphic>
</p:graphicFrame>''';

  String part(String tag, String content, [String extra = '']) =>
      '<p:$tag xmlns:a="$_a" xmlns:p="$_p" xmlns:r="$_r"><p:cSld><p:spTree>'
      '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/>'
      '</p:nvGrpSpPr><p:grpSpPr/>$content</p:spTree></p:cSld>$extra</p:$tag>';

  String rel(String kind, String target) =>
      '<Relationships xmlns="$_rels"><Relationship Id="rId1" '
      'Type="$_r/$kind" Target="$target"/></Relationships>';

  /// A one-slide deck; [layout] and [masterBodyStyle] add the parts the
  /// slide inherits from.
  Uint8List deck(String content, {String? layout, String? masterBodyStyle}) {
    final inherits = layout != null || masterBodyStyle != null;
    final files = {
      '[Content_Types].xml':
          '''
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
<Default Extension="xml" ContentType="application/xml"/>
<Override PartName="/ppt/presentation.xml" ContentType="$_type.presentation.main+xml"/>
<Override PartName="/ppt/slides/slide1.xml" ContentType="$_type.slide+xml"/>
</Types>''',
      '_rels/.rels': rel('officeDocument', 'ppt/presentation.xml'),
      'ppt/presentation.xml':
          '<p:presentation xmlns:a="$_a" xmlns:p="$_p" xmlns:r="$_r">'
          '<p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst>'
          '<p:sldSz cx="${720 * _emu}" cy="${405 * _emu}"/></p:presentation>',
      'ppt/_rels/presentation.xml.rels': rel('slide', 'slides/slide1.xml'),
      'ppt/slides/slide1.xml': part('sld', content),
      if (inherits) ...{
        'ppt/slides/_rels/slide1.xml.rels': rel(
          'slideLayout',
          '../slideLayouts/slideLayout1.xml',
        ),
        'ppt/slideLayouts/slideLayout1.xml': part('sldLayout', layout ?? ''),
        'ppt/slideLayouts/_rels/slideLayout1.xml.rels': rel(
          'slideMaster',
          '../slideMasters/slideMaster1.xml',
        ),
        'ppt/slideMasters/slideMaster1.xml': part(
          'sldMaster',
          '',
          '<p:txStyles><p:bodyStyle>${masterBodyStyle ?? ''}</p:bodyStyle>'
              '</p:txStyles>',
        ),
      },
    };
    final archive = Archive();
    files.forEach((name, xml) {
      final bytes = utf8.encode(xml);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Future<OfficeDocumentHandle> open(Uint8List bytes) async {
    final handle = await OfficeEngineRegistry.instance.open(
      DocumentSource.bytes(bytes, fileName: 'run.pptx'),
    );
    if (handle.parts.isEmpty && !handle.partsFinal) {
      await handle.partsUpdates.firstWhere(
        (_) => handle.parts.isNotEmpty || handle.partsFinal,
      );
    }
    addTearDown(handle.close);
    return handle;
  }

  /// The selectable lines of slide 1.
  Future<List<({String text, Rect bounds})>> lines(Uint8List bytes) async {
    final part = (await (await open(bytes)).loadText(0))!;
    return [
      for (final f in part.fragments)
        (text: part.text.substring(f.start, f.end), bounds: f.bounds),
    ];
  }

  /// The whole slide at one pixel per point, RGBA.
  Future<Uint8List> pixels(Uint8List bytes) async {
    final tile = await (await open(bytes)).renderTile(
      const TileRequest(
        partIndex: 0,
        region: Rect.fromLTWH(0, 0, 720, 405),
        scale: 1,
      ),
    );
    final ui.Image image = switch (tile) {
      ImageTile() => tile.image,
      PixelTile() => await tile.toImage(),
    };
    final data = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    image.dispose();
    return data!.buffer.asUint8List();
  }

  /// Bounds of the pixels [test] accepts.
  Rect bbox(Uint8List px, bool Function(int r, int g, int b) test) {
    var l = 720, t = 405, r = -1, b = -1;
    for (var y = 0; y < 405; y++) {
      for (var x = 0; x < 720; x++) {
        final i = (y * 720 + x) * 4;
        if (!test(px[i], px[i + 1], px[i + 2])) continue;
        if (x < l) l = x;
        if (x > r) r = x;
        if (y < t) t = y;
        if (y > b) b = y;
      }
    }
    expect(r, greaterThanOrEqualTo(0), reason: 'nothing drawn');
    return Rect.fromLTRB(l.toDouble(), t.toDouble(), r + 1.0, b + 1.0);
  }

  bool isRed(int r, int g, int b) => r > 160 && g < 90 && b < 90;
  bool isBlack(int r, int g, int b) => r < 90 && g < 90 && b < 90;

  const bodyPh = '<p:ph type="body" idx="1"/>';
  String layoutBox({String lstStyle = '', String body = ''}) =>
      box(para(run('x')), ph: bodyPh, lstStyle: lstStyle, body: body);
  String lvl1(String props) =>
      '<a:lvl1pPr><a:buNone/><a:defRPr sz="4000" $props/></a:lvl1pPr>';

  group('all capitals', () {
    const lower = 'straße abc';
    const upper = 'STRAßE ABC';

    test('cap="all" draws capitals and keeps the text', () async {
      final capped = deck(box(para(run(lower, 'cap="all"'))));
      final literal = await pixels(deck(box(para(run(upper)))));
      expect(await pixels(deck(box(para(run(lower))))), isNot(literal));
      expect(await pixels(capped), literal);
      expect((await lines(capped)).single.text, lower);
    });

    test('inherited from the layout, and switched off on a run', () async {
      final layout = layoutBox(lstStyle: lvl1('cap="all"'));
      Future<Uint8List> slide(String text, [String props = '']) =>
          pixels(deck(box(para(run(text, props)), ph: bodyPh), layout: layout));
      final capitals = await slide(upper, 'cap="none"');
      final plain = await slide(lower, 'cap="none"');
      expect(plain, isNot(capitals));
      expect(await slide(lower), capitals);
    });

    test('inherited from the master text style', () async {
      Future<Uint8List> slide(String text, String master) => pixels(
        deck(box(para(run(text)), ph: bodyPh), masterBodyStyle: lvl1(master)),
      );
      expect(await slide(lower, 'cap="all"'), await slide(upper, ''));
    });

    test('in a table cell', () async {
      final literal = await pixels(deck(table(para(run(upper)))));
      expect(await pixels(deck(table(para(run(lower))))), isNot(literal));
      expect(await pixels(deck(table(para(run(lower, 'cap="all"'))))), literal);
    });

    test('cap="small" is neither lower case nor full capitals', () async {
      final small = await pixels(deck(box(para(run('abc', 'cap="small"')))));
      expect(small, isNot(await pixels(deck(box(para(run('abc')))))));
      expect(small, isNot(await pixels(deck(box(para(run('ABC')))))));
    });
  });

  group('letter spacing', () {
    Future<double> width(
      String content, {
      String? layout,
      String? master,
    }) async =>
        (await lines(deck(content, layout: layout, masterBodyStyle: master)))
            .single
            .bounds
            .width;

    const word = 'abcdefgh';

    test('spc widens or tightens every letter', () async {
      final base = await width(box(para(run(word))));
      expect(
        await width(box(para(run(word, 'spc="600"')))),
        closeTo(base + 48, 1),
      );
      expect(
        await width(box(para(run(word, 'spc="-100"')))),
        closeTo(base - 8, 1),
      );
    });

    test('inherited, and switched off with spc="0"', () async {
      final base = await width(box(para(run(word))));
      final layout = layoutBox(lstStyle: lvl1('spc="600"'));
      final slide = box(para(run(word)), ph: bodyPh);
      expect(await width(slide, layout: layout), closeTo(base + 48, 1));
      expect(
        await width(slide, master: lvl1('spc="600"')),
        closeTo(base + 48, 1),
      );
      expect(
        await width(
          box(para(run(word, 'spc="0"')), ph: bodyPh),
          layout: layout,
        ),
        closeTo(base, 1),
      );
    });

    test('in a table cell', () async {
      final base = await width(table(para(run(word))));
      expect(
        await width(table(para(run(word, 'spc="600"')))),
        closeTo(base + 48, 1),
      );
    });
  });

  group('superscript and subscript', () {
    /// A black "HH" followed by a red run with [props].
    Future<({Rect black, Rect red})> pair(
      String props, {
      String? layout,
      bool cell = false,
    }) async {
      final runs = para(run('HH') + run('HH', props, red));
      final px = await pixels(
        deck(
          cell ? table(runs) : box(runs, ph: layout == null ? '' : bodyPh),
          layout: layout,
        ),
      );
      return (black: bbox(px, isBlack), red: bbox(px, isRed));
    }

    test('baseline raises or lowers a smaller run', () async {
      final flat = await pair('');
      expect(flat.red.top, closeTo(flat.black.top, 1));
      final sup = await pair('baseline="30000"');
      expect(sup.red.height, lessThan(sup.black.height * 0.8));
      expect(sup.red.bottom, lessThan(sup.black.bottom - 6));
      final sub = await pair('baseline="-25000"');
      expect(sub.red.height, lessThan(sub.black.height * 0.8));
      expect(sub.red.bottom, greaterThan(sub.black.bottom + 6));
    });

    test('moves by the stated fraction of the font size', () async {
      final low = await pair('baseline="20000"');
      final high = await pair('baseline="50%"');
      // 0.3 of 40 pt apart.
      expect(low.red.top - high.red.top, closeTo(12, 1.5));
    });

    test('inherited, and switched off with baseline="0"', () async {
      final layout = layoutBox(lstStyle: lvl1('baseline="30000"'));
      // The black run states 0 so that only the red one is shifted.
      final runs = para(run('HH', 'baseline="0"') + run('HH', '', red));
      var px = await pixels(deck(box(runs, ph: bodyPh), layout: layout));
      expect(bbox(px, isRed).bottom, lessThan(bbox(px, isBlack).bottom - 6));
      px = await pixels(
        deck(
          box(para(run('HH') + run('HH', 'baseline="0"', red)), ph: bodyPh),
          layout: layoutBox(lstStyle: lvl1('')),
        ),
      );
      expect(bbox(px, isRed).top, closeTo(bbox(px, isBlack).top, 1));
    });

    test('in a table cell', () async {
      final sup = await pair('baseline="30000"', cell: true);
      expect(sup.red.bottom, lessThan(sup.black.bottom - 6));
    });

    test('a character outside the BMP is drawn', () async {
      // Two code units, one character: the whole run is this one glyph.
      final px = await pixels(
        deck(box(para(run('\u{1F600}', 'baseline="30000"', red)))),
      );
      expect(bbox(px, isRed).width, greaterThan(10));
    });
  });

  group('anchorCtr', () {
    // Text area: x 107.2 .. 592.8.
    const left = 107.2, right = 592.8;

    String two(String algn) =>
        para(run('MMMMMMMM'), '<a:pPr algn="$algn"/>') +
        para(run('MM'), '<a:pPr algn="$algn"/>');

    test('centres left-aligned text as one block', () async {
      final plain = await lines(deck(box(two('l'))));
      final wide = plain.first.bounds.width;
      final centred = await lines(deck(box(two('l'), body: 'anchorCtr="1"')));
      final start = left + (right - left - wide) / 2;
      expect(centred[0].bounds.left, closeTo(start, 1));
      expect(centred[1].bounds.left, closeTo(start, 1));
    });

    test('keeps right-aligned lines flush with each other', () async {
      final plain = await lines(deck(box(two('r'))));
      final wide = plain.first.bounds.width;
      final centred = await lines(deck(box(two('r'), body: 'anchorCtr="1"')));
      final end = right - (right - left - wide) / 2;
      expect(centred[0].bounds.right, closeTo(end, 1));
      expect(centred[1].bounds.right, closeTo(end, 1));
    });

    test('leaves centred paragraphs where they are', () async {
      final plain = await lines(deck(box(two('ctr'))));
      final centred = await lines(deck(box(two('ctr'), body: 'anchorCtr="1"')));
      expect(centred[1].bounds.left, closeTo(plain[1].bounds.left, 0.5));
    });

    test('centres unwrapped text in the shape', () async {
      final centred = await lines(
        deck(box(two('l'), body: 'anchorCtr="1" wrap="none"')),
      );
      expect(centred[0].bounds.center.dx, closeTo(350, 1));
      expect(centred[1].bounds.left, closeTo(centred[0].bounds.left, 1));
    });

    test('moves the bullet with its text', () async {
      final bulleted = para(
        run('MMMM'),
        '<a:pPr marL="457200" indent="-457200">'
        '<a:buClr><a:srgbClr val="FF0000"/></a:buClr>'
        '<a:buChar char="•"/></a:pPr>',
      );
      final plain = bbox(await pixels(deck(box(bulleted))), isRed);
      final moved = bbox(
        await pixels(deck(box(bulleted, body: 'anchorCtr="1"'))),
        isRed,
      );
      final text = bbox(
        await pixels(deck(box(bulleted, body: 'anchorCtr="1"'))),
        isBlack,
      );
      expect(moved.left, greaterThan(plain.left + 50));
      expect(moved.right, lessThan(text.left));
    });

    test('inherited from the layout, and switched off with "0"', () async {
      final layout = layoutBox(body: 'anchorCtr="1"');
      Future<double> x(String body) async => (await lines(
        deck(
          box(two('l'), ph: bodyPh, body: body),
          layout: layout,
          masterBodyStyle: lvl1(''),
        ),
      )).first.bounds.left;
      expect(await x(''), greaterThan(left + 50));
      expect(await x('anchorCtr="0"'), closeTo(left, 1));
    });
  });
}
