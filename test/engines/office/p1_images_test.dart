import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/office_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/paint/image_store.dart';

import 'helpers/ooxml_zip.dart';
import 'helpers/png.dart';
import 'helpers/tile_pixels.dart';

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

Future<RenderedTile> _tile(OfficeSuiteHandle h) => h.renderTile(
  const TileRequest(
    partIndex: 0,
    region: ui.Rect.fromLTWH(0, 0, 50, 50),
    scale: 1,
  ),
);

ImageStore _store(
  Map<String, Uint8List> files, {
  ResourceLimits? limits,
  bool? useImageDescriptor,
}) {
  final zip = ZipIndex.parse(zipOf(files));
  return ImageStore(
    zip: zip,
    limits: limits ?? ResourceLimits.defaults,
    useImageDescriptor: useImageDescriptor,
  );
}

Future<(int, int, int)> _colorOf(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final b = data!.buffer.asUint8List();
  return (b[0], b[1], b[2]);
}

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
      expect(await pixelAt(tileA, 25, 25), (255, 0, 0));
      expect(await pixelAt(tileB, 25, 25), (0, 0, 255));
      await a.close();
      // Closing one document must not invalidate the other.
      expect(await pixelAt(await _tile(b), 25, 25), (0, 0, 255));
      await b.close();
    });
  });

  group('ImageStore', () {
    test('distinct images with equal length do not collide', () async {
      final red = solidPng(255, 0, 0);
      final blue = solidPng(0, 0, 255);
      expect(red.length, blue.length);
      final store = _store({'a.png': red, 'b.png': blue});
      final a = await store.resolve(const ImageRef('a.png'), 32);
      final b = await store.resolve(const ImageRef('b.png'), 32);
      expect(await _colorOf(a.image!), (255, 0, 0));
      expect(await _colorOf(b.image!), (0, 0, 255));
      a.release();
      b.release();
      store.dispose();
    });

    test('the same image is decoded once; the cache is bounded', () async {
      // imageCacheBytes limit: room for three 2x2 RGBA images.
      final store = _store({
        'shared.png': solidPng(1, 2, 3),
        for (var i = 0; i < 12; i++) 'i$i.png': solidPng(i * 10, 0, 0),
      }, limits: const ResourceLimits(imageCacheBytes: 3 * 2 * 2 * 4));
      (await store.resolve(const ImageRef('shared.png'), 16)).release();
      (await store.resolve(const ImageRef('shared.png'), 16)).release();
      expect(store.decodeCount, 1);
      expect(store.cachedCount, 1);
      for (var i = 0; i < 12; i++) {
        (await store.resolve(ImageRef('i$i.png'), 16)).release();
        expect(store.usedBytes, lessThanOrEqualTo(3 * 2 * 2 * 4));
      }
      expect(store.cachedCount, lessThanOrEqualTo(3));
      store.dispose();
      expect(store.cachedCount, 0);
    });

    test('decodes at the target size, never above the source', () async {
      final store = _store({'big.png': solidPng(9, 9, 9, w: 64, h: 64)});
      final small = await store.resolve(const ImageRef('big.png'), 16);
      expect(small.image!.width, lessThanOrEqualTo(32));
      final large = await store.resolve(const ImageRef('big.png'), 4096);
      expect(large.image!.width, 64); // never upscaled
      small.release();
      large.release();
      store.dispose();
    });

    // Web's ImageDescriptor.encoded cannot report width/height (its getters
    // throw UnsupportedError), which used to turn every Office image on the
    // web into a grey placeholder. The codec path must decode the same way.
    group('codec path (used on web)', () {
      test('decodes real colours', () async {
        final store = _store({
          'r.png': solidPng(255, 0, 0),
        }, useImageDescriptor: false);
        final lease = await store.resolve(const ImageRef('r.png'), 32);
        expect(lease.image, isNotNull);
        expect(await _colorOf(lease.image!), (255, 0, 0));
        lease.release();
        store.dispose();
      });

      test('decodes at the target size, never above the source', () async {
        final store = _store({
          'big.png': solidPng(9, 9, 9, w: 64, h: 64),
        }, useImageDescriptor: false);
        final small = await store.resolve(const ImageRef('big.png'), 16);
        expect(small.image!.width, lessThanOrEqualTo(32));
        final large = await store.resolve(const ImageRef('big.png'), 4096);
        expect(large.image!.width, 64); // never upscaled
        small.release();
        large.release();
        store.dispose();
      });

      test('respects the cache budget', () async {
        // Budget fits a 16x16 RGBA image but not the 64x64 source.
        final store = _store(
          {'big.png': solidPng(9, 9, 9, w: 64, h: 64)},
          limits: const ResourceLimits(imageCacheBytes: 16 * 16 * 4),
          useImageDescriptor: false,
        );
        final lease = await store.resolve(const ImageRef('big.png'), 4096);
        expect(lease.image, isNotNull);
        expect(
          lease.image!.width * lease.image!.height * 4,
          lessThanOrEqualTo(16 * 16 * 4),
        );
        lease.release();
        store.dispose();
      });

      test('corrupt images are still placeholders', () async {
        final store = _store({
          'bad.png': Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
        }, useImageDescriptor: false);
        final lease = await store.resolve(const ImageRef('bad.png'), 16);
        expect(lease.image, isNull);
        lease.release();
        store.dispose();
      });
    });

    test('corrupt EMF, TIFF and corrupt images are placeholders', () async {
      final store = _store({
        'x.emf': Uint8List.fromList([1, 0, 0, 0, 1, 2, 3]),
        'x.tiff': Uint8List.fromList([0x49, 0x49, 0x2A, 0, 0, 0, 0, 0]),
        'bad.png': Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
      });
      for (final p in ['x.emf', 'x.tiff', 'bad.png', 'missing.png']) {
        final lease = await store.resolve(ImageRef(p), 16);
        expect(lease.image, isNull, reason: p);
        lease.release();
      }
      store.dispose();
    });

    test('dispose waits for leases before freeing an image', () async {
      final store = _store({'a.png': solidPng(5, 5, 5)});
      final lease = await store.resolve(const ImageRef('a.png'), 16);
      final image = lease.image!;
      store.dispose();
      expect(image.debugDisposed, isFalse); // still in use by a render
      lease.release();
      expect(image.debugDisposed, isTrue);
    });
  });

  group('OfficeSuiteHandle.close', () {
    test('disposes decoded slide images', () async {
      final handle = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          _deckWithImage(solidPng(0, 255, 0)),
          fileName: 'a.pptx',
        ),
      ) as OfficeSuiteHandle;
      (await _tile(handle)).dispose();
      expect(handle.images.cachedCount, 1);
      final lease = await handle.images.resolve(
        const ImageRef('ppt/media/image1.png'),
        64,
      );
      final image = lease.image!;
      lease.release();
      expect(image.debugDisposed, isFalse);
      await handle.close();
      expect(image.debugDisposed, isTrue);
      expect(handle.images.cachedCount, 0);
      await handle.close(); // idempotent
    });

    test('a render after close is rejected', () async {
      final handle = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          _deckWithImage(solidPng(0, 255, 0)),
          fileName: 'a.pptx',
        ),
      ) as OfficeSuiteHandle;
      await handle.close();
      expect(() => _tile(handle), throwsA(isA<CorruptDocumentError>()));
    });
  });
}
