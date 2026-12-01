import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/limits.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/shapes.dart';
import 'package:office_viewer/src/engines/office/legacy/legacy_common.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_blip.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_model.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_records.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_text.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_records.dart';

import '../../helpers/cfb_writer.dart';
import 'ppt_writer.dart';

PptPresentation _read(
  PptDoc doc, {
  PptReader? reader,
  int edits = 1,
  SlideSpec? editedSlideSpec,
}) => (reader ?? PptReader()).readFile(
  buildPpt(doc, edits: edits, editedSlideSpec: editedSlideSpec),
);

const _box = (1000, 1000, 3000, 2000);

ShapeSpec _text(String t, {int type = 4, List<Prop> props = const []}) =>
    ShapeSpec.textBox(_box, TextSpec(t, textType: type), props: props);

Color _c(int r, int g, int b) => Color.fromARGB(255, r, g, b);

void main() {
  group('persist chain and document', () {
    test('slides come out in order with the DocumentAtom size in points', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(shapes: [_text('one')]),
            SlideSpec(shapes: [_text('two')]),
            SlideSpec(shapes: [_text('three')]),
          ],
        ),
      );
      expect(ppt.slideWidthPt, 720);
      expect(ppt.slideHeightPt, 540);
      expect(ppt.slides.map((s) => s.shapes.single.text!.text), [
        'one',
        'two',
        'three',
      ]);
      expect(ppt.slides.map((s) => s.slideId), [256, 257, 258]);
      expect(ppt.masters, hasLength(1));
      expect(ppt.warnings, isEmpty);
    });

    test('an empty deck has no slides', () {
      expect(_read(PptDoc()).slides, isEmpty);
    });

    test('later edits win: the newest persist directory replaces a slide', () {
      final doc = PptDoc(
        slides: [
          SlideSpec(shapes: [_text('old')]),
          SlideSpec(shapes: [_text('keep')]),
        ],
      );
      final ppt = _read(
        doc,
        edits: 3,
        editedSlideSpec: SlideSpec(shapes: [_text('new')]),
      );
      expect(ppt.slides.map((s) => s.shapes.single.text!.text), [
        'new',
        'keep',
      ]);
    });

    test('three edits that rewrite the same content still read', () {
      final doc = PptDoc(
        slides: [
          SlideSpec(shapes: [_text('same')]),
        ],
      );
      expect(_read(doc, edits: 4).slides.single.shapes, hasLength(1));
    });

    test('an edit chain that loops is a CorruptDocumentError', () {
      final bytes = buildPpt(
        PptDoc(
          slides: [
            SlideSpec(shapes: [_text('x')]),
          ],
        ),
        edits: 2,
        mutateStream: (s) {
          // Point the newest UserEditAtom's offsetLastEdit at itself.
          final cu = _lastRecordOfType(s, 0x0FF5);
          final out = Uint8List.fromList(s);
          ByteData.sublistView(out)
              .setUint32(cu.dataStart + 12, cu.offset, Endian.little);
          return out;
        },
      );
      expect(
        () => PptReader().readFile(bytes),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('a UserEditAtom that is not one is a CorruptDocumentError', () {
      final bytes = buildPpt(
        PptDoc(),
        mutateStream: (s) {
          final cu = _lastRecordOfType(s, 0x0FF5);
          final out = Uint8List.fromList(s);
          out[cu.offset + 2] = 0x11;
          return out;
        },
      );
      expect(
        () => PptReader().readFile(bytes),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('a missing document container is a CorruptDocumentError', () {
      final bytes = buildPpt(
        PptDoc(),
        mutateStream: (s) {
          final out = Uint8List.fromList(s);
          out[2] = 0x11; // break the DocumentContainer's type
          return out;
        },
      );
      expect(
        () => PptReader().readFile(bytes),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('fonts and hyperlink targets are read', () {
      final ppt = _read(
        PptDoc(
          fonts: const ['Calibri', 'Wingdings'],
          hyperlinks: const [
            HyperlinkSpec(1, target: 'https://example.com/a'),
            HyperlinkSpec(2, location: '256,1,Slide 1'),
          ],
        ),
      );
      expect(ppt.fonts, ['Calibri', 'Wingdings']);
      expect(ppt.hyperlinks[1], 'https://example.com/a');
      expect(ppt.hyperlinks[2], '#256,1,Slide 1');
    });
  });

  group('failure modes', () {
    test('an encrypted Current User token is PasswordRequiredError', () {
      expect(
        () => PptReader().readFile(buildPpt(PptDoc(), encryptedToken: true)),
        throwsA(isA<PasswordRequiredError>()),
      );
    });

    test('a UserEditAtom with an encrypt session ref is PasswordRequired', () {
      expect(
        () => PptReader().readFile(buildPpt(PptDoc(), encryptedUserEdit: true)),
        throwsA(isA<PasswordRequiredError>()),
      );
    });

    test('a CryptSession10Container persist entry is PasswordRequired', () {
      final bytes = buildPpt(
        PptDoc(
          slides: [
            SlideSpec(shapes: [_text('x')]),
          ],
        ),
        mutateStream: (s) {
          // Retype the first slide's container (persist id 3) as a
          // CryptSession10Container.
          final out = Uint8List.fromList(s);
          final slide = _recordsOfType(s, 0x03EE).first;
          out[slide.offset + 2] = 0x14;
          out[slide.offset + 3] = 0x2F;
          return out;
        },
      );
      expect(
        () => PptReader().readFile(bytes),
        throwsA(isA<PasswordRequiredError>()),
      );
    });

    test('no Current User stream is PowerPoint 95', () {
      expect(
        () => PptReader().readFile(buildPpt(PptDoc(), omitCurrentUser: true)),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'message',
            'PowerPoint 95 is not supported',
          ),
        ),
      );
    });

    test('a bad Current User token is a CorruptDocumentError', () {
      final good = buildPpt(PptDoc());
      final cfb = CfbReader.parse(good);
      final cu = Uint8List.fromList(cfb.readStream('Current User')!);
      cu[12] = 0;
      final bytes = buildCfbFile({
        'PowerPoint Document': cfb.readStream('PowerPoint Document')!,
        'Current User': cu,
      });
      expect(
        () => PptReader().readFile(bytes),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('a file with no PowerPoint Document stream is corrupt', () {
      expect(
        () =>
            PptReader().readFile(buildCfbFile({'Current User': Uint8List(30)})),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('garbage is a typed error', () {
      expect(
        () => PptReader().readFile(Uint8List.fromList(List.filled(600, 7))),
        throwsA(isA<OfficeError>()),
      );
    });
  });

  group('slides', () {
    test('hidden flag is read; slides stay in the model', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(shapes: [_text('a')]),
            SlideSpec(shapes: [_text('b')], hidden: true),
            SlideSpec(shapes: [_text('c')]),
          ],
        ),
      );
      expect(ppt.slides.map((s) => s.hidden), [false, true, false]);
      expect(ppt.slides.map((s) => s.index), [0, 1, 2]);
    });

    test('flags: master objects, scheme and background', () {
      final ppt = _read(
        PptDoc(slides: [SlideSpec(flags: 0x7), SlideSpec(flags: 0x0)]),
      );
      expect(ppt.slides[0].showMasterObjects, isTrue);
      expect(ppt.slides[1].showMasterObjects, isFalse);
      expect(ppt.slides[0].masterSlideId, masterSlideId);
    });

    test('the slide follows the master colour scheme only when flagged', () {
      final slideScheme = [0x112233, 0, 0, 0, 0, 0, 0, 0];
      final ppt = _read(
        PptDoc(
          master: MasterSpec(scheme: [0x0000FF, 0, 0, 0, 0, 0, 0, 0]),
          slides: [
            SlideSpec(flags: 0x2, scheme: slideScheme),
            SlideSpec(flags: 0x0, scheme: slideScheme),
            SlideSpec(flags: 0x0),
          ],
        ),
      );
      expect(ppt.slides[0].scheme[0], _c(255, 0, 0));
      expect(ppt.slides[1].scheme[0], _c(0x33, 0x22, 0x11));
      expect(ppt.slides[2].scheme[0], _c(255, 0, 0), reason: 'no own scheme');
    });

    test('backgrounds: own colour, or the master\'s when flagged', () {
      final ppt = _read(
        PptDoc(
          master: MasterSpec(
            background: [
              Prop(0x0181, rgb(0, 128, 0)),
              const Prop(0x01BF, 0x00100010),
            ],
          ),
          slides: [
            SlideSpec(
              flags: 0x3,
              background: [
                Prop(0x0181, rgb(1, 2, 3)),
                const Prop(0x01BF, 0x00100010),
              ],
            ),
            SlideSpec(
              flags: 0x7,
              background: [
                Prop(0x0181, rgb(9, 9, 9)),
                const Prop(0x01BF, 0x00100010),
              ],
            ),
          ],
        ),
      );
      expect(ppt.slides[0].background, _c(1, 2, 3));
      expect(ppt.slides[1].background, isNull);
      expect(ppt.masters.single.background, _c(0, 128, 0));
    });

    test(
      'a slide whose persist entry is missing is skipped with a warning',
      () {
        final bytes = buildPpt(
          PptDoc(
            slides: [
              SlideSpec(shapes: [_text('a')]),
              SlideSpec(shapes: [_text('b')]),
            ],
          ),
          mutateStream: (s) {
            final out = Uint8List.fromList(s);
            final slide = _recordsOfType(s, 0x03EE).last;
            out[slide.offset + 2] = 0x01; // no longer a slide container
            return out;
          },
        );
        final ppt = PptReader().readFile(bytes);
        expect(ppt.slides, hasLength(1));
        expect(ppt.warnings.single, contains('Slide 2'));
      },
    );

    test('more than maxSlides is a ResourceLimitError', () {
      final doc = PptDoc(
        slides: [for (var i = 0; i < PptReader.maxSlides + 1; i++) SlideSpec()],
      );
      expect(
        () => PptReader().readFile(buildPpt(doc)),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxSlides',
          ),
        ),
      );
    });
  });

  group('shapes', () {
    test('geometry in points, flips, rotation, type and preset', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 3,
                  anchor: (80, 160, 880, 560),
                  flags: spFlipH | spFlipV,
                  props: [Prop(0x0004, fixed(30))],
                ),
                ShapeSpec(type: 20, anchor: (0, 0, 800, 8)),
                ShapeSpec(
                  type: 2,
                  anchor: (0, 0, 800, 400),
                  props: [const Prop(0x0147, 5400)],
                ),
              ],
            ),
          ],
        ),
      );
      final shapes = ppt.slides.single.shapes;
      final e = shapes[0];
      expect([e.x, e.y, e.width, e.height], [10, 20, 100, 50]);
      expect(e.rotationDeg, closeTo(30, 1e-9));
      expect(e.flipH && e.flipV, isTrue);
      expect(e.preset, 'ellipse');
      expect(e.shapeType, 3);
      expect(shapes[1].preset, 'line');
      expect(shapes[1].line, isNotNull, reason: 'lines are stroked by default');
      expect(shapes[2].preset, 'roundRect');
      expect(shapes[2].adjust['adj'], closeTo(5400 / 21600 * 100000, 1e-6));
    });

    test('fill and line from properties, scheme colours and gradients', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              scheme: [0xFFFFFF, 0, 0, 0, 0x00FF00, 0, 0, 0],
              flags: 0x0,
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  props: [
                    Prop(0x0181, rgb(255, 0, 0)),
                    const Prop(0x01BF, 0x00110011),
                    Prop(0x01C0, schemeColor(4)),
                    const Prop(0x01CB, 25400),
                    const Prop(0x01CE, 2),
                    const Prop(0x01FF, 0x00080008),
                  ],
                ),
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  props: [
                    Prop(0x0181, rgb(1, 1, 1)),
                    const Prop(0x01BF, 0x00100000),
                  ],
                ),
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  props: [
                    const Prop(0x0180, 7),
                    Prop(0x0181, rgb(255, 0, 0)),
                    Prop(0x0183, rgb(0, 0, 255)),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final s = ppt.slides.single.shapes;
      expect((s[0].fill as SolidShapeFill).color, _c(255, 0, 0));
      expect(s[0].line!.color, _c(0, 255, 0), reason: 'scheme accent');
      expect(s[0].line!.widthPt, 2);
      expect(s[0].line!.dash, 2);
      expect(s[1].fill, isNull, reason: 'explicitly not filled');
      expect(s[1].line, isNull);
      final g = s[2].fill as GradientShapeFill;
      expect(g.stops.map((x) => x.color), [_c(255, 0, 0), _c(0, 0, 255)]);
    });

    test('groups carry anchor, child space and children', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  anchor: (800, 800, 1600, 1600),
                  groupSpace: (0, 0, 400, 400),
                  children: [
                    ShapeSpec(type: 1, childAnchor: (0, 0, 200, 200)),
                    ShapeSpec(
                      groupSpace: (0, 0, 8, 8),
                      childAnchor: (200, 200, 400, 400),
                      children: [ShapeSpec(type: 3, childAnchor: (0, 0, 4, 4))],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      final g = ppt.slides.single.shapes.single;
      expect(g.isGroup, isTrue);
      expect([g.x, g.y, g.width, g.height], [100, 100, 100, 100]);
      expect([g.childOffsetX, g.childExtentW], [0, 50]);
      expect(g.children, hasLength(2));
      expect(g.children[0].width, 25);
      final inner = g.children[1];
      expect(inner.isGroup, isTrue);
      expect(inner.children.single.shapeType, 3);
      expect(g.all.length, 4);
    });

    test('a hidden shape is flagged', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: _box,
                  props: [const Prop(0x03BF, 0x00020002)],
                ),
              ],
            ),
          ],
        ),
      );
      expect(ppt.slides.single.shapes.single.hidden, isTrue);
    });

    test('a deleted shape is dropped', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(type: 1, anchor: _box, flags: spDeleted),
                ShapeSpec(type: 1, anchor: _box),
              ],
            ),
          ],
        ),
      );
      expect(ppt.slides.single.shapes, hasLength(1));
    });

    test('maxSlideShapes and maxGroupNesting come from ResourceLimits', () {
      final many = PptDoc(
        slides: [
          SlideSpec(
            shapes: [for (var i = 0; i < 30; i++) ShapeSpec(anchor: _box)],
          ),
        ],
      );
      expect(
        () =>
            PptReader(limits: const ResourceLimits(maxSlideShapes: 10))
                .readFile(buildPpt(many)),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxSlideShapes',
          ),
        ),
      );
      ShapeSpec nest(int d) => d == 0
          ? ShapeSpec(type: 1, childAnchor: (0, 0, 1, 1))
          : ShapeSpec(
              groupSpace: (0, 0, 8, 8),
              childAnchor: (0, 0, 8, 8),
              children: [nest(d - 1)],
            );
      expect(
        () => PptReader(limits: const ResourceLimits(maxGroupNesting: 4))
            .readFile(
              buildPpt(
                PptDoc(
                  slides: [
                    SlideSpec(shapes: [nest(10)]),
                  ],
                ),
              ),
            ),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxGroupNesting',
          ),
        ),
      );
    });

    test('the shape budget spans slides that are listed repeatedly', () {
      // 12 slides of 10 shapes against maxSlideShapes 10 * 100 is fine...
      final doc = PptDoc(
        slides: [
          for (var i = 0; i < 12; i++)
            SlideSpec(
              shapes: [for (var j = 0; j < 10; j++) ShapeSpec(anchor: _box)],
            ),
        ],
      );
      expect(
        PptReader(limits: const ResourceLimits(maxSlideShapes: 11))
            .readFile(buildPpt(doc))
            .slides,
        hasLength(12),
      );
    });
  });

  group('text', () {
    test('TextBytesAtom is Windows-1252, TextCharsAtom UTF-16', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                _text('café –'.replaceAll('–', '-')),
                ShapeSpec.textBox(_box, const TextSpec('你好 €', unicode: true)),
              ],
            ),
          ],
        ),
      );
      final s = ppt.slides.single.shapes;
      expect(s[0].text!.text, 'café -');
      expect(s[1].text!.text, '你好 €');
    });

    test('paragraphs split at CR, vertical tab is a line break', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(shapes: [_text('first\rsecond\u000Bline\r\rlast')]),
          ],
        ),
      );
      final paras = ppt.slides.single.shapes.single.text!.paragraphs;
      expect(paras.map((p) => p.text), ['first', 'second\nline', '', 'last']);
    });

    test('a trailing paragraph mark does not add a paragraph', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(shapes: [_text('a\r')]),
          ],
        ),
      );
      expect(ppt.slides.single.shapes.single.text!.paragraphs, hasLength(1));
    });

    test('character runs: bold, italic, underline, size, font, colour', () {
      // "Hello World!": "Hello " plain, "World" bold+italic 30pt Times red,
      // "!" underlined.
      final style = styleTextProp(
        [(13, 0, pf())],
        [
          (6, cf(size: 20)),
          (
            5,
            cf(
              bold: true,
              italic: true,
              size: 30,
              fontRef: 1,
              color: colorIdx(rgbValue: (255, 0, 0)),
            ),
          ),
          (2, cf(underline: true, size: 20)),
        ],
      );
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.textBox(_box, TextSpec('Hello World!', style: style)),
              ],
            ),
          ],
        ),
      );
      final runs = ppt.slides.single.shapes.single.text!.paragraphs.single.runs;
      expect(runs.map((r) => r.text), ['Hello ', 'World', '!']);
      expect(runs[0].style.sizePt, 20);
      expect(runs[0].style.bold, isFalse);
      expect(runs[0].style.fontName, 'Arial');
      expect(runs[1].style.bold, isTrue);
      expect(runs[1].style.italic, isTrue);
      expect(runs[1].style.sizePt, 30);
      expect(runs[1].style.fontName, 'Times New Roman');
      expect(runs[1].style.color, _c(255, 0, 0));
      expect(runs[2].style.underline, isTrue);
      expect(runs[2].style.bold, isFalse);
    });

    test('scheme colours resolve against the slide colour scheme', () {
      final style = styleTextProp(
        [(5, 0, pf())],
        [(4, cf(color: colorIdx(scheme: 5)))],
      );
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              flags: 0x0,
              scheme: [0, 0, 0, 0, 0, 0x0000FF, 0, 0],
              shapes: [ShapeSpec.textBox(_box, TextSpec('blue', style: style))],
            ),
          ],
        ),
      );
      expect(
        ppt
            .slides
            .single
            .shapes
            .single
            .text!
            .paragraphs
            .single
            .runs
            .single
            .style
            .color,
        _c(255, 0, 0),
        reason: 'accent 1 of the slide scheme (BGR stored)',
      );
    });

    test('paragraph runs: alignment, bullets, margins, spacing, levels', () {
      final style = styleTextProp(
        [
          (
            6,
            0,
            pf(
              align: 1,
              bullet: true,
              bulletChar: 0x2022,
              leftMargin: 240,
              indent: 0,
              lineSpacing: 150,
              spaceBefore: 20,
              spaceAfter: -80,
            ),
          ),
          (7, 2, pf(align: 2, bullet: false, leftMargin: 480)),
        ],
        [(13, cf(size: 20))],
      );
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.textBox(
                  _box,
                  TextSpec('first\rsecond', style: style),
                ),
              ],
            ),
          ],
        ),
      );
      final p = ppt.slides.single.shapes.single.text!.paragraphs;
      expect(p[0].style.align, 1);
      expect(p[0].style.bullet, '•');
      expect(p[0].style.leftMarginPt, 30);
      expect(p[0].style.lineSpacingMultiple, closeTo(1.5 * 1.15, 1e-9));
      expect(p[0].style.spaceBeforePt, closeTo(0.2 * 20, 1e-9));
      expect(p[0].style.spaceAfterPt, 10, reason: 'negative = master units');
      expect(p[0].level, 0);
      expect(p[1].style.align, 2);
      expect(p[1].style.bullet, isNull);
      expect(p[1].level, 2);
      expect(p[1].style.leftMarginPt, 60);
    });

    test('exact line spacing (negative) is in points', () {
      final style = styleTextProp(
        [(2, 0, pf(lineSpacing: -160))],
        [(2, cf(size: 12))],
      );
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [ShapeSpec.textBox(_box, TextSpec('x', style: style))],
            ),
          ],
        ),
      );
      final ps = ppt.slides.single.shapes.single.text!.paragraphs.single.style;
      expect(ps.lineSpacingExactPt, 20);
      expect(ps.lineSpacingMultiple, isNull);
    });

    test('Wingdings / Symbol bullets map to Unicode glyphs', () {
      final style = styleTextProp(
        [
          (2, 0, pf(bullet: true, bulletChar: 0xA7, bulletFont: 1)),
          (2, 0, pf(bullet: true, bulletChar: 0x2013, bulletFont: 0)),
        ],
        [(4, cf(size: 12))],
      );
      final ppt = _read(
        PptDoc(
          fonts: const ['Arial', 'Wingdings'],
          slides: [
            SlideSpec(
              shapes: [ShapeSpec.textBox(_box, TextSpec('a\rb', style: style))],
            ),
          ],
        ),
      );
      final p = ppt.slides.single.shapes.single.text!.paragraphs;
      expect(p[0].style.bullet, '▪');
      expect(p[1].style.bullet, '–');
    });

    test('a ruler overrides the margins of its level', () {
      final ruler = Uint8List.fromList([
        ...u32(0x8 | 0x100), // leftMargin1, indent1
        ...i16(400),
        ...i16(100),
      ]);
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [ShapeSpec.textBox(_box, TextSpec('x', ruler: ruler))],
            ),
          ],
        ),
      );
      final ps = ppt.slides.single.shapes.single.text!.paragraphs.single.style;
      expect(ps.leftMarginPt, 50);
      expect(ps.indentPt, 12.5);
    });

    test('WordArt geometry text is shown as text', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 136,
                  anchor: _box,
                  props: [Prop(0x00C0, 0, complex: utf16('Art\u0000'))],
                ),
              ],
            ),
          ],
        ),
      );
      expect(ppt.slides.single.shapes.single.text!.text, 'Art');
    });

    test('damaged StyleTextProp keeps the text', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.textBox(
                  _box,
                  TextSpec('hi', style: Uint8List.fromList([5, 0, 0])),
                ),
              ],
            ),
          ],
        ),
      );
      expect(ppt.slides.single.shapes.single.text!.text, 'hi');
    });
  });

  group('master text styles', () {
    MasterSpec master() => MasterSpec(
      scheme: [0xFFFFFF, 0x000000, 0x808080, 0x00FFFF, 0, 0, 0, 0],
      styles: [
        txMasterStyle(PptTextType.title, [
          (pf(align: 1), cf(size: 44, bold: true, color: colorIdx(scheme: 3))),
        ]),
        txMasterStyle(PptTextType.body, [
          (
            pf(
              bullet: true,
              bulletChar: 0x2022,
              leftMargin: 240,
              indent: 0,
              align: 0,
            ),
            cf(size: 32, color: colorIdx(scheme: 1)),
          ),
          (pf(leftMargin: 520, bulletChar: 0x2013), cf(size: 28)),
          (pf(leftMargin: 800), cf(size: 24)),
        ]),
        txMasterStyle(PptTextType.other, [(pf(), cf(size: 14, fontRef: 1))]),
        txMasterStyle(PptTextType.halfBody, [(pf(), cf(size: 20))]),
      ],
    );

    PptPresentation read(
      List<ShapeSpec> shapes, {
      List<TextSpec> outline = const [],
    }) => _read(
      PptDoc(
        master: master(),
        slides: [SlideSpec(shapes: shapes, outline: outline)],
      ),
    );

    test('a title with no run style takes the master title style', () {
      final ppt = read([_text('Title', type: PptTextType.title)]);
      final p = ppt.slides.single.shapes.single.text!.paragraphs.single;
      final r = p.runs.single.style;
      expect(r.sizePt, 44);
      expect(r.bold, isTrue);
      expect(r.color, _c(255, 255, 0), reason: 'scheme 3 = 0x00FFFF BGR');
      expect(p.style.align, 1);
    });

    test('body levels inherit from the level above (cumulative)', () {
      final style = styleTextProp(
        [(2, 0, pf()), (2, 1, pf()), (2, 2, pf())],
        [(6, cf())],
      );
      final ppt = read([
        ShapeSpec.textBox(
          _box,
          TextSpec('a\rb\rc', textType: PptTextType.body, style: style),
        ),
      ]);
      final p = ppt.slides.single.shapes.single.text!.paragraphs;
      expect(p.map((x) => x.runs.single.style.sizePt), [32, 28, 24]);
      expect(p[0].style.bullet, '•');
      expect(p[1].style.bullet, '–', reason: 'level 2 changes the glyph');
      expect(p[2].style.bullet, '–', reason: 'level 3 keeps it');
      expect(p.map((x) => x.style.leftMarginPt), [30, 65, 100]);
      expect(p[2].runs.single.style.color, _c(0, 0, 0));
    });

    test('explicit run properties beat the master', () {
      final style = styleTextProp(
        [(2, 0, pf(bullet: false))],
        [(2, cf(size: 18, bold: true))],
      );
      final ppt = read([
        ShapeSpec.textBox(
          _box,
          TextSpec('x', textType: PptTextType.body, style: style),
        ),
      ]);
      final p = ppt.slides.single.shapes.single.text!.paragraphs.single;
      expect(p.runs.single.style.sizePt, 18);
      expect(p.runs.single.style.bold, isTrue);
      expect(p.style.bullet, isNull);
    });

    test('other text type and fonts through the font collection', () {
      final ppt = read([_text('o', type: PptTextType.other)]);
      final r = ppt
          .slides
          .single
          .shapes
          .single
          .text!
          .paragraphs
          .single
          .runs
          .single
          .style;
      expect(r.sizePt, 14);
      expect(r.fontName, 'Times New Roman');
    });

    test('half body overlays body (listed fields win, the rest inherit)', () {
      final ppt = read([_text('h', type: PptTextType.halfBody)]);
      final p = ppt.slides.single.shapes.single.text!.paragraphs.single;
      expect(p.runs.single.style.sizePt, 20);
      expect(p.style.bullet, '•', reason: 'from body');
    });

    test(
      'a missing master style falls back to 18 pt in the scheme text colour',
      () {
        final ppt = _read(
          PptDoc(
            slides: [
              SlideSpec(shapes: [_text('d', type: PptTextType.notes)]),
            ],
          ),
        );
        final r = ppt
            .slides
            .single
            .shapes
            .single
            .text!
            .paragraphs
            .single
            .runs
            .single
            .style;
        expect(r.sizePt, 18);
        expect(r.color, _c(0, 0, 0));
      },
    );

    test('master text styles are resolved in PptMaster', () {
      final ppt = read(const []);
      final m = ppt.masters.single;
      expect(m.textStyles.keys, containsAll([0, 1, 4, 7]));
      expect(m.textStyles[1]!.map((l) => l.run.sizePt), [32, 28, 24]);
      expect(m.textStyles[1]![0].para.bullet, '•');
      expect(m.textStyles[0]!.single.run.bold, isTrue);
    });

    test('outline text is taken from the SlideListWithText by index', () {
      final ppt = read(
        [
          ShapeSpec(
            type: 1,
            anchor: _box,
            placeholderId: 0x0D,
            outlineIndex: 0,
          ),
          ShapeSpec(
            type: 1,
            anchor: _box,
            placeholderId: 0x0E,
            outlineIndex: 1,
          ),
          ShapeSpec(
            type: 1,
            anchor: _box,
            placeholderId: 0x0E,
            outlineIndex: 9,
          ),
        ],
        outline: const [
          TextSpec('Outline title', textType: PptTextType.title),
          TextSpec('Outline body\rsecond', textType: PptTextType.body),
        ],
      );
      final s = ppt.slides.single.shapes;
      expect(s[0].text!.text, 'Outline title');
      expect(s[0].text!.paragraphs.single.runs.single.style.sizePt, 44);
      expect(s[1].text!.paragraphs, hasLength(2));
      expect(s[1].text!.paragraphs.first.style.bullet, '•');
      expect(s[2].text, isNull, reason: 'index past the outline');
    });
  });

  group('placeholders', () {
    test('OEPlaceholderAtom ids map to PPTX placeholder types', () {
      final ids = {
        0x01: 'title',
        0x0D: 'title',
        0x0F: 'ctrTitle',
        0x03: 'ctrTitle',
        0x0E: 'body',
        0x02: 'body',
        0x10: 'subTitle',
        0x07: 'dt',
        0x08: 'sldNum',
        0x09: 'ftr',
        0x0A: 'hdr',
        0x13: 'obj',
        0x14: 'chart',
        0x15: 'tbl',
        0x1A: 'pic',
        0x18: 'media',
        0x0B: 'sldImg',
      };
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(
              shapes: [
                for (final e in ids.entries)
                  ShapeSpec(type: 1, anchor: _box, placeholderId: e.key),
              ],
            ),
          ],
        ),
      );
      final got = ppt.slides.single.shapes
          .map((s) => s.placeholder!.type)
          .toList();
      expect(got, ids.values.toList());
      expect(ppt.slides.single.shapes.first.placeholder!.id, 0x01);
      expect(pptPlaceholderToPptx(0), isNull);
      expect(pptPlaceholderToPptx(0xFE), isNull);
    });

    test('a shape without an OEPlaceholderAtom is not a placeholder', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(shapes: [_text('free')]),
          ],
        ),
      );
      expect(ppt.slides.single.shapes.single.placeholder, isNull);
    });
  });

  group('pictures', () {
    final png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9, 9];
    final jpg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2];

    for (final embed in [false, true]) {
      test('picture shapes reference BStore entries (embedBlips: $embed)', () {
        final ppt = _read(
          PptDoc(
            embedBlips: embed,
            blips: [BlipSpec.png(png), BlipSpec.jpeg(jpg)],
            slides: [
              SlideSpec(
                shapes: [
                  ShapeSpec.picture((80, 80, 480, 480), 2),
                  ShapeSpec.picture((0, 0, 80, 80), 1),
                ],
              ),
            ],
          ),
        );
        final s = ppt.slides.single.shapes;
        expect(s[0].kind, PptShapeKind.picture);
        expect(s[0].pictureIndex, 2);
        expect(ppt.blips[2]!.format, OdBlipFormat.jpeg);
        expect(ppt.blips[2]!.data, jpg);
        expect(ppt.blips[1]!.format, OdBlipFormat.png);
        expect(ppt.blips[1]!.data, png);
        expect([s[0].x, s[0].width], [10, 50]);
      });
    }

    test('crop fractions are read', () {
      final ppt = _read(
        PptDoc(
          blips: [BlipSpec.png(png)],
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 75,
                  anchor: _box,
                  props: [
                    const Prop(0x0104, 1, blip: true),
                    Prop(0x0102, fixed(0.1)),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      expect(ppt.slides.single.shapes.single.crop, [
        closeTo(0.1, 1e-4),
        0,
        0,
        0,
      ]);
    });

    test('a picture whose BLIP is missing still reads (index only)', () {
      final ppt = _read(
        PptDoc(
          slides: [
            SlideSpec(shapes: [ShapeSpec.picture(_box, 3)]),
          ],
        ),
      );
      expect(ppt.slides.single.shapes.single.pictureIndex, 3);
      expect(ppt.blips[3], isNull);
    });
  });

  group('hyperlinks', () {
    test('shape level InteractiveInfo resolves through the ExObjList', () {
      final ppt = _read(
        PptDoc(
          hyperlinks: const [HyperlinkSpec(7, target: 'https://example.com/x')],
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(type: 1, anchor: _box, link: 7),
                ShapeSpec(type: 1, anchor: _box, link: 8),
              ],
            ),
          ],
        ),
      );
      final s = ppt.slides.single.shapes;
      expect(s[0].hyperlink, 'https://example.com/x');
      expect(s[1].hyperlink, isNull, reason: 'unknown id');
    });

    test('text runs carry the link of their character range', () {
      final ppt = _read(
        PptDoc(
          hyperlinks: const [HyperlinkSpec(3, target: 'https://example.com/t')],
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec.textBox(
                  _box,
                  const TextSpec('see docs here', links: [(4, 8, 3)]),
                ),
              ],
            ),
          ],
        ),
      );
      final runs = ppt.slides.single.shapes.single.text!.paragraphs.single.runs;
      expect(runs.map((r) => r.text), ['see ', 'docs', ' here']);
      expect(runs.map((r) => r.hyperlink), [
        null,
        'https://example.com/t',
        null,
      ]);
    });
  });

  group('text records', () {
    test('readTextRuns splits at TextHeaderAtoms', () {
      final bytes = cat([
        ...const TextSpec('one', textType: 0).records(),
        ...const TextSpec('two', textType: 1, unicode: true).records(),
      ]);
      final runs = readTextRuns(OdRecords.read(bytes, 0, bytes.length));
      expect(runs.map((r) => (r.textType, r.text)), [(0, 'one'), (1, 'two')]);
    });

    test('a text with no header atom is an "other" text', () {
      final bytes = rec(0, 0, 0x0FA8, [65]);
      final runs = readTextRuns(OdRecords.read(bytes, 0, bytes.length));
      expect(runs.single.textType, PptTextType.other);
    });

    test('PF/CF round trip through the parsers', () {
      final c = LeCursor(
        pf(bullet: true, bulletChar: 0x2022, align: 2, leftMargin: 100),
      );
      final parsed = PptPF.read(c);
      expect(parsed.hasBullet, isTrue);
      expect(parsed.bulletChar, 0x2022);
      expect(parsed.align, 2);
      expect(parsed.leftMargin, 100);
      expect(parsed.indent, isNull);
      final cf1 = PptCF.read(
        LeCursor(cf(bold: false, italic: true, size: 12, fontRef: 3)),
      );
      expect(cf1.bold, isFalse);
      expect(cf1.italic, isTrue);
      expect(cf1.size, 12);
      expect(cf1.fontRef, 3);
      expect(cf1.underline, isNull);
    });

    test('a PF with every optional field set parses in order', () {
      final c = LeCursor(
        pf(
          bullet: true,
          bulletChar: 0x41,
          bulletFont: 2,
          align: 3,
          lineSpacing: 120,
          spaceBefore: 10,
          spaceAfter: 20,
          leftMargin: 300,
          indent: 100,
        ),
      );
      final p = PptPF.read(c);
      expect(
        [
          p.bulletChar,
          p.bulletFontRef,
          p.align,
          p.lineSpacing,
          p.spaceBefore,
          p.spaceAfter,
          p.leftMargin,
          p.indent,
        ],
        [0x41, 2, 3, 120, 10, 20, 300, 100],
      );
      expect(c.remaining, 0);
    });
  });

  group('sample.ppt (Apache POI pictures.ppt)', () {
    final ppt = PptReader().readFile(
      File('test/fixtures/legacy/sample.ppt').readAsBytesSync(),
    );

    test('five slides of 792 x 612 pt, one picture each', () {
      expect(ppt.slideWidthPt, 792);
      expect(ppt.slideHeightPt, 612);
      expect(ppt.slides, hasLength(5));
      for (final s in ppt.slides) {
        expect(s.shapes, hasLength(1));
        expect(s.shapes.single.kind, PptShapeKind.picture);
        expect(s.hidden, isFalse);
        expect(s.masterSlideId, 0x80000000);
      }
      expect(ppt.slides[0].shapes.single.width, 192);
      expect(ppt.slides[0].shapes.single.height, 176);
    });

    test('its BLIPs: JPEG, PNG and three placeholder formats', () {
      expect(ppt.blips.entries, hasLength(5));
      expect(ppt.blips[1]!.format, OdBlipFormat.jpeg);
      expect(ppt.blips[2]!.format, OdBlipFormat.png);
      expect(ppt.blips[3]!.format, OdBlipFormat.wmf);
      expect(ppt.blips[4]!.format, OdBlipFormat.pict);
      expect(ppt.blips[5]!.format, OdBlipFormat.emf);
      // JPEG / PNG magic numbers survive the extraction.
      expect(ppt.blips[1]!.data.sublist(0, 2), [0xFF, 0xD8]);
      expect(ppt.blips[2]!.data.sublist(1, 4), [0x50, 0x4E, 0x47]);
    });

    test('master: title, body, date, footer and slide number placeholders', () {
      final m = ppt.masters.single;
      expect(m.slideId, 0x80000000);
      expect(m.shapes.map((s) => s.placeholder?.type), [
        'title',
        'body',
        'dt',
        'ftr',
        'sldNum',
      ]);
      expect(ppt.fonts, ['Times New Roman']);
      // Master styles: title 49 pt centred, body levels 36/31/27/22/22 with a
      // bullet that stays on at every level.
      expect(m.textStyles[0]!.single.run.sizePt, 49);
      expect(m.textStyles[0]!.single.para.align, 1);
      expect(m.textStyles[1]!.map((l) => l.run.sizePt), [36, 31, 27, 22, 22]);
      expect(m.textStyles[1]!.every((l) => l.para.bullet != null), isTrue);
      expect(m.textStyles[1]![0].para.leftMarginPt, 30.125);
      expect(m.textStyles[1]![1].para.leftMarginPt, 65.125);
    });
  });
}

OdRecord _lastRecordOfType(Uint8List s, int type) =>
    _recordsOfType(s, type).last;

List<OdRecord> _recordsOfType(Uint8List s, int type) => [
  for (final r in OdRecords.read(s, 0, s.length))
    if (r.type == type) r,
];
