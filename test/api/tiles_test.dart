import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

Future<ui.Image> _image(int w, int h) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF336699),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

void main() {
  group('TileRequest', () {
    const region = ui.Rect.fromLTWH(0, 0, 100, 50);

    test('defaults', () {
      const r = TileRequest(partIndex: 1, region: region, scale: 2);
      expect(r.partRevision, 0);
      expect(r.priority, TilePriority.visible);
      expect(r.background, isFalse);
    });

    test(
      'identity is part, region, scale and revision, not scheduling hints',
      () {
        const a = TileRequest(partIndex: 1, region: region, scale: 2);
        const b = TileRequest(
          partIndex: 1,
          region: region,
          scale: 2,
          priority: TilePriority.prefetch,
          background: true,
        );
        const c = TileRequest(
          partIndex: 1,
          region: region,
          scale: 2,
          partRevision: 1,
        );
        const d = TileRequest(partIndex: 2, region: region, scale: 2);
        expect(a, b);
        expect(a.hashCode, b.hashCode);
        expect(a, isNot(c));
        expect(a, isNot(d));
        expect({a, b, c, d}, hasLength(3));
      },
    );
  });

  group('PixelTile', () {
    test('byteSize, ownership and defaults', () {
      final t = PixelTile(pixels: Uint8List(4 * 3 * 2), width: 3, height: 2);
      expect(t.format, TilePixelFormat.rgba8888);
      expect(t.rowBytes, 12);
      expect(t.byteSize, 24);
      expect(t.isDisposed, isFalse);
      t.dispose();
      t.dispose();
      expect(t.isDisposed, isTrue);
    });

    test('formats map to dart:ui pixel formats', () {
      expect(TilePixelFormat.rgba8888.pixelFormat, ui.PixelFormat.rgba8888);
      expect(TilePixelFormat.bgra8888.pixelFormat, ui.PixelFormat.bgra8888);
    });

    test('toImage uploads rgba pixels without per-pixel conversion', () async {
      // 2x1: red, then blue (opaque, premultiplied).
      final t = PixelTile(
        pixels: Uint8List.fromList([255, 0, 0, 255, 0, 0, 255, 255]),
        width: 2,
        height: 1,
      );
      final image = await t.toImage();
      addTearDown(image.dispose);
      expect((image.width, image.height), (2, 1));
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      expect(data.buffer.asUint8List(), [255, 0, 0, 255, 0, 0, 255, 255]);
    });

    test('toImage reads bgra and honours rowBytes padding', () async {
      // 2x2 BGRA with 12-byte rows (4 bytes of padding each).
      final bgra = Uint8List.fromList([
        0,
        0,
        255,
        255,
        /* red */ 255,
        0,
        0,
        255,
        /* blue */ 9,
        9,
        9,
        9,
        0,
        255,
        0,
        255,
        /* green */ 255,
        255,
        255,
        255,
        /* white */ 9,
        9,
        9,
        9,
      ]);
      final t = PixelTile(
        pixels: bgra,
        width: 2,
        height: 2,
        format: TilePixelFormat.bgra8888,
        rowBytes: 12,
      );
      final image = await t.toImage();
      addTearDown(image.dispose);
      final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
          .buffer
          .asUint8List();
      expect(rgba, [
        255,
        0,
        0,
        255,
        /* red */ 0,
        0,
        255,
        255,
        /* blue */
        0,
        255,
        0,
        255,
        /* green */ 255,
        255,
        255,
        255 /* white */,
      ]);
    });
  });

  group('ImageTile', () {
    test('wraps a ui.Image, reports size and disposes it once', () async {
      final image = await _image(8, 4);
      final t = ImageTile(image);
      expect((t.width, t.height), (8, 4));
      expect(t.byteSize, 8 * 4 * 4);
      t.dispose();
      t.dispose(); // idempotent: a second image.dispose would throw
      expect(image.debugDisposed, isTrue);
    });
  });

  test('RenderedTile is sealed: switch is exhaustive', () async {
    String kind(RenderedTile t) => switch (t) {
      ImageTile() => 'image',
      PixelTile() => 'pixels',
    };
    expect(
      kind(PixelTile(pixels: Uint8List(4), width: 1, height: 1)),
      'pixels',
    );
    expect(kind(ImageTile(await _image(1, 1))), 'image');
  });
}
