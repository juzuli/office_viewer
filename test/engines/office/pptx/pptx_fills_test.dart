import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/shapes.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';

import '../helpers/pptx_deck.dart';

final _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, //
  0x44, 0x52, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 0x1F, 0x15, 0xC4, 0x89,
  0, 0, 0, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xFF, 0xFF,
  0x3F, 0, 5, 0xFE, 2, 0xFE, 0xA7, 0x35, 0x81, 0x84, 0, 0, 0, 0, 0x49, 0x45,
  0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

const _rels = [('rIdImg', 'image', '../media/image1.png')];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String shapeWith(String fillXml) =>
      sp(spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}$fillXml');

  group('gradient fills', () {
    test('a linear gradient keeps angle, stops and alpha', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            shapeWith(
              '<a:gradFill><a:gsLst>'
              '<a:gs pos="0"><a:srgbClr val="FF0000"/></a:gs>'
              '<a:gs pos="40000"><a:srgbClr val="00FF00"><a:alpha val="50000"/></a:srgbClr></a:gs>'
              '<a:gs pos="100000"><a:srgbClr val="0000FF"/></a:gs>'
              '</a:gsLst><a:lin ang="2700000" scaled="0"/></a:gradFill>',
            ),
          ],
        ),
      );
      final op = r.list.flat.whereType<PathOp>().single;
      final g = op.paint.gradient!;
      expect(g.radial, isFalse);
      expect(g.angleDeg, 45);
      expect(g.stops, [0, 0.4, 1]);
      expect(g.colors[0], const Color(0xFFFF0000));
      expect((g.colors[1].a * 255).round(), closeTo(128, 1));
      expect(g.colors[2], const Color(0xFF0000FF));
      expect(g.bounds, const Rect.fromLTWH(0, 0, 200, 100));
      expect(op.paint.fill, isNull);
    });

    test('a path gradient is radial with its focus rectangle', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            shapeWith(
              '<a:gradFill><a:gsLst>'
              '<a:gs pos="0"><a:srgbClr val="FFFFFF"/></a:gs>'
              '<a:gs pos="100000"><a:srgbClr val="000000"/></a:gs></a:gsLst>'
              '<a:path path="circle"><a:fillToRect l="50000" t="50000" r="50000" b="50000"/></a:path></a:gradFill>',
            ),
          ],
        ),
      );
      final g = r.list.flat.whereType<PathOp>().single.paint.gradient!;
      expect(g.radial, isTrue);
      expect(g.focus, (l: 0.5, t: 0.5, r: 0.5, b: 0.5));
    });

    test('a single-stop gradient is a solid fill', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            shapeWith(
              '<a:gradFill><a:gsLst><a:gs pos="0"><a:srgbClr val="123456"/></a:gs></a:gsLst>'
              '<a:lin ang="0"/></a:gradFill>',
            ),
          ],
        ),
      );
      final op = r.list.flat.whereType<PathOp>().single;
      expect(op.paint.gradient, isNull);
      expect(op.paint.fill, const Color(0xFF123456));
    });
  });

  group('picture and pattern fills', () {
    test('a picture fill is stretched with its srcRect crop', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            sp(
              spPr:
                  '${xfrm(0, 0, 2540000, 1270000)}${prst('ellipse')}'
                  '<a:blipFill><a:blip r:embed="rIdImg"/>'
                  '<a:srcRect l="10000" t="20000" r="30000" b="0"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>',
            ),
          ],
          slideRels: _rels,
          media: {'ppt/media/image1.png': _png},
        ),
      );
      final img = r.list.flat.whereType<ImageOp>().single;
      expect(img.image.path, 'ppt/media/image1.png');
      expect(img.srcCrop, const Rect.fromLTRB(0.1, 0.2, 0.7, 1.0));
      expect(img.dst, const Rect.fromLTWH(0, 0, 200, 100));
      expect(img.clip, isNotNull, reason: 'clipped to the ellipse');
      expect(img.tile, isNull);
    });

    test('a tiled picture fill carries a tile spec', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            shapeWith(
              '<a:blipFill><a:blip r:embed="rIdImg"/>'
              '<a:tile tx="0" ty="0" sx="100000" sy="100000" flip="none" algn="tl"/></a:blipFill>',
            ),
          ],
          slideRels: _rels,
          media: {'ppt/media/image1.png': _png},
        ),
      );
      final img = r.list.flat.whereType<ImageOp>().single;
      expect(img.tile, isNotNull);
      expect(img.clip, isNull, reason: 'a rectangle needs no clip path');
    });

    test('p:pic crops with srcRect and clips to its preset', () async {
      final pic =
          '<p:pic><p:nvPicPr><p:cNvPr id="4" name="P"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>'
          '<p:blipFill><a:blip r:embed="rIdImg"/><a:srcRect l="25000" r="25000"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
          '<p:spPr>${xfrm(0, 0, 2540000, 1270000)}${prst('roundRect')}</p:spPr></p:pic>';
      final r = await renderSlide(
        deckOf(
          slideShapes: [pic],
          slideRels: _rels,
          media: {'ppt/media/image1.png': _png},
        ),
      );
      final img = r.list.flat.whereType<ImageOp>().single;
      expect(img.srcCrop, const Rect.fromLTRB(0.25, 0, 0.75, 1));
      expect(img.clip, isNotNull);
      expect(img.dst, const Rect.fromLTWH(0, 0, 200, 100));
    });

    test('a pattern fill keeps its preset and colours', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            shapeWith(
              '<a:pattFill prst="dkUpDiag"><a:fgClr><a:srgbClr val="FF0000"/></a:fgClr>'
              '<a:bgClr><a:srgbClr val="FFFFFF"/></a:bgClr></a:pattFill>',
            ),
          ],
        ),
      );
      final p = r.list.flat.whereType<PathOp>().single.paint.pattern!;
      expect(p.preset, 'dkUpDiag');
      expect(p.foreground, const Color(0xFFFF0000));
      expect(p.background, const Color(0xFFFFFFFF));
    });
  });

  group('p:style references', () {
    String style(int fill, int ln, String clr) =>
        '<p:style><a:lnRef idx="$ln"><a:schemeClr val="$clr"/></a:lnRef>'
        '<a:fillRef idx="$fill"><a:schemeClr val="$clr"/></a:fillRef>'
        '<a:effectRef idx="0"><a:schemeClr val="$clr"/></a:effectRef>'
        '<a:fontRef idx="minor"><a:schemeClr val="lt1"/></a:fontRef></p:style>';

    test('fillRef 1 is solid, 2 is the theme gradient with phClr', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            [
              sp(
                spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
                style: style(1, 2, 'accent1'),
              ),
              sp(
                id: 3,
                spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
                style: style(2, 0, 'accent2'),
              ),
            ].join(),
          ],
        ),
      );
      final paths = r.list.flat.whereType<PathOp>().toList();
      expect(paths[0].paint.fill, const Color(0xFF4472C4));
      expect(paths[0].paint.stroke, const Color(0xFF4472C4));
      expect(paths[0].paint.strokeWidth, 1);
      final g = paths[1].paint.gradient!;
      // lumMod 110% / 90% of accent2 (ED7D31): lighter then darker.
      expect(g.colors.first.g, greaterThan(g.colors.last.g));
      expect(paths[1].paint.stroke, isNull, reason: 'lnRef idx 0');
    });

    test('explicit spPr wins over the style; noFill and noLine stick', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            [
              sp(
                spPr:
                    '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}${solid('00FF00')}<a:ln><a:noFill/></a:ln>',
                style: style(1, 2, 'accent1'),
              ),
              sp(
                id: 3,
                spPr:
                    '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}<a:noFill/>',
                style: style(1, 1, 'accent1'),
              ),
            ].join(),
          ],
        ),
      );
      final paths = r.list.flat.whereType<PathOp>().toList();
      expect(paths[0].paint.fill, const Color(0xFF00FF00));
      expect(paths[0].paint.stroke, isNull);
      expect(paths[1].paint.fill, isNull);
      expect(paths[1].paint.stroke, const Color(0xFF4472C4));
    });

    test('fontRef colours text that states no colour', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            [
              sp(
                spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
                style: style(1, 0, 'accent1'),
                txBody: txt('<a:p><a:r><a:t>On blue</a:t></a:r></a:p>'),
              ),
              sp(
                id: 3,
                spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
                style: style(1, 0, 'accent1'),
                txBody: txt(
                  para(
                    'Explicit',
                    rInner:
                        '<a:solidFill><a:srgbClr val="FF0000"/></a:solidFill>',
                  ),
                ),
              ),
            ].join(),
          ],
        ),
      );
      final texts = r.list.flat.whereType<TextOp>().toList();
      expect(
        texts[0].block.paras.single.firstStyle.color,
        const Color(0xFFFFFFFF),
      );
      expect(
        texts[1].block.paras.single.firstStyle.color,
        const Color(0xFFFF0000),
      );
    });

    test('lumMod / lumOff keep the hue (not grey)', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            shapeWith(
              '<a:solidFill><a:schemeClr val="accent1"><a:lumMod val="20000"/><a:lumOff val="80000"/></a:schemeClr></a:solidFill>',
            ),
          ],
        ),
      );
      final c = r.list.flat.whereType<PathOp>().single.paint.fill!;
      // A pale blue: blue channel highest, not r == g == b.
      expect(c.b, greaterThan(c.r));
      expect(c.b, greaterThan(0.9));
    });
  });

  group('backgrounds', () {
    test(
      'slide, layout and master backgrounds are inherited in order',
      () async {
        Future<Color> bgOf({
          String s = '',
          String l = '',
          String m = '',
        }) async {
          final r = await renderSlide(
            deckOf(slideShapes: [''], slideBg: s, layoutBg: l, masterBg: m),
          );
          final fills = r.list.ops.whereType<FillRectOp>().toList();
          return fills.last.color;
        }

        String bg(String hex) =>
            '<p:bg><p:bgPr>${solid(hex)}<a:effectLst/></p:bgPr></p:bg>';
        expect(await bgOf(m: bg('111111')), const Color(0xFF111111));
        expect(
          await bgOf(l: bg('222222'), m: bg('111111')),
          const Color(0xFF222222),
        );
        expect(
          await bgOf(s: bg('333333'), l: bg('222222'), m: bg('111111')),
          const Color(0xFF333333),
        );
      },
    );

    test('bgRef picks the theme background fill (gradient)', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [''],
          masterBg: '<p:bg><p:bgRef idx="1003"><a:schemeClr val="accent1"/></p:bgRef></p:bg>',
        ),
      );
      final op = r.list.flat.whereType<PathOp>().first;
      expect(op.paint.gradient, isNotNull);
      expect(op.paint.gradient!.colors.first, const Color(0xFF4472C4));
    });

    test('a gradient bgPr and a picture bgPr both paint', () async {
      final g = await renderSlide(
        deckOf(
          slideShapes: [''],
          slideBg:
              '<p:bg><p:bgPr><a:gradFill><a:gsLst><a:gs pos="0"><a:srgbClr val="FF0000"/></a:gs>'
              '<a:gs pos="100000"><a:srgbClr val="0000FF"/></a:gs></a:gsLst><a:lin ang="5400000"/></a:gradFill></p:bgPr></p:bg>',
        ),
      );
      expect(
        g.list.flat.whereType<PathOp>().first.paint.gradient!.angleDeg,
        90,
      );
      final p = await renderSlide(
        deckOf(
          slideShapes: [''],
          slideBg: '<p:bg><p:bgPr><a:blipFill><a:blip r:embed="rIdImg"/><a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg>',
          slideRels: _rels,
          media: {'ppt/media/image1.png': _png},
        ),
      );
      expect(
        p.list.flat.whereType<ImageOp>().single.dst,
        const Rect.fromLTWH(0, 0, 720, 540),
      );
    });

    test('a dark master clrMap maps bg1 / tx1', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [''],
          masterBg: '<p:bg><p:bgPr><a:solidFill><a:schemeClr val="bg1"/></a:solidFill></p:bgPr></p:bg>',
          masterTxStyles: '<p:clrMap bg1="dk1" tx1="lt1" bg2="dk2" tx2="lt2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>',
        ),
      );
      expect(
        r.list.ops.whereType<FillRectOp>().last.color,
        const Color(0xFF000000),
      );
    });
  });

  test('slide shapes use the document model types', () async {
    final r = await renderSlide(
      deckOf(slideShapes: [shapeWith(solid('FF0000'))]),
    );
    expect(r.doc.slides.single.shapes.single, isA<PptxShape>());
    expect(
      (r.doc.slides.single.shapes.single as PptxShape).fill,
      isA<SolidShapeFill>(),
    );
  });
}
