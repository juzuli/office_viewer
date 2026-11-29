import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../../helpers/png.dart';
import '../../helpers/tile_pixels.dart';
import '../../metafile/metafile_writer.dart' show EmfWriter;
import 'ppt_writer.dart';

Future<OfficeDocumentHandle> _open(
  Uint8List bytes, {
  String name = 'a.ppt',
  ResourceLimits limits = ResourceLimits.defaults,
}) =>
    OfficeSuiteEngine(limits: limits)
        .open(DocumentSource.bytes(bytes, fileName: name));

Future<RenderedTile> _render(OfficeDocumentHandle h, int part) => h.renderTile(
  TileRequest(
    partIndex: part,
    region: Offset.zero & h.parts[part].size,
    scale: 1,
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PPT through the Office engine', () {
    test('opens as ppt, lists visible slides and renders shapes', () async {
      final bytes = buildPpt(
        PptDoc(
          master: MasterSpec(
            background: [
              Prop(0x0181, rgb(255, 255, 255)),
              const Prop(0x01BF, 0x00100010),
            ],
          ),
          slides: [
            SlideSpec(
              shapes: [
                ShapeSpec(
                  type: 1,
                  anchor: (800, 800, 2400, 1600),
                  props: [
                    Prop(0x0181, rgb(255, 0, 0)),
                    const Prop(0x01BF, 0x00110011),
                  ],
                ),
              ],
            ),
            SlideSpec(hidden: true),
            SlideSpec(
              shapes: [
                ShapeSpec.textBox((
                  800,
                  800,
                  4000,
                  1600,
                ), const TextSpec('Legacy slide text')),
              ],
            ),
          ],
        ),
      );
      final handle = await _open(bytes);
      addTearDown(handle.close);
      expect(handle.format, OfficeFormat.ppt);
      expect(handle.parts.map((p) => p.name), ['Slide 1', 'Slide 2']);
      expect(handle.parts.first.size.width, 720);
      expect(handle.parts.first.size.height, 540);

      final first = await _render(handle, 0);
      var red = 0;
      final px = await pixelsOf(first);
      for (var i = 0; i + 3 < px.length; i += 4) {
        if (px[i] > 200 && px[i + 1] < 40 && px[i + 2] < 40) red++;
      }
      // 200 x 100 pt shape at scale 1.
      expect(red, inInclusiveRange(19000, 21000));
      final second = await _render(handle, 1);
      expect(await nonWhitePixels(second), greaterThan(100));
    });

    test('a picture BLIP is decoded and painted at its anchor', () async {
      final bytes = buildPpt(
        PptDoc(
          blips: [BlipSpec.png(solidPng(0, 0, 255))],
          slides: [
            SlideSpec(shapes: [ShapeSpec.picture((800, 800, 3200, 2400), 1)]),
          ],
        ),
      );
      final handle = await _open(bytes);
      addTearDown(handle.close);
      final tile = await _render(handle, 0);
      // Anchor (100, 100)-(400, 300) pt: the centre is blue, a corner white.
      expect(await pixelAt(tile, 250, 200), (0, 0, 255));
      expect(await pixelAt(tile, 20, 20), (255, 255, 255));
    });

    test(
      'a broken metafile picture is drawn as a placeholder, not an error',
      () async {
        final bytes = buildPpt(
          PptDoc(
            blips: [BlipSpec.emf(List.filled(80, 1))],
            slides: [
              SlideSpec(shapes: [ShapeSpec.picture((800, 800, 3200, 2400), 1)]),
            ],
          ),
        );
        final handle = await _open(bytes);
        addTearDown(handle.close);
        final tile = await _render(handle, 0);
        expect(await nonWhitePixels(tile), greaterThan(1000));
      },
    );

    test('an EMF picture BLIP is rendered at its anchor', () async {
      final emf =
          (EmfWriter()
                ..createBrush(1, 0, rgb(0, 160, 0))
                ..selectObject(1)
                ..selectObject(EmfWriter.stock(8))
                ..rectangle(0, 0, 100, 100))
              .build();
      final bytes = buildPpt(
        PptDoc(
          blips: [BlipSpec.emf(emf)],
          slides: [
            SlideSpec(shapes: [ShapeSpec.picture((800, 800, 3200, 2400), 1)]),
          ],
        ),
      );
      final handle = await _open(bytes);
      addTearDown(handle.close);
      final tile = await _render(handle, 0);
      expect(await pixelAt(tile, 250, 200), (0, 160, 0));
      expect(await pixelAt(tile, 20, 20), (255, 255, 255));
    });

    test('errors are typed', () async {
      await expectLater(
        _open(buildPpt(PptDoc(), encryptedToken: true)),
        throwsA(isA<PasswordRequiredError>()),
      );
      await expectLater(
        _open(buildPpt(PptDoc(), omitCurrentUser: true)),
        throwsA(isA<UnsupportedFormatError>()),
      );
      await expectLater(
        _open(
          buildPpt(
            PptDoc(
              slides: [
                SlideSpec(
                  shapes: [
                    for (var i = 0; i < 30; i++)
                      ShapeSpec(type: 1, anchor: (0, 0, 8, 8)),
                  ],
                ),
              ],
            ),
          ),
          limits: const ResourceLimits(maxSlideShapes: 10),
        ),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxSlideShapes',
          ),
        ),
      );
      await expectLater(
        _open(Uint8List.sublistView(buildPpt(PptDoc()), 0, 700)),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('routing is by content: a PPT opens whatever its name says', () async {
      final bytes = buildPpt(
        PptDoc(
          slides: [
            SlideSpec(shapes: [ShapeSpec(type: 1, anchor: (0, 0, 80, 80))]),
          ],
        ),
      );
      for (final name in ['x.ppt', 'x.pptx', 'x.bin']) {
        final h = await _open(bytes, name: name);
        addTearDown(h.close);
        expect(h.format, OfficeFormat.ppt, reason: name);
        expect(h.parts, hasLength(1));
      }
    });

    test('an empty deck gets one blank slide', () async {
      final h = await _open(buildPpt(PptDoc()));
      addTearDown(h.close);
      expect(h.parts, hasLength(1));
    });
  });

  group('sample.ppt through the engine', () {
    test('five slides; every slide paints', () async {
      final handle = await _open(
        File('test/fixtures/legacy/sample.ppt').readAsBytesSync(),
        name: 'sample.ppt',
      );
      addTearDown(handle.close);
      expect(handle.format, OfficeFormat.ppt);
      expect(handle.parts, hasLength(5));
      for (var i = 0; i < 5; i++) {
        final tile = await _render(handle, i);
        expect(
          await nonWhitePixels(tile),
          greaterThan(1000),
          reason: 'slide $i',
        );
      }
    });
  });
}
