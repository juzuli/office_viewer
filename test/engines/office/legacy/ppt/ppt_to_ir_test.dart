import 'dart:typed_data';
import 'dart:ui' show Color, Rect, TextAlign;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/zip_index.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_media.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_records.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_to_ir.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/shapes.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';

import '../../helpers/display_list_util.dart';
import 'ppt_writer.dart';

PptConversion _conv(PptDoc doc, {bool includeHidden = false}) =>
    pptToIr(PptReader().readFile(buildPpt(doc)), includeHidden: includeHidden);

Future<OpenSuccess> _open(PptDoc doc) async {
  final out = await runOpenPipeline(jobForBytes(buildPpt(doc)));
  expect(
    out,
    isA<OpenSuccess>(),
    reason: out is OpenFailure ? out.message : '',
  );
  return out as OpenSuccess;
}

const _box = (800, 800, 2400, 1600);

void main() {
  group('pptToIr', () {
    test('slides, size, names and transforms in points', () {
      final c = _conv(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 3,
                  anchor: (80, 160, 880, 560),
                  flags: spFlipH,
                  props: [Prop(0x0004, fixed(15))],
                ),
              ],
            ),
            SlideSpec(shapes: [ShapeSpec(type: 1, anchor: _box)]),
          ],
        ),
      );
      final d = c.document;
      expect(d.slideSize.width, 720);
      expect(d.slideSize.height, 540);
      expect(d.slides, hasLength(2));
      expect(d.slides.map((s) => s.name), ['Slide 1', 'Slide 2']);
      final s = d.slides.first.shapes.single as PptxShape;
      expect(s.presetGeometry, 'ellipse');
      expect(
        [s.transform.x, s.transform.y, s.transform.width, s.transform.height],
        [10, 20, 100, 50],
      );
      expect(s.transform.rotationDeg, closeTo(15, 1e-9));
      expect(s.transform.flipH, isTrue);
      expect(s.transform.flipV, isFalse);
    });

    test('hidden slides are left out unless asked for', () {
      final doc = PptDoc(
        slides: [SlideSpec(), SlideSpec(hidden: true), SlideSpec()],
      );
      expect(_conv(doc).document.slides, hasLength(2));
      expect(_conv(doc, includeHidden: true).document.slides, hasLength(3));
      expect(_conv(doc).document.slides.map((s) => s.name), [
        'Slide 1',
        'Slide 2',
      ], reason: 'visible slides are numbered consecutively');
    });

    test('fills and outlines map to the IR', () {
      final c = _conv(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  props: [
                    Prop(0x0181, rgb(10, 20, 30)),
                    const Prop(0x01BF, 0x00110011),
                    Prop(0x01C0, rgb(200, 0, 0)),
                    const Prop(0x01CB, 25400),
                    const Prop(0x01FF, 0x00080008),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final s = c.document.slides.single.shapes.single as PptxShape;
      expect((s.fill as SolidShapeFill).color.toARGB32(), 0xFF0A141E);
      expect(s.outline!.widthPt, 2);
      expect(s.outline!.fill!.color.toARGB32(), 0xFFC80000);
    });

    test('groups keep their child space; children are nodes', () {
      final c = _conv(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  anchor: (800, 800, 1600, 1600),
                  groupSpace: (0, 0, 400, 400),
                  children: [
                    ShapeSpec(type: 1, childAnchor: (0, 0, 200, 200)),
                    ShapeSpec(type: 3, childAnchor: (200, 200, 400, 400)),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final g = c.document.slides.single.shapes.single as PptxGroup;
      expect(g.transform.childExtentW, 50);
      expect(g.transform.x, 100);
      expect(g.children, hasLength(2));
      expect((g.children[1] as PptxShape).presetGeometry, 'ellipse');
      expect((g.children[1] as PptxShape).transform.x, 25);
    });

    test('pictures become part paths and the media map holds their bytes', () {
      final png = solidPngBytes();
      final c = _conv(
        PptDoc(
          blips: [
            BlipSpec.png(png),
            BlipSpec.jpeg([0xFF, 0xD8, 1]),
          ],
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.picture(_box, 2),
                ShapeSpec.picture(_box, 1),
                ShapeSpec.picture(_box, 2),
                ShapeSpec.picture(_box, 9),
              ],
            ),
          ],
        ),
      );
      final shapes = c.document.slides.single.shapes;
      expect(
        shapes,
        hasLength(3),
        reason: 'a picture without a BLIP is dropped',
      );
      expect((shapes[0] as PptxPicture).imagePartPath, 'ppt/media/image2.jpg');
      expect((shapes[1] as PptxPicture).imagePartPath, 'ppt/media/image1.png');
      expect(c.media.keys.toSet(), {
        'ppt/media/image1.png',
        'ppt/media/image2.jpg',
      });
      expect(c.media['ppt/media/image1.png'], png);
    });

    test('the media zip serves the parts through a ZipIndex', () {
      final files = {
        'ppt/media/image1.png': Uint8List.fromList([1, 2, 3, 4]),
        'ppt/media/image2.jpg': Uint8List.fromList(
          List.generate(300, (i) => i),
        ),
      };
      final zip = mediaZipIndex(files);
      expect(zip.length, 2);
      expect(zip.read('ppt/media/image1.png'), [1, 2, 3, 4]);
      expect(zip.read('PPT/media/IMAGE2.jpg'), files['ppt/media/image2.jpg']);
      expect(zip.read('ppt/media/none.png'), isNull);
      expect(mediaZipIndex({}).length, 0);
      expect(ZipIndex.parse(buildStoredZip({})).length, 0);
    });

    test('master objects sit under the slide shapes; placeholders do not', () {
      final doc = PptDoc(
        master: MasterSpec(
          shapes: [
            ShapeSpec(
              type: 1,
              anchor: (0, 0, 400, 400),
              props: [
                Prop(0x0181, rgb(0, 0, 200)),
                const Prop(0x01BF, 0x00100010),
              ],
            ),
            ShapeSpec(
              type: 1,
              anchor: _box,
              placeholderId: 0x02,
              text: const TextSpec('Click to edit', textType: 1),
            ),
          ],
        ),
        slides: [
          SlideSpec(flags: 0x7, shapes: [ShapeSpec(type: 3, anchor: _box)]),
          SlideSpec(flags: 0x6, shapes: [ShapeSpec(type: 3, anchor: _box)]),
        ],
      );
      final slides = _conv(doc).document.slides;
      expect(slides[0].shapes, hasLength(2));
      expect((slides[0].shapes[0] as PptxShape).presetGeometry, 'rect');
      expect((slides[0].shapes[1] as PptxShape).presetGeometry, 'ellipse');
      expect(
        slides[1].shapes,
        hasLength(1),
        reason: 'slide hides master objects',
      );
    });

    test('the background: own, master, or the scheme colour', () {
      final doc = PptDoc(
        master: MasterSpec(
          background: [
            Prop(0x0181, rgb(0, 0, 255)),
            const Prop(0x01BF, 0x00100010),
          ],
        ),
        slides: [
          SlideSpec(
            flags: 0x3,
            background: [
              Prop(0x0181, rgb(255, 0, 0)),
              const Prop(0x01BF, 0x00100010),
            ],
          ),
          SlideSpec(flags: 0x7),
        ],
      );
      final slides = _conv(doc).document.slides;
      expect(
        (slides[0].backgroundFill! as SolidShapeFill).color,
        const Color(0xFFFF0000),
      );
      expect(
        (slides[1].backgroundFill! as SolidShapeFill).color,
        const Color(0xFF0000FF),
      );
      final plain = _conv(PptDoc(slides: [SlideSpec()])).document.slides.single;
      expect(
        (plain.backgroundFill! as SolidShapeFill).color,
        const Color(0xFFFFFFFF),
      );
    });

    test(
      'a placeholder without an anchor takes the master placeholder rect',
      () {
        final doc = PptDoc(
          master: MasterSpec(
            shapes: [
              ShapeSpec(
                type: 1,
                anchor: (800, 400, 4800, 1200),
                placeholderId: 0x01,
              ),
            ],
          ),
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  placeholderId: 0x0D,
                  text: const TextSpec('Hi', textType: 0),
                ),
              ],
            ),
          ],
        );
        final s = _conv(doc).document.slides.single.shapes.single as PptxShape;
        expect(
          [s.transform.x, s.transform.y, s.transform.width, s.transform.height],
          [100, 50, 500, 100],
        );
      },
    );

    test('only title and subtitle placeholders keep placeholderType', () {
      final doc = PptDoc(
        slides: [
          SlideSpec(
            shapes: [
              ShapeSpec(type: 1, anchor: _box, placeholderId: 0x0D),
              ShapeSpec(type: 1, anchor: _box, placeholderId: 0x0F),
              ShapeSpec(type: 1, anchor: _box, placeholderId: 0x10),
              ShapeSpec(type: 1, anchor: _box, placeholderId: 0x0E),
            ],
          ),
        ],
      );
      final types = _conv(doc).document.slides.single.shapes
          .map((s) => (s as PptxShape).placeholderType)
          .toList();
      expect(types, ['title', 'ctrTitle', 'subTitle', null]);
    });
  });

  group('through the OOXML pipeline', () {
    test('open pipeline: format ppt, slides, media zip, families', () async {
      final ok = await _open(
        PptDoc(
          blips: [BlipSpec.png(solidPngBytes())],
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.picture(_box, 1),
                ShapeSpec.textBox(_box, const TextSpec('Hello')),
              ],
            ),
          ],
        ),
      );
      expect(ok.format, OfficeFormat.ppt);
      expect(ok.slides, hasLength(1));
      expect(ok.zip.contains('ppt/media/image1.png'), isTrue);
      final ops = ok.slides!.single.display.flat.toList();
      expect(
        ops.whereType<ImageOp>().single.image.path,
        'ppt/media/image1.png',
      );
      // The picture sits in a group placed at its frame.
      expect(
        ok.slides!.single.display.ops
            .whereType<GroupOp>()
            .firstWhere((g) => g.children.any((c) => c is ImageOp))
            .bounds,
        const Rect.fromLTWH(100, 100, 200, 100),
      );
      expect(ok.families, isNotEmpty);
    });

    test('text keeps its resolved style through inheritance', () async {
      final style = styleTextProp(
        [(6, 0, pf(align: 2, bullet: true, bulletChar: 0x2022))],
        [(6, cf(size: 18, bold: true, color: colorIdx(rgbValue: (0, 0, 0))))],
      );
      final ok = await _open(
        PptDoc(
          master: MasterSpec(
            scheme: [0xFFFFFF, 0xFFFFFF, 0, 0, 0, 0, 0, 0],
            styles: [
              txMasterStyle(PptTextType.title, [
                (pf(align: 1), cf(size: 40, color: colorIdx(scheme: 1))),
              ]),
              txMasterStyle(PptTextType.body, [
                (
                  pf(bullet: true, bulletChar: 0x2022, leftMargin: 240),
                  cf(size: 28),
                ),
              ]),
            ],
          ),
          slides: [
            SlideSpec(
              shapes: [
                // Explicit 18 pt black in a title: must stay 18 pt black.
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  placeholderId: 0x0D,
                  text: TextSpec(
                    'Title',
                    textType: PptTextType.title,
                    style: style,
                  ),
                ),
                // Plain title: master title style (40 pt, scheme text).
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  placeholderId: 0x0D,
                  text: const TextSpec('Plain', textType: PptTextType.title),
                ),
                // Body placeholder with an explicit "no bullet".
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  placeholderId: 0x0E,
                  text: TextSpec(
                    'Body',
                    textType: PptTextType.body,
                    style: styleTextProp(
                      [(5, 0, pf(bullet: false))],
                      [(5, cf())],
                    ),
                  ),
                ),
                // Body placeholder with the master bullet.
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  placeholderId: 0x0E,
                  text: const TextSpec('Bulleted', textType: PptTextType.body),
                ),
              ],
            ),
          ],
        ),
      );
      final texts = placedTexts(ok.slides!.single.display);
      expect(texts.map((t) => t.text), ['Title', 'Plain', 'Body', 'Bulleted']);
      expect(texts[0].run.fontSizePt, 18, reason: 'exact, no nudge');
      expect(texts[0].run.bold, isTrue);
      expect(texts[0].run.color.toARGB32(), 0xFF000000);
      expect(texts[1].run.fontSizePt, 40);
      expect(texts[1].run.color.toARGB32(), 0xFFFFFFFF);
      expect(texts[1].align, TextAlign.center);
      expect(texts[0].op.block.paras.single.marker, isNull);
      expect(texts[2].op.block.paras.single.marker, isNull);
      expect(texts[3].op.block.paras.single.marker?.text, '•');
      expect(texts[3].run.fontSizePt, 28);
    });

    test('shape fills paint through PptxLayout', () async {
      final ok = await _open(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  props: [
                    Prop(0x0181, rgb(255, 0, 0)),
                    const Prop(0x01BF, 0x00110011),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final paths = ok.slides!.single.display.flat.whereType<PathOp>().toList();
      expect(paths.single.paint.fill, const Color(0xFFFF0000));
    });
  });
}

Uint8List solidPngBytes() => Uint8List.fromList([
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
]);
