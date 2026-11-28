import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/model/text_block.dart';

import '../helpers/pptx_deck.dart';

// 200 x 100 pt shape at the origin.
String _box(String body) =>
    sp(spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}', txBody: body);

Future<List<TextOp>> _texts(
  String shapeXml, {
  String masterTx = '<p:txStyles/>',
  String layout = '',
  String master = '',
}) async {
  final r = await renderSlide(
    deckOf(
      slideShapes: [shapeXml],
      masterTxStyles: masterTx,
      layoutShapes: layout,
      masterShapes: master,
    ),
  );
  return r.list.flat.whereType<TextOp>().toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('bodyPr', () {
    test('default insets are 7.2 pt across and 3.6 pt down', () async {
      final t = (await _texts(_box(txt(para('Hi')))))[0];
      expect(t.bounds.left, closeTo(7.2, 1e-9));
      expect(t.bounds.top, closeTo(3.6, 1e-9));
      expect(t.bounds.width, closeTo(200 - 14.4, 1e-9));
      expect(t.bounds.height, closeTo(100 - 7.2, 1e-9));
      expect(t.block.vAlign, TextVAlign.top);
    });

    test('lIns / tIns / rIns / bIns move the text box', () async {
      final t = (await _texts(
        _box(
          txt(
            para('Hi'),
            bodyPr:
                '<a:bodyPr lIns="127000" tIns="254000" rIns="0" bIns="63500"/>',
          ),
        ),
      ))[0];
      expect(t.bounds, const Rect.fromLTRB(10, 20, 200, 95));
    });

    test('anchor t / ctr / b map to the vertical alignment', () async {
      for (final (a, v) in [
        ('t', TextVAlign.top),
        ('ctr', TextVAlign.middle),
        ('b', TextVAlign.bottom),
      ]) {
        final t = (await _texts(
          _box(txt(para('Hi'), bodyPr: '<a:bodyPr anchor="$a"/>')),
        ))[0];
        expect(t.block.vAlign, v, reason: a);
      }
    });

    test('normAutofit scales the font and the line spacing', () async {
      final plain = (await _texts(
        _box(txt(para('Hi', rAttrs: ' sz="2000"'))),
      ))[0];
      final fit = (await _texts(
        _box(
          txt(
            para('Hi', rAttrs: ' sz="2000"'),
            bodyPr: '<a:bodyPr><a:normAutofit fontScale="92500" lnSpcReduction="10000"/></a:bodyPr>',
          ),
        ),
      ))[0];
      expect(plain.block.paras.single.firstStyle.fontSizePt, 20);
      expect(fit.block.paras.single.firstStyle.fontSizePt, closeTo(18.5, 0.01));
      expect(
        fit.block.paras.single.style.lineSpacingMultiple,
        closeTo(plain.block.paras.single.style.lineSpacingMultiple * 0.9, 1e-9),
      );
    });

    test('wrap="none" lets the line run past the shape', () async {
      final t = (await _texts(
        _box(txt(para('Long line'), bodyPr: '<a:bodyPr wrap="none"/>')),
      ))[0];
      expect(t.bounds.width, greaterThan(1000));
      expect(t.bounds.left, 7.2, reason: 'left aligned grows to the right');
    });

    test('vertical text is rotated about the shape centre', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            _box(txt(para('Up'), bodyPr: '<a:bodyPr vert="vert270"/>')),
          ],
        ),
      );
      final shape = r.list.ops.whereType<GroupOp>().single;
      final rotated = shape.children.whereType<GroupOp>().single;
      // -90 degrees: cos 0, sin -1.
      expect(rotated.transform![0], closeTo(0, 1e-9));
      expect(rotated.transform![1], closeTo(-1, 1e-9));
      final op = rotated.children.whereType<TextOp>().single;
      // Laid out in the swapped box: 100 wide (the shape's height) first.
      expect(op.bounds.width, closeTo(100 - 14.4, 1e-9));
    });
  });

  group('paragraphs', () {
    test('spcBef / spcAft / lnSpc / marL / indent are read', () async {
      final t = (await _texts(
        _box(
          txt(
            para(
              'Spaced',
              pAttrs: ' marL="457200" indent="-228600"',
              pInner:
                  '<a:lnSpc><a:spcPct val="90000"/></a:lnSpc>'
                  '<a:spcBef><a:spcPts val="600"/></a:spcBef>'
                  '<a:spcAft><a:spcPct val="50000"/></a:spcAft>',
              rAttrs: ' sz="2000"',
            ),
          ),
        ),
      ))[0];
      final ps = t.block.paras.single.style;
      expect(ps.lineSpacingMultiple, closeTo(0.9 * 1.15, 1e-9));
      expect(ps.spaceBeforePt, 6);
      expect(ps.spaceAfterPt, closeTo(10, 1e-9)); // 50% of 20 pt
      expect(ps.indentLeftPt, 36);
      expect(ps.indentFirstPt, -18);
    });

    test('exact line spacing in points', () async {
      final t = (await _texts(
        _box(
          txt(
            para('Exact', pInner: '<a:lnSpc><a:spcPts val="2400"/></a:lnSpc>'),
          ),
        ),
      ))[0];
      expect(t.block.paras.single.style.lineSpacingExactPt, 24);
    });

    test(
      'buChar draws a marker in the hanging gutter; buNone removes it',
      () async {
        final t = (await _texts(
          _box(
            txt(
              para(
                    'Bullet',
                    pAttrs: ' marL="342900" indent="-342900"',
                    pInner: '<a:buClr><a:srgbClr val="FF0000"/></a:buClr><a:buChar char="&#8226;"/>',
                  ) +
                  para('Plain', pInner: '<a:buNone/>'),
            ),
          ),
        ))[0];
        final b = t.block.paras[0];
        expect(b.marker!.text, '•');
        expect(b.marker!.style.color, const Color(0xFFFF0000));
        expect(b.marker!.gutterPt, 27);
        expect(b.style.indentLeftPt, 27);
        expect(t.block.paras[1].marker, isNull);
      },
    );

    test(
      'buAutoNum counts, restarts after a break and at deeper levels',
      () async {
        String numbered(
          String text, {
          int lvl = 0,
          String type = 'arabicPeriod',
        }) => para(
          text,
          pAttrs:
              ' lvl="$lvl" marL="${342900 + lvl * 342900}" indent="-342900"',
          pInner: '<a:buAutoNum type="$type"/>',
        );
        final t = (await _texts(
          _box(
            txt(
              numbered('one') +
                  numbered('two') +
                  numbered('sub a', lvl: 1, type: 'alphaLcParenR') +
                  numbered('sub b', lvl: 1, type: 'alphaLcParenR') +
                  numbered('three') +
                  para('plain') +
                  numbered('again'),
            ),
          ),
        ))[0];
        final markers = [for (final p in t.block.paras) p.marker?.text];
        expect(markers, ['1.', '2.', 'a)', 'b)', '3.', null, '1.']);
      },
    );

    test('a:br continues the paragraph without a second bullet', () async {
      final t = (await _texts(
        _box(
          txt(
            '<a:p><a:pPr marL="342900" indent="-342900"><a:buChar char="&#8226;"/></a:pPr>'
            '<a:r><a:rPr/><a:t>First</a:t></a:r><a:br/><a:r><a:rPr/><a:t>Second</a:t></a:r></a:p>',
          ),
        ),
      ))[0];
      expect(t.block.paras, hasLength(2));
      expect(t.block.paras[0].marker, isNotNull);
      expect(t.block.paras[1].marker, isNull);
      expect(t.block.paras[1].style.spaceBeforePt, 0);
    });

    test('an empty paragraph keeps its line', () async {
      final t = (await _texts(
        _box(
          txt(para('A') + '<a:p><a:endParaRPr sz="3000"/></a:p>' + para('B')),
        ),
      ))[0];
      expect(t.block.paras, hasLength(3));
      expect(t.block.paras[1].text, '');
      expect(t.block.paras[1].firstStyle.fontSizePt, 30);
    });

    test(
      'a:fld slidenum shows the slide number; datetime keeps its text',
      () async {
        final r = await renderSlide(
          deckOf(
            slideShapes: [
              '',
              _box(
                txt(
                  '<a:p><a:fld id="{1}" type="slidenum"><a:rPr/><a:t>‹#›</a:t></a:fld></a:p>'
                  '<a:p><a:fld id="{2}" type="datetime1"><a:rPr/><a:t>5/6/2024</a:t></a:fld></a:p>',
                ),
              ),
            ],
          ),
          index: 1,
        );
        final t = r.list.flat.whereType<TextOp>().single;
        expect(t.block.paras[0].text, '2');
        expect(t.block.paras[1].text, '5/6/2024');
      },
    );
  });

  group('inheritance chain', () {
    const master =
        '<p:txStyles><p:titleStyle><a:lvl1pPr algn="ctr"><a:defRPr sz="4400"/></a:lvl1pPr></p:titleStyle>'
        '<p:bodyStyle>'
        '<a:lvl1pPr marL="342900" indent="-342900"><a:spcBef><a:spcPts val="1000"/></a:spcBef>'
        '<a:buChar char="&#8226;"/><a:defRPr sz="2800"/></a:lvl1pPr>'
        '<a:lvl2pPr marL="685800" indent="-285750"><a:buChar char="&#8211;"/><a:defRPr sz="2400"/></a:lvl2pPr>'
        '</p:bodyStyle></p:txStyles>';

    String body(String paras, {String nvPr = '<p:ph idx="1"/>'}) =>
        sp(nvPr: nvPr, spPr: '', txBody: txt(paras));

    test(
      'master bodyStyle supplies bullet, margins, spacing and size',
      () async {
        final t = (await _texts(
          body(para('Top') + para('Nested', pAttrs: ' lvl="1"')),
          masterTx: master,
          layout: sp(
            nvPr: '<p:ph idx="1"/>',
            spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
          ),
        ))[0];
        final p0 = t.block.paras[0], p1 = t.block.paras[1];
        expect(p0.marker!.text, '•');
        expect(p0.style.indentLeftPt, 27);
        expect(p0.style.spaceBeforePt, 10);
        expect(p0.firstStyle.fontSizePt, 28);
        expect(p1.marker!.text, '–');
        expect(p1.firstStyle.fontSizePt, 24);
        expect(p1.style.indentLeftPt, 54);
        expect(p1.marker!.gutterPt, closeTo(22.5, 1e-9));
      },
    );

    test(
      'a layout lstStyle overrides the master; the slide overrides both',
      () async {
        final layoutShape = sp(
          nvPr: '<p:ph idx="1"/>',
          spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
          txBody: txt(
            '<a:p><a:r><a:t>Layout prompt</a:t></a:r></a:p>',
            bodyPr: '<a:bodyPr anchor="ctr"><a:normAutofit/></a:bodyPr>',
            lst: '<a:lvl1pPr marL="0" indent="0"><a:buNone/><a:defRPr sz="2000"><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></a:defRPr></a:lvl1pPr>',
          ),
        );
        final t = (await _texts(
          body(para('Inherits') + para('Own size', rAttrs: ' sz="1000"')),
          masterTx: master,
          layout: layoutShape,
        ))[0];
        final p0 = t.block.paras[0], p1 = t.block.paras[1];
        expect(p0.marker, isNull, reason: 'layout buNone');
        expect(p0.firstStyle.fontSizePt, 20);
        expect(p0.firstStyle.color, const Color(0xFF0000FF));
        expect(p1.firstStyle.fontSizePt, 10);
        expect(p1.firstStyle.color, const Color(0xFF0000FF));
        expect(t.block.vAlign, TextVAlign.middle, reason: 'anchor from layout');
      },
    );

    test('a title takes alignment and size from titleStyle', () async {
      final t = (await _texts(
        sp(
          nvPr: '<p:ph type="title"/>',
          spPr: '',
          txBody: txt(para('Heading')),
        ),
        masterTx: master,
        layout: sp(
          nvPr: '<p:ph type="title"/>',
          spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
        ),
      ))[0];
      expect(t.block.paras.single.style.alignment, TextAlign.center);
      expect(t.block.paras.single.firstStyle.fontSizePt, 44);
    });

    test('an empty slide placeholder paints no prompt text', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [sp(nvPr: '<p:ph idx="1"/>', spPr: '')],
          layoutShapes: sp(
            nvPr: '<p:ph idx="1"/>',
            spPr: '${xfrm(0, 0, 2540000, 1270000)}${prst('rect')}',
            txBody: txt('<a:p><a:r><a:t>Click to edit</a:t></a:r></a:p>'),
          ),
        ),
      );
      expect(r.list.flat.whereType<TextOp>(), isEmpty);
    });
  });
}
