import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/shapes.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_inheritance.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';

import '../helpers/display_list_util.dart';
import '../helpers/pptx_deck.dart';

const _titleStyle =
    '<p:txStyles><p:titleStyle><a:lvl1pPr algn="ctr"><a:defRPr sz="4400" b="0">'
    '<a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill><a:latin typeface="Georgia"/>'
    '</a:defRPr></a:lvl1pPr></p:titleStyle>'
    '<p:bodyStyle><a:lvl1pPr marL="342900" indent="-342900"><a:buChar char="&#8226;"/>'
    '<a:defRPr sz="2800"/></a:lvl1pPr></p:bodyStyle></p:txStyles>';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String title(String run) => sp(
    nvPr: '<p:ph type="title"/>',
    spPr: xfrm(100000, 100000, 8000000, 1000000),
    txBody: txt(run),
  );

  test('an explicit 18 pt black run in a title is not overridden', () async {
    final r = await renderSlide(
      deckOf(
        slideShapes: [
          title(
            para(
              'Explicit',
              rAttrs: ' sz="1800"',
              rInner: '<a:solidFill><a:srgbClr val="000000"/></a:solidFill>',
            ),
          ),
        ],
        masterTxStyles: _titleStyle,
        masterShapes: sp(
          nvPr: '<p:ph type="title"/>',
          spPr: xfrm(100000, 100000, 8000000, 1000000),
        ),
      ),
    );
    final run = textContaining(r.list, 'Explicit').run;
    expect(run.fontSizePt, 18);
    expect(run.color.toARGB32(), 0xFF000000);
  });

  test('a run that states nothing takes the master title style', () async {
    final r = await renderSlide(
      deckOf(
        slideShapes: [title('<a:p><a:r><a:t>Inherited</a:t></a:r></a:p>')],
        masterTxStyles: _titleStyle,
        masterShapes: sp(
          nvPr: '<p:ph type="title"/>',
          spPr: xfrm(100000, 100000, 8000000, 1000000),
        ),
      ),
    );
    final run = textContaining(r.list, 'Inherited').run;
    expect(run.fontSizePt, 44);
    expect(run.color.toARGB32(), 0xFFFFFFFF);
  });

  test('explicit size does not freeze colour or family', () async {
    final r = await renderSlide(
      deckOf(
        slideShapes: [title(para('SizeOnly', rAttrs: ' sz="3000"'))],
        masterTxStyles: _titleStyle,
        masterShapes: sp(
          nvPr: '<p:ph type="title"/>',
          spPr: xfrm(100000, 100000, 8000000, 1000000),
        ),
      ),
    );
    final run = textContaining(r.list, 'SizeOnly').run;
    expect(run.fontSizePt, 30);
    expect(run.color.toARGB32(), 0xFFFFFFFF, reason: 'colour still inherited');
  });

  test('runs marked explicit are left alone by the inheritance', () {
    final shape = PptxShape(
      transform: const ShapeTransform(width: 100, height: 20),
      placeholderType: 'title',
      textBody: PptxTextBody(
        paragraphs: [
          PptxParagraph(
            resolved: true,
            runs: [PptxTextRun(text: 'x', explicit: RunExplicit.all)],
          ),
        ],
      ),
    );
    final slide = PptxSlide(
      index: 0,
      partPath: 'p',
      size: const Size(100, 100),
      shapes: [shape],
    );
    final merged = const PptxInheritance().merge(slide);
    final run = (merged.shapes.single as PptxShape)
        .textBody!
        .paragraphs
        .single
        .runs
        .single;
    // The model default (11 pt black) survives: nothing was "unset".
    expect(run.style.fontSizePt, 11);
  });
}
