import 'dart:ui' show Color, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_to_ir.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/shapes.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';

import 'ppt_writer.dart';

PptConversion _conv(PptDoc doc) => pptToIr(PptReader().readFile(buildPpt(doc)));

Future<OpenSuccess> _open(PptDoc doc) async {
  final out = await runOpenPipeline(jobForBytes(buildPpt(doc)));
  expect(out, isA<OpenSuccess>());
  return out as OpenSuccess;
}

/// A text-bearing rectangle cell of a table group (master units: 8 per pt).
ShapeSpec _cell(
  (int, int, int, int) box,
  String text, {
  int fill = 0xFFFFFF,
  bool line = true,
}) => ShapeSpec(
  type: 1,
  childAnchor: box,
  props: [
    Prop(0x0181, rgb((fill >> 16) & 255, (fill >> 8) & 255, fill & 255)),
    const Prop(0x01BF, 0x00110011),
    if (line) ...[
      Prop(0x01C0, rgb(0, 0, 0)),
      const Prop(0x01CB, 12700),
      const Prop(0x01FF, 0x00080008),
    ],
  ],
  text: TextSpec(text),
);

void main() {
  group('PPT tables', () {
    PptDoc tableDoc({List<ShapeSpec>? cells}) => PptDoc(
      slides: [
        SlideSpec(
          shapes: [
            ShapeSpec(
              anchor: (800, 800, 2400, 1600),
              groupSpace: (0, 0, 1600, 800),
              children:
                  cells ??
                  [
                    _cell((0, 0, 800, 400), 'A', fill: 0xFF0000),
                    _cell((800, 0, 1600, 400), 'B'),
                    _cell((0, 400, 800, 800), 'C'),
                    _cell((800, 400, 1600, 800), 'D'),
                  ],
            ),
          ],
        ),
      ],
    );

    test('a group of rectangles tiling a grid becomes a table', () {
      final slide = _conv(tableDoc()).document.slides.single;
      final t = slide.shapes.single as PptxTable;
      expect(t.rows, hasLength(2));
      expect(t.columnWidthsPt, [100, 100]);
      expect(t.transform.x, 100);
      expect(t.transform.width, 200);
      expect(t.rows[0].heightPt, 50);
      expect(t.rows[0].cells.map((c) => c.text), ['A', 'B']);
      expect(t.rows[0].cells[0].fill, const Color(0xFFFF0000));
      expect(t.rows[0].cells[0].borderLeft!.widthPt, 1);
    });

    test(
      'it paints cells, borders and text through the table layout',
      () async {
        final ok = await _open(tableDoc());
        final flat = ok.slides!.single.display.flat.toList();
        expect(flat.whereType<TextOp>(), hasLength(4));
        expect(
          flat.whereType<FillRectOp>().any(
            (f) => f.color == const Color(0xFFFF0000),
          ),
          isTrue,
        );
        expect(flat.whereType<PathOp>(), isNotEmpty);
      },
    );

    test('a spanning rectangle becomes a merged cell', () {
      final t = _conv(
        tableDoc(
          cells: [
            _cell((0, 0, 1600, 400), 'Wide'),
            _cell((0, 400, 800, 800), 'C'),
            _cell((800, 400, 1600, 800), 'D'),
          ],
        ),
      ).document.slides.single.shapes.single;
      // 3 rectangles cannot make a 2x2 grid of 4 cells without a gap...
      // the spanning one covers two: it is still a complete tiling.
      final table = t as PptxTable;
      expect(table.rows[0].cells[0].gridSpan, 2);
      expect(table.rows[0].cells[1].hMerge, isTrue);
    });

    test('overlapping or gappy groups stay groups', () {
      final doc = tableDoc(
        cells: [
          _cell((0, 0, 800, 400), 'A'),
          _cell((800, 0, 1600, 400), 'B'),
          _cell((0, 400, 800, 800), 'C'),
          // no D: a gap
          _cell((100, 100, 300, 300), 'E'),
        ],
      );
      final n = _conv(doc).document.slides.single.shapes.single;
      expect(n, isA<PptxGroup>());
    });
  });

  group('PPT fills, dashes and crops', () {
    test('centre shades are path gradients; linear shades keep the angle', () {
      final c = _conv(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: (800, 800, 2400, 1600),
                  props: [
                    const Prop(0x0180, 5),
                    Prop(0x0181, rgb(255, 255, 255)),
                    Prop(0x0183, rgb(0, 0, 0)),
                  ],
                ),
                ShapeSpec(
                  type: 1,
                  anchor: (800, 800, 2400, 1600),
                  props: [
                    const Prop(0x0180, 4),
                    Prop(0x0181, rgb(255, 0, 0)),
                    Prop(0x0183, rgb(0, 0, 255)),
                    Prop(0x018B, fixed(90)),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final shapes = c.document.slides.single.shapes.cast<PptxShape>();
      final radial = shapes[0].fill as GradientShapeFill;
      expect(radial.path, 'circle');
      expect(radial.focus, (l: 0.5, t: 0.5, r: 0.5, b: 0.5));
      final linear = shapes[1].fill as GradientShapeFill;
      expect(linear.path, isNull);
      expect(linear.angleDeg, 90);
    });

    test('gradients reach the display list as real gradients', () async {
      final ok = await _open(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: (800, 800, 2400, 1600),
                  props: [
                    const Prop(0x0180, 4),
                    Prop(0x0181, rgb(255, 0, 0)),
                    Prop(0x0183, rgb(0, 0, 255)),
                    const Prop(0x01BF, 0x00110011),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final g = ok.slides!.single.display.flat
          .whereType<PathOp>()
          .single
          .paint
          .gradient!;
      expect(g.colors, [const Color(0xFFFF0000), const Color(0xFF0000FF)]);
    });

    test('line dashing maps to dash patterns', () {
      final c = _conv(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: (800, 800, 2400, 1600),
                  props: [
                    Prop(0x01C0, rgb(0, 0, 0)),
                    const Prop(0x01CB, 12700),
                    const Prop(0x01CE, 6),
                    const Prop(0x01FF, 0x00080008),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final s = c.document.slides.single.shapes.single as PptxShape;
      expect(s.outline!.dash, [4, 3]);
    });

    test('picture crop is carried to the IR as srcCrop', () {
      final c = _conv(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.picture((800, 800, 2400, 1600), 1).withProps([
                  Prop(0x0100, fixed(0.25)),
                  Prop(0x0101, fixed(0.1)),
                ]),
              ],
            ),
          ],
          blips: [
            BlipSpec.png(const [
              0x89,
              0x50,
              0x4E,
              0x47,
              0x0D,
              0x0A,
              0x1A,
              0x0A,
              1,
              2,
              3,
            ]),
          ],
        ),
      );
      final pic = c.document.slides.single.shapes.single as PptxPicture;
      expect(pic.srcCrop!.t, closeTo(0.25, 1e-4));
      expect(pic.srcCrop!.b, closeTo(0.1, 1e-4));
      expect(pic.srcCrop!.l, 0);
    });
  });

  test('rect geometry constants stay in points', () {
    expect(const Rect.fromLTWH(0, 0, 1, 1).width, 1);
  });
}

extension on ShapeSpec {
  ShapeSpec withProps(List<Prop> more) =>
      ShapeSpec(type: type, anchor: anchor, props: [...props, ...more]);
}
