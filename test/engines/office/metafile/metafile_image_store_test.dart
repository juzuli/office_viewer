import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/paint/image_store.dart';

import '../helpers/ooxml_zip.dart';
import '../helpers/tile_pixels.dart';
import 'metafile_writer.dart';

/// A 100 x 50 EMF: left half red, right half blue.
Uint8List _emf() =>
    (EmfWriter(bounds: (0, 0, 99, 49))
          ..selectObject(EmfWriter.stock(8))
          ..createBrush(1, 0, rgb(255, 0, 0))
          ..selectObject(1)
          ..rectangle(0, 0, 50, 50)
          ..createBrush(2, 0, rgb(0, 0, 255))
          ..selectObject(2)
          ..rectangle(50, 0, 100, 50))
        .build();

/// A placeable 100 x 50 WMF: left half green, right half red.
Uint8List _wmf() =>
    (WmfWriter(placeable: (0, 0, 100, 50, 1440))
          ..createPen(5, 0, 0)
          ..selectObject(0)
          ..createBrush(0, rgb(0, 255, 0))
          ..selectObject(1)
          ..rectangle(0, 0, 50, 50)
          ..createBrush(0, rgb(255, 0, 0))
          ..selectObject(2)
          ..rectangle(50, 0, 100, 50))
        .build();

Uint8List _gzip(Uint8List b) =>
    Uint8List.fromList(const GZipEncoder().encode(b));

ImageStore _store(
  Map<String, Uint8List> files, {
  ResourceLimits? limits,
  bool? useImageDescriptor,
}) => ImageStore(
  zip: ZipIndex.parse(zipOf(files)),
  limits: limits ?? ResourceLimits.defaults,
  useImageDescriptor: useImageDescriptor,
);

Future<(int, int, int)> _pixel(ui.Image image, double fx, double fy) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final b = data!.buffer.asUint8List();
  final x = (image.width * fx).floor(), y = (image.height * fy).floor();
  final i = (y * image.width + x) * 4;
  return (b[i], b[i + 1], b[i + 2]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  for (final descriptor in [true, false]) {
    group(descriptor ? 'ImageDescriptor path' : 'codec path (web)', () {
      test('EMF and WMF parts render to real images', () async {
        final store = _store({
          'word/media/a.emf': _emf(),
          'word/media/b.wmf': _wmf(),
        }, useImageDescriptor: descriptor);
        final a = await store.resolve(const ImageRef('word/media/a.emf'), 100);
        final b = await store.resolve(const ImageRef('word/media/b.wmf'), 100);
        expect(a.image, isNotNull);
        expect(b.image, isNotNull);
        expect(a.image!.width, 128); // the bucketed target width
        expect(a.image!.height, 64); // from the picture's aspect
        expect(await _pixel(a.image!, 0.25, 0.5), (255, 0, 0));
        expect(await _pixel(a.image!, 0.75, 0.5), (0, 0, 255));
        expect(await _pixel(b.image!, 0.25, 0.5), (0, 255, 0));
        expect(await _pixel(b.image!, 0.75, 0.5), (255, 0, 0));
        a.release();
        b.release();
        store.dispose();
      });

      test('.emz and .wmz (gzip) render too', () async {
        final store = _store({
          'ppt/media/a.emz': _gzip(_emf()),
          'ppt/media/b.wmz': _gzip(_wmf()),
        }, useImageDescriptor: descriptor);
        for (final p in ['ppt/media/a.emz', 'ppt/media/b.wmz']) {
          final lease = await store.resolve(ImageRef(p), 64);
          expect(lease.image, isNotNull, reason: p);
          lease.release();
        }
        store.dispose();
      });

      test('metafiles are found by their bytes under any name', () async {
        final store = _store({
          'xl/media/image1.png': _emf(),
          'xl/media/image2.bin': _wmf(),
        }, useImageDescriptor: descriptor);
        for (final p in ['xl/media/image1.png', 'xl/media/image2.bin']) {
          final lease = await store.resolve(ImageRef(p), 64);
          expect(lease.image, isNotNull, reason: p);
          lease.release();
        }
        store.dispose();
      });

      test('TIFF, PICT and corrupt metafiles stay placeholders', () async {
        final store = _store({
          'a.tiff': Uint8List.fromList([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0]),
          'b.pict': Uint8List(600),
          'c.emf': Uint8List.fromList([1, 0, 0, 0, 9, 9, 9, 9]),
          'd.wmf': Uint8List.fromList(List.filled(40, 3)),
        }, useImageDescriptor: descriptor);
        for (final p in ['a.tiff', 'b.pict', 'c.emf', 'd.wmf']) {
          final lease = await store.resolve(ImageRef(p), 64);
          expect(lease.image, isNull, reason: p);
          lease.release();
        }
        expect(store.decodeCount, 0);
        store.dispose();
      });

      test('zooming in re-renders larger without parsing again', () async {
        final store = _store({'a.emf': _emf()}, useImageDescriptor: descriptor);
        final small = await store.resolve(const ImageRef('a.emf'), 60);
        expect(small.image!.width, 64);
        final again = await store.resolve(const ImageRef('a.emf'), 50);
        expect(identical(again.image, small.image), isTrue);
        final large = await store.resolve(const ImageRef('a.emf'), 500);
        expect(large.image!.width, 512);
        expect(store.metafileParseCount, 1);
        expect(store.decodeCount, 2);
        small.release();
        again.release();
        large.release();
        store.dispose();
      });

      test('a render is capped and fits the cache budget', () async {
        final store = _store(
          {'a.emf': _emf()},
          limits: const ResourceLimits(imageCacheBytes: 64 * 32 * 4),
          useImageDescriptor: descriptor,
        );
        final lease = await store.resolve(const ImageRef('a.emf'), 4096);
        final img = lease.image!;
        expect(img.width * img.height * 4, lessThanOrEqualTo(64 * 32 * 4));
        lease.release();
        // A capped render satisfies every later request.
        final again = await store.resolve(const ImageRef('a.emf'), 8192);
        expect(identical(again.image, img), isTrue);
        again.release();
        expect(store.decodeCount, 1);
        store.dispose();
      });

      test('a metafile over a limit is a placeholder', () async {
        final store = _store(
          {'a.emf': _emf()},
          limits: const ResourceLimits(maxMetafileRecords: 3),
          useImageDescriptor: descriptor,
        );
        final lease = await store.resolve(const ImageRef('a.emf'), 64);
        expect(lease.image, isNull);
        lease.release();
        store.dispose();
      });
    });
  }

  test('a large metafile is parsed off the UI isolate', () async {
    final w = EmfWriter(bounds: (0, 0, 99, 49))
      ..createBrush(1, 0, rgb(255, 0, 0))
      ..selectObject(1);
    // About 200 KB of records.
    for (var i = 0; i < 8000; i++) {
      w.rectangle(i % 50, 0, i % 50 + 1, 1);
    }
    final bytes = w.build();
    expect(bytes.length, greaterThan(128 * 1024));
    final store = _store({'big.emf': bytes});
    final lease = await store.resolve(const ImageRef('big.emf'), 64);
    expect(lease.image, isNotNull);
    expect(store.metafileParseCount, 1);
    lease.release();
    store.dispose();
  });

  test('an EMF picture on a slide is painted', () async {
    final bytes = pptxOf(
      [
        pptxSld(
          '<p:pic><p:nvPicPr><p:cNvPr id="4" name="P"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>'
          '<p:blipFill><a:blip r:embed="rId2"/></p:blipFill>'
          '<p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="${100 * 12700}" cy="${50 * 12700}"/></a:xfrm>'
          '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>',
        ),
      ],
      extra: {'ppt/media/image1.emf': _emf()},
      slideRels: {
        0: [('rId2', 'image', '../media/image1.emf')],
      },
    );
    final handle = await OfficeSuiteEngine().open(
      DocumentSource.bytes(bytes, fileName: 'a.pptx'),
    );
    addTearDown(handle.close);
    final tile = await handle.renderTile(
      const TileRequest(
        partIndex: 0,
        region: ui.Rect.fromLTWH(0, 0, 100, 50),
        scale: 1,
      ),
    );
    expect(await pixelAt(tile, 25, 25), (255, 0, 0));
    expect(await pixelAt(tile, 75, 25), (0, 0, 255));
  });
}
