// Deterministic fuzzing of the EMF / WMF readers and the player: mutated
// files must never throw out of `readMetafile` or `renderMetafile`.
@Tags(['fuzz'])
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/metafile/metafile.dart';
import 'package:office_viewer/src/engines/office/metafile/metafile_renderer.dart';

import 'metafile_writer.dart';

/// Seed files that touch most record kinds.
List<Uint8List> _seeds() {
  final dib = dib24([
    [(255, 0, 0), (0, 255, 0)],
    [(0, 0, 255), (255, 255, 255)],
  ]);
  final mono = dib1([
    [0, 1, 0, 1],
    [1, 0, 1, 0],
  ]);
  final emf = EmfWriter()
    ..setMapMode(8)
    ..setWindowExt(200, 200)
    ..setViewportExt(100, 100)
    ..saveDc()
    ..createPen(1, 0x00012200, 4, rgb(1, 2, 3))
    ..extCreatePen(2, 0x00010007, 3, rgb(9, 9, 9), entries: [4, 2, 1, 2])
    ..createBrush(3, 2, rgb(0, 0, 0), 4)
    ..createDibPatternBrush(4, mono, mono: true)
    ..createFont(5, -24, escapement: 300, italic: true)
    ..selectObject(1)
    ..selectObject(3)
    ..selectObject(5)
    ..rectangle(10, 10, 90, 90)
    ..roundRect(5, 5, 50, 50, 10, 10)
    ..arcLike(47, 0, 0, 100, 100, 100, 50, 50, 0)
    ..arcLike(55, 0, 0, 100, 100, 0, 50, 50, 100)
    ..poly16(86, [(0, 0), (50, 10), (30, 60)])
    ..poly16(88, [(0, 0), (50, 10), (30, 60)])
    ..polyPolygon16([
      [(0, 0), (40, 0), (40, 40)],
      [(10, 10), (20, 10), (20, 20)],
    ])
    ..beginPath()
    ..moveTo(0, 0)
    ..lineTo(100, 0)
    ..lineTo(100, 100)
    ..closeFigure()
    ..endPath()
    ..selectClipPath(1)
    ..intersectClipRect(0, 0, 150, 150)
    ..excludeClipRect(20, 20, 30, 30)
    ..extSelectClipRgn(2, [(0, 0, 60, 60)])
    ..stretchDibits((0, 0, 50, 50), (0, 0, 2, 2), dib)
    ..bitBlt((0, 0, 4, 2), 0x008800C6, mono)
    ..bitBlt((0, 0, 4, 2), 0x00EE0086, mono)
    ..setWorldTransform(0.7, 0.7, -0.7, 0.7, 10, 10)
    ..extTextOutW(
      10,
      20,
      'Fuzz',
      options: 6,
      rect: (0, 0, 80, 40),
      dx: [5, 6, 7, 8],
    )
    ..gradientFill(
      2,
      [(0, 0, 255, 0, 0), (90, 0, 0, 255, 0), (0, 90, 0, 0, 255)],
      [0, 1, 2],
    )
    ..restoreDc(-1)
    ..setPixel(3, 3, rgb(9, 8, 7));
  final wmf = WmfWriter(placeable: (0, 0, 1000, 800, 1440))
    ..setWindowOrg(0, 0)
    ..setWindowExt(1000, 800)
    ..createPen(2, 5, rgb(255, 0, 0))
    ..createBrush(2, rgb(0, 0, 255), 3)
    ..createFont(-80, face: 'Times New Roman')
    ..createRegion(10, 10, 300, 300)
    ..dibCreatePatternBrush(dib)
    ..selectObject(0)
    ..selectObject(1)
    ..selectObject(2)
    ..saveDc()
    ..intersectClipRect(0, 0, 900, 700)
    ..rectangle(10, 10, 500, 500)
    ..ellipse(100, 100, 600, 400)
    ..arcLike(0x0830, 0, 0, 400, 400, 400, 200, 0, 200)
    ..polyPolygon([
      [(0, 0), (100, 0), (100, 100)],
      [(200, 200), (300, 200), (300, 300)],
    ])
    ..textOut(50, 50, 'Hello')
    ..extTextOut(
      60,
      60,
      'World',
      options: 4,
      rect: (0, 0, 500, 100),
      dx: [9, 9, 9, 9, 9],
    )
    ..selectClipRegion(3)
    ..patBlt(0x00F00021, 0, 0, 100, 100)
    ..stretchDib(0x00CC0020, (0, 0, 300, 300), (0, 0, 2, 2), dib)
    ..restoreDc(-1)
    ..deleteObject(1)
    ..createBrush(0, 0);
  return [emf.build(), wmf.build()];
}

Uint8List _mutate(Uint8List src, math.Random r) {
  final b = Uint8List.fromList(src);
  switch (r.nextInt(5)) {
    case 0: // flip a few bytes
      for (var i = 0, n = 1 + r.nextInt(8); i < n; i++) {
        b[r.nextInt(b.length)] = r.nextInt(256);
      }
      return b;
    case 1: // truncate
      return Uint8List.sublistView(b, 0, r.nextInt(b.length));
    case 2: // an extreme 32-bit value somewhere
      final at = r.nextInt(math.max(1, b.length - 4));
      final v = [0, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000, 0x10000][r.nextInt(5)];
      ByteData.sublistView(b).setUint32(at & ~1, v, Endian.little);
      return b;
    case 3: // duplicate a chunk
      final a = r.nextInt(b.length), n = r.nextInt(64);
      return Uint8List.fromList([
        ...b.sublist(0, a),
        ...b.sublist(a, math.min(b.length, a + n)),
        ...b.sublist(a),
      ]);
    default: // an extreme 16-bit value
      final at = r.nextInt(math.max(1, b.length - 2));
      final v = [0, 0xFFFF, 0x7FFF, 0x8000][r.nextInt(4)];
      ByteData.sublistView(b).setUint16(at, v, Endian.little);
      return b;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  final seeds = _seeds();
  final ppt = PptReader().readFile(
    File('test/fixtures/legacy/sample.ppt').readAsBytesSync(),
  );
  final samples = [ppt.blips[3]!.data, ppt.blips[5]!.data];

  test('the seeds parse and render', () async {
    for (final s in [...seeds, ...samples]) {
      final mf = readMetafile(s);
      expect(mf, isNotNull);
      expect(await renderMetafile(mf!, width: 64), isNotNull);
    }
  });

  test('mutated metafiles never throw when parsed', () {
    final r = math.Random(20261129);
    var parsed = 0;
    for (final s in [...seeds, ...samples]) {
      for (var i = 0; i < 600; i++) {
        if (readMetafile(_mutate(s, r)) != null) parsed++;
      }
    }
    // Most single mutations still leave a readable file.
    expect(parsed, greaterThan(500));
  });

  test('mutated metafiles that parse render without throwing', () async {
    final r = math.Random(7);
    var rendered = 0;
    for (final s in [...seeds, ...samples]) {
      for (var i = 0; i < 40; i++) {
        final mf = readMetafile(_mutate(s, r));
        if (mf == null) continue;
        final img = await renderMetafile(mf, width: 48);
        if (img != null) {
          rendered++;
          img.dispose();
        }
      }
    }
    expect(rendered, greaterThan(40));
  });
}
