import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Rect;
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

/// Regression: text may spill out of its box, and a screen tile that starts
/// below the box must still draw the spilled lines.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const emu = 12700; // per point

  String shape(String extra, {String anchor = 't', String body = ''}) =>
      '''
<p:sp><p:nvSpPr><p:cNvPr id="2" name="t"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
<p:spPr><a:xfrm$extra><a:off x="${100 * emu}" y="${50 * emu}"/>
<a:ext cx="${500 * emu}" cy="${40 * emu}"/></a:xfrm>
<a:prstGeom prst="rect"/></p:spPr>
<p:txBody><a:bodyPr wrap="square" anchor="$anchor" $body/>
${'<a:p><a:r><a:rPr sz="4000"/><a:t>MMMMMMMM</a:t></a:r></a:p>' * 3}
</p:txBody></p:sp>''';

  final group =
      '''
<p:grpSp><p:nvGrpSpPr><p:cNvPr id="3" name="g"/><p:cNvGrpSpPr/><p:nvPr/>
</p:nvGrpSpPr><p:grpSpPr><a:xfrm>
<a:off x="0" y="0"/><a:ext cx="${720 * emu}" cy="${405 * emu}"/>
<a:chOff x="0" y="0"/><a:chExt cx="${720 * emu}" cy="${405 * emu}"/>
</a:xfrm></p:grpSpPr>${shape('')}</p:grpSp>''';

  Uint8List zip(Map<String, String> files) {
    final archive = Archive();
    files.forEach((name, xml) {
      final bytes = utf8.encode(xml);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Uint8List deck(String content) {
    const a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
    const p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
    const r =
        'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    const rels = 'http://schemas.openxmlformats.org/package/2006/relationships';
    const type = 'application/vnd.openxmlformats-officedocument.presentationml';
    final files = {
      '[Content_Types].xml':
          '''
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
<Default Extension="xml" ContentType="application/xml"/>
<Override PartName="/ppt/presentation.xml" ContentType="$type.presentation.main+xml"/>
<Override PartName="/ppt/slides/slide1.xml" ContentType="$type.slide+xml"/>
</Types>''',
      '_rels/.rels':
          '<Relationships xmlns="$rels"><Relationship Id="rId1" '
          'Type="$r/officeDocument" Target="ppt/presentation.xml"/>'
          '</Relationships>',
      'ppt/presentation.xml':
          '<p:presentation xmlns:a="$a" xmlns:p="$p" xmlns:r="$r">'
          '<p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst>'
          '<p:sldSz cx="${720 * emu}" cy="${405 * emu}"/></p:presentation>',
      'ppt/_rels/presentation.xml.rels':
          '<Relationships xmlns="$rels"><Relationship Id="rId1" '
          'Type="$r/slide" Target="slides/slide1.xml"/></Relationships>',
      'ppt/slides/slide1.xml':
          '<p:sld xmlns:a="$a" xmlns:p="$p" xmlns:r="$r"><p:cSld><p:spTree>'
          '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/>'
          '</p:nvGrpSpPr><p:grpSpPr/>$content</p:spTree></p:cSld></p:sld>',
    };
    return zip(files);
  }

  /// A sheet with one centred text box at y 150..190 pt.
  Uint8List book(String body) {
    const a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
    const x = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    const xdr =
        'http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing';
    const r =
        'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    const rels = 'http://schemas.openxmlformats.org/package/2006/relationships';
    const type = 'application/vnd.openxmlformats-officedocument';
    String rel(String kind, String target) =>
        '<Relationships xmlns="$rels"><Relationship Id="rId1" '
        'Type="$r/$kind" Target="$target"/></Relationships>';
    return zip({
      '[Content_Types].xml':
          '''
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
<Default Extension="xml" ContentType="application/xml"/>
<Override PartName="/xl/workbook.xml" ContentType="$type.spreadsheetml.sheet.main+xml"/>
<Override PartName="/xl/worksheets/sheet1.xml" ContentType="$type.spreadsheetml.worksheet+xml"/>
<Override PartName="/xl/drawings/drawing1.xml" ContentType="$type.drawing+xml"/>
</Types>''',
      '_rels/.rels': rel('officeDocument', 'xl/workbook.xml'),
      'xl/workbook.xml':
          '<workbook xmlns="$x" xmlns:r="$r"><sheets>'
          '<sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>',
      'xl/_rels/workbook.xml.rels': rel('worksheet', 'worksheets/sheet1.xml'),
      'xl/worksheets/sheet1.xml':
          '<worksheet xmlns="$x" xmlns:r="$r"><sheetData><row r="40">'
          '<c r="J40" t="inlineStr"><is><t>x</t></is></c></row></sheetData>'
          '<drawing r:id="rId1"/></worksheet>',
      'xl/worksheets/_rels/sheet1.xml.rels': rel(
        'drawing',
        '../drawings/drawing1.xml',
      ),
      'xl/drawings/drawing1.xml':
          '<xdr:wsDr xmlns:xdr="$xdr" xmlns:a="$a"><xdr:absoluteAnchor>'
          '<xdr:pos x="${20 * emu}" y="${150 * emu}"/>'
          '<xdr:ext cx="${360 * emu}" cy="${40 * emu}"/>'
          '<xdr:sp><xdr:nvSpPr><xdr:cNvPr id="1" name="t"/><xdr:cNvSpPr/>'
          '</xdr:nvSpPr><xdr:spPr><a:prstGeom prst="rect"/></xdr:spPr>'
          '<xdr:txBody><a:bodyPr anchor="ctr" $body/>'
          '${'<a:p><a:r><a:rPr sz="4000"/><a:t>MMMMMMMM</a:t></a:r></a:p>' * 3}'
          '</xdr:txBody></xdr:sp><xdr:clientData/></xdr:absoluteAnchor>'
          '</xdr:wsDr>',
    });
  }

  Future<OfficeDocumentHandle> open(
    Uint8List bytes, {
    String name = 'spill.pptx',
  }) async {
    final handle = await OfficeEngineRegistry.instance.open(
      DocumentSource.bytes(bytes, fileName: name),
    );
    if (handle.parts.isEmpty && !handle.partsFinal) {
      await handle.partsUpdates.firstWhere(
        (_) => handle.parts.isNotEmpty || handle.partsFinal,
      );
    }
    return handle;
  }

  /// Dark pixels in [region] of slide 1, rendered as its own tile.
  Future<int> ink(Object content, Rect region) async {
    final handle = content is String
        ? await open(deck(content))
        : await open(content as Uint8List, name: 'spill.xlsx');
    try {
      final tile = await handle.renderTile(
        TileRequest(partIndex: 0, region: region, scale: 1),
      );
      final ui.Image image = switch (tile) {
        ImageTile() => tile.image,
        PixelTile() => await tile.toImage(),
      };
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      ))!.buffer.asUint8List();
      var dark = 0;
      for (var i = 0; i < pixels.length; i += 4) {
        if (pixels[i] < 128) dark++;
      }
      image.dispose();
      return dark;
    } finally {
      await handle.close();
    }
  }

  // The box is y 50..90; three 40 pt lines reach well past y 140.
  const below = Rect.fromLTWH(0, 120, 720, 80);

  for (final (name, content) in [
    ('a plain shape', shape('')),
    ('a shape inside a group', group),
    ('a flipped shape', shape(' flipH="1"')),
  ]) {
    test('a tile below the box draws text spilling out of $name', () async {
      expect(await ink(content, below), greaterThan(100));
    });
  }

  // PowerPoint spills centred text equally above and below the box, and
  // bottom-anchored text upwards.
  const above = Rect.fromLTWH(0, 0, 720, 45);

  for (final anchor in ['ctr', 'b']) {
    test('anchor $anchor spills above the box', () async {
      expect(await ink(shape('', anchor: anchor), above), greaterThan(100));
    });

    test('anchor $anchor: selectable text sits where it is drawn', () async {
      final handle = await open(deck(shape('', anchor: anchor)));
      addTearDown(handle.close);
      final text = await handle.loadText(0);
      expect(text!.fragments.first.bounds.top, lessThan(50));
    });
  }

  test('vertOverflow="clip" cuts slide text at its box', () async {
    final clipped = shape('', anchor: 'ctr', body: 'vertOverflow="clip"');
    expect(
      await ink(clipped, const Rect.fromLTWH(0, 55, 720, 30)),
      greaterThan(100),
    );
    expect(await ink(clipped, above), 0);
    expect(await ink(clipped, below), 0);
  });

  const over = Rect.fromLTWH(0, 100, 400, 40);
  const under = Rect.fromLTWH(0, 200, 400, 40);
  const inside = Rect.fromLTWH(0, 155, 400, 30);

  test('centred sheet text spills above and below its box', () async {
    expect(await ink(book(''), over), greaterThan(100));
    expect(await ink(book(''), under), greaterThan(100));
  });

  test('vertOverflow="clip" cuts sheet text at its box', () async {
    final clipped = book('vertOverflow="clip"');
    expect(await ink(clipped, inside), greaterThan(100));
    expect(await ink(clipped, over), 0);
    expect(await ink(clipped, under), 0);
  });

  test('a tile past the end of the text stays blank', () async {
    expect(await ink(shape(''), const Rect.fromLTWH(0, 320, 720, 80)), 0);
  });
}
