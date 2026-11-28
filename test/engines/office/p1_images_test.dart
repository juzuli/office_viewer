import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/office_handle.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/paint/tile_renderer.dart';

import 'helpers/ooxml_zip.dart';
import 'helpers/png.dart';

const _emuPt = 12700;

Uint8List _deckWithImage(Uint8List png) => pptxOf(
  [
    pptxSld(
      '<p:pic><p:nvPicPr><p:cNvPr id="4" name="P"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>'
      '<p:blipFill><a:blip r:embed="rId2"/></p:blipFill>'
      '<p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="${100 * _emuPt}" cy="${100 * _emuPt}"/></a:xfrm>'
      '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>',
    ),
  ],
  extra: {'ppt/media/image1.png': png},
  slideRels: {
    0: [('rId2', 'image', '../media/image1.png')],
  },
);

/// RGB of the pixel at ([x], [y]) in a tile.
(int, int, int) _pixel(RenderedTile t, int x, int y) {
  final i = (y * t.width + x) * 4;
  return ((t as PixelTile).pixels[i], t.pixels[i + 1], t.pixels[i + 2]);
}

DisplayList _imageList(Uint8List bytes) => DisplayList(
  size: const ui.Size(20, 20),
  ops: [DrawImageBytesOp(const ui.Rect.fromLTWH(0, 0, 20, 20), bytes)],
);

Future<RenderedTile> _tile(OfficeSuiteHandle h) => h.renderTile(
  const TileRequest(
    partIndex: 0,
    region: ui.Rect.fromLTWH(0, 0, 50, 50),
    scale: 1,
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('image cache is per document', () {
    test('two decks sharing an image path render their own images', () async {
      final red = solidPng(255, 0, 0);
      final blue = solidPng(0, 0, 255);
      final engine = OfficeSuiteEngine();
      final a = await engine.open(
        DocumentSource.bytes(_deckWithImage(red), fileName: 'a.pptx'),
      );
      final b = await engine.open(
        DocumentSource.bytes(_deckWithImage(blue), fileName: 'b.pptx'),
      );
      final tileA = await _tile(a as OfficeSuiteHandle);
      final tileB = await _tile(b as OfficeSuiteHandle);
      expect(_pixel(tileA, 25, 25), (255, 0, 0));
      expect(_pixel(tileB, 25, 25), (0, 0, 255));
      await a.close();
      // Closing one document must not invalidate the other.
      expect(_pixel(await _tile(b), 25, 25), (0, 0, 255));
      await b.close();
    });
  });

  group('TileRenderer image cache', () {
    test(
      'distinct images with equal length/first bytes/rect do not collide',
      () async {
        final red = solidPng(255, 0, 0);
        final blue = solidPng(0, 0, 255);
        expect(red.length, blue.length);
        final renderer = TileRenderer();
        const region = ui.Rect.fromLTWH(0, 0, 20, 20);
        final t1 = await renderer.render(_imageList(red), region, 1);
        final t2 = await renderer.render(_imageList(blue), region, 1);
        expect(_pixel(t1, 10, 10), (255, 0, 0));
        expect(_pixel(t2, 10, 10), (0, 0, 255));
        renderer.dispose();
      },
    );

    test('same bytes object is decoded once; cache is bounded', () async {
      final renderer = TileRenderer(maxImageCacheBytes: 3 * 2 * 2 * 4);
      const region = ui.Rect.fromLTWH(0, 0, 20, 20);
      final shared = solidPng(1, 2, 3);
      await renderer.render(_imageList(shared), region, 1);
      await renderer.render(_imageList(shared), region, 1);
      expect(renderer.cachedImageCount, 1);
      for (var i = 0; i < 12; i++) {
        await renderer.render(_imageList(solidPng(i * 10, 0, 0)), region, 1);
      }
      expect(renderer.cachedImageCount, lessThanOrEqualTo(3));
      renderer.dispose();
      expect(renderer.cachedImageCount, 0);
    });
  });

  group('OfficeSuiteHandle.close', () {
    test('disposes decoded slide images and the tile cache', () async {
      final handle = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          _deckWithImage(solidPng(0, 255, 0)),
          fileName: 'a.pptx',
        ),
      ) as OfficeSuiteHandle;
      final image = handle.displayLists.first.ops
          .whereType<DrawImageOp>()
          .single
          .image;
      expect(image.debugDisposed, isFalse);
      await _tile(handle);
      await handle.close();
      expect(image.debugDisposed, isTrue);
      await handle.close(); // idempotent
    });

    test('disposes the tile renderer cache', () async {
      final renderer = TileRenderer();
      final handle = OfficeSuiteHandle(
        format: OfficeFormat.docx,
        parts: const [
          PartInfo(
            index: 0,
            kind: PartKind.page,
            size: ui.Size(20, 20),
            name: 'p',
          ),
        ],
        package: PackageReader.open(
          docxOf(body: '<w:p><w:r><w:t>x</w:t></w:r></w:p>'),
        ),
        displayLists: [_imageList(solidPng(9, 9, 9))],
        tileRenderer: renderer,
      );
      await _tile(handle);
      expect(renderer.cachedImageCount, 1);
      await handle.close();
      expect(renderer.cachedImageCount, 0);
    });
  });
}
