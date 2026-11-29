import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/limits.dart';
import 'package:office_viewer/src/engines/office/metafile/dib.dart';
import 'package:office_viewer/src/engines/office/metafile/emf_reader.dart';
import 'package:office_viewer/src/engines/office/metafile/metafile.dart';
import 'package:office_viewer/src/engines/office/metafile/wmf_reader.dart';

import 'metafile_writer.dart';

List<T> _of<T>(Metafile mf) => mf.records.whereType<T>().toList();

void main() {
  group('sniffMetafile', () {
    test('tells EMF, placeable and standard WMF from other bytes', () {
      expect(sniffMetafile(EmfWriter().build()), MetafileFormat.emf);
      expect(
        sniffMetafile(WmfWriter(placeable: (0, 0, 10, 10, 1440)).build()),
        MetafileFormat.wmf,
      );
      expect(sniffMetafile(WmfWriter().build()), MetafileFormat.wmf);
      expect(
        sniffMetafile(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0, 0])),
        isNull,
      );
      expect(sniffMetafile(Uint8List(0)), isNull);
      // A WMF header with an unknown version is not taken for a WMF.
      final odd = WmfWriter().build()..[5] = 7;
      expect(sniffMetafile(odd), isNull);
    });
  });

  group('WMF', () {
    test('the placeable header gives the frame and units per inch', () {
      final w = WmfWriter(placeable: (100, 200, 1100, 700, 1000))
        ..rectangle(100, 200, 600, 700);
      final mf = readWmf(w.build())!;
      expect(mf.format, MetafileFormat.wmf);
      expect(
        (mf.originX, mf.originY, mf.extentX, mf.extentY),
        (100, 200, 1000, 500),
      );
      expect(mf.unitsPerInch, 1000);
      expect(mf.aspect, closeTo(0.5, 1e-9));
      expect(mf.truncated, isFalse);
    });

    test('without a placeable header the first window is the frame', () {
      final w = WmfWriter()
        ..setWindowOrg(-1821, -365)
        ..setWindowExt(1885, -2022)
        ..polygon([(-842, -382), (-862, -381), (-881, -900)])
        ..setWindowExt(10, 10); // later windows do not move the frame
      final mf = readWmf(w.build())!;
      expect(
        (mf.originX, mf.originY, mf.extentX, mf.extentY),
        (-1821, -365, 1885, -2022),
      );
      expect(mf.unitsPerInch, isNull);
    });

    test('without any window the drawn extent is the frame', () {
      final w = WmfWriter()
        ..rectangle(10, 20, 110, 70)
        ..lineTo(150, 30);
      final mf = readWmf(w.build())!;
      expect(
        (mf.originX, mf.originY, mf.extentX, mf.extentY),
        (10, 20, 140, 50),
      );
    });

    test('an empty WMF without a frame reads as null', () {
      expect(readWmf(WmfWriter().build()), isNull);
    });

    test('parameters are read in the reverse GDI order', () {
      final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
        ..moveTo(1, 2)
        ..lineTo(3, 4)
        ..rectangle(10, 20, 30, 40)
        ..roundRect(1, 2, 3, 4, 5, 6)
        ..arcLike(0x081A, 0, 0, 50, 60, 50, 30, 25, 0)
        ..setPixel(7, 8, rgb(1, 2, 3))
        ..intersectClipRect(11, 12, 13, 14);
      final mf = readWmf(w.build())!;
      final move = _of<MfMoveTo>(mf).single;
      expect((move.x, move.y), (1, 2));
      final line = _of<MfLineTo>(mf).single;
      expect((line.x, line.y), (3, 4));
      final shapes = _of<MfShape>(mf);
      expect(shapes[0].kind, MfShapeKind.rectangle);
      expect(
        (shapes[0].left, shapes[0].top, shapes[0].right, shapes[0].bottom),
        (10, 20, 30, 40),
      );
      expect((shapes[1].cornerW, shapes[1].cornerH), (5, 6));
      final pie = _of<MfArc>(mf).single;
      expect(pie.kind, MfArcKind.pie);
      expect(
        (pie.right, pie.bottom, pie.x1, pie.y1, pie.x2, pie.y2),
        (50, 60, 50, 30, 25, 0),
      );
      final px = _of<MfSetPixel>(mf).single;
      expect((px.x, px.y, px.color), (7, 8, rgb(1, 2, 3)));
      final clip = _of<MfClipRect>(mf).single;
      expect((clip.left, clip.top, clip.right, clip.bottom), (11, 12, 13, 14));
      expect(clip.exclude, isFalse);
    });

    test('a new object takes the lowest free slot; deleting frees it', () {
      final w = WmfWriter(placeable: (0, 0, 10, 10, 1440), objects: 2)
        ..createPen(0, 1, 0) // slot 0
        ..createBrush(0, rgb(255, 0, 0)) // slot 1
        ..deleteObject(0)
        ..createFont(-12) // slot 0 again
        ..createBrush(0, 0) // table full: grows to slot 2
        ..deleteObject(1)
        ..createPen(0, 2, 0); // slot 1
      final mf = readWmf(w.build())!;
      final created = _of<MfCreateObject>(mf);
      expect(created.map((c) => c.index), [0, 1, 0, 2, 1]);
      expect(created[0].object, isA<MfPen>());
      expect(created[2].object, isA<MfFont>());
      expect(_of<MfDeleteObject>(mf).map((d) => d.index), [0, 1]);
    });

    test('a region selected as an object becomes the clip', () {
      final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
        ..createRegion(10, 20, 30, 40)
        ..selectObject(0)
        ..selectClipRegion(0);
      final mf = readWmf(w.build())!;
      final clips = _of<MfSetClipRegion>(mf);
      expect(clips, hasLength(2));
      expect(clips.first.rects, [10, 20, 30, 40]);
      expect(clips.first.logical, isTrue);
      expect(_of<MfSelectObject>(mf), isEmpty);
    });

    test('text: TEXTOUT and EXTTEXTOUT with a rectangle and advances', () {
      final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
        ..textOut(5, 6, 'odd')
        ..extTextOut(
          7,
          8,
          'ab',
          options: 0x0002,
          rect: (1, 2, 3, 4),
          dx: [10, 11],
        )
        ..extTextOut(9, 10, 'x');
      final texts = _of<MfText>(readWmf(w.build())!);
      expect(texts, hasLength(3));
      expect(String.fromCharCodes(texts[0].ansi!), 'odd');
      expect((texts[0].x, texts[0].y), (5, 6));
      expect(String.fromCharCodes(texts[1].ansi!), 'ab');
      expect(texts[1].rect, [1, 2, 3, 4]);
      expect(texts[1].dx, [10, 11]);
      expect(texts[2].rect, isNull);
      expect(texts[2].dx, isNull);
    });

    test('poly-polygons keep their point counts', () {
      final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
        ..polyPolygon([
          [(0, 0), (10, 0), (10, 10)],
          [(20, 20), (30, 20), (30, 30), (20, 30)],
        ]);
      final pp = _of<MfPolyPoly>(readWmf(w.build())!).single;
      expect(pp.counts, [3, 4]);
      expect(pp.points.length, 14);
      expect(pp.closed, isTrue);
    });

    test('a DIB record keeps its bitmap', () {
      final dib = dib24([
        [(255, 0, 0), (0, 255, 0)],
      ]);
      final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
        ..stretchDib(0x00CC0020, (0, 0, 100, 100), (0, 0, 2, 1), dib);
      final blit = _of<MfBlit>(readWmf(w.build())!).single;
      expect(blit.kind, MfBlitKind.dibits);
      expect((blit.dstW, blit.dstH, blit.srcW, blit.srcH), (100, 100, 2, 1));
      expect(parseDibInfo(blit.dib!.info)!.width, 2);
      expect(blit.dib!.bits.length, 8);
    });

    test('a file cut inside a record keeps what was read', () {
      final full =
          (WmfWriter(placeable: (0, 0, 100, 100, 1440))
                ..rectangle(0, 0, 10, 10)
                ..rectangle(0, 0, 20, 20))
              .build();
      final cut = Uint8List.sublistView(full, 0, full.length - 10);
      final mf = readWmf(cut)!;
      expect(mf.truncated, isTrue);
      expect(_of<MfShape>(mf), hasLength(1));
    });
  });

  group('EMF', () {
    test('the frame maps to reference pixels', () {
      final mf = readEmf(EmfWriter(bounds: (10, 20, 109, 69)).build())!;
      expect(mf.format, MetafileFormat.emf);
      expect(mf.originX, closeTo(10, 0.01));
      expect(mf.originY, closeTo(20, 0.01));
      expect(mf.extentX, closeTo(100, 0.01));
      expect(mf.extentY, closeTo(50, 0.01));
      expect(mf.pxPerMmX, closeTo(1000 / 254, 1e-9));
    });

    test('a degenerate frame falls back to the bounds', () {
      final mf = readEmf(
        EmfWriter(bounds: (0, 0, 49, 9), frame: (0, 0, 0, 0)).build(),
      )!;
      expect((mf.extentX, mf.extentY), (50, 10));
    });

    test('a header description is not read as the header extension', () {
      // 88-byte header + description: bytes 100..108 hold text, not the
      // micrometre size.
      final mf = readEmf(
        EmfWriter(
          description: 'A long description',
          bounds: (0, 0, 99, 99),
        ).build(),
      )!;
      expect(mf.pxPerMmX, closeTo(1000 / 254, 1e-9));
      expect(mf.extentX, closeTo(100, 0.01));
    });

    test('records dispatch; stock objects get negative indexes', () {
      final w = EmfWriter()
        ..setMapMode(8)
        ..setWindowExt(200, 100)
        ..createPen(1, 0, 3, rgb(1, 2, 3))
        ..selectObject(1)
        ..selectObject(EmfWriter.stock(5)) // NULL_BRUSH
        ..deleteObject(1)
        ..poly16(86, [(1, 2), (3, 4), (5, 6)])
        ..poly(3, [(100000, -5), (7, 8), (9, 10)])
        ..polyPolygon16([
          [(0, 0), (1, 0), (1, 1)],
          [(5, 5), (6, 5), (6, 6)],
        ]);
      final mf = readEmf(w.build())!;
      expect(_of<MfSetValue>(mf).single.what, MfValue.mapMode);
      final ext = _of<MfSetOrgExt>(mf).single;
      expect((ext.kind, ext.x, ext.y), (MfOrgExt.windowExt, 200, 100));
      final pen = _of<MfCreateObject>(mf).single;
      expect(pen.index, 1);
      expect((pen.object as MfPen).width, 3);
      expect(_of<MfSelectObject>(mf).map((s) => s.index), [
        1,
        Gdi.stockIndex(Gdi.nullBrush),
      ]);
      expect(_of<MfDeleteObject>(mf).single.index, 1);
      final polys = _of<MfPoly>(mf);
      expect(polys[0].points, [1, 2, 3, 4, 5, 6]);
      expect(polys[1].points.first, 100000);
      expect(_of<MfPolyPoly>(mf).single.counts, [3, 3]);
    });

    test('EXTTEXTOUTW reads the string and advances; fonts are collected', () {
      final w = EmfWriter()
        ..createFont(1, -20, face: 'Times New Roman')
        ..extTextOutW(10, 20, 'Hé!', dx: [5, 6, 7]);
      final mf = readEmf(w.build())!;
      final t = _of<MfText>(mf).single;
      expect(t.text, 'Hé!');
      expect((t.x, t.y), (10, 20));
      expect(t.dx, [5, 6, 7]);
      expect(mf.faces, {'Times New Roman'});
      final font = _of<MfCreateObject>(mf).single.object as MfFont;
      expect(font.height, -20);
    });

    test('an EMF+ only file reads as null; a dual one keeps its GDI', () {
      final plusOnly = EmfWriter()
        ..comment([0x45, 0x4D, 0x46, 0x2B, 1, 0, 0, 0]);
      expect(readEmf(plusOnly.build()), isNull);
      final dual = EmfWriter()
        ..comment([0x45, 0x4D, 0x46, 0x2B, 1, 0, 0, 0])
        ..rectangle(0, 0, 10, 10);
      expect(_of<MfShape>(readEmf(dual.build())!), hasLength(1));
    });

    test('a file cut inside a record keeps what was read', () {
      final full =
          (EmfWriter()
                ..rectangle(0, 0, 10, 10)
                ..ellipse(0, 0, 10, 10))
              .build();
      final mf = readEmf(Uint8List.sublistView(full, 0, full.length - 24))!;
      expect(mf.truncated, isTrue);
      expect(_of<MfShape>(mf), hasLength(1));
    });

    test('gzip (.emz) streams are inflated', () {
      final emf = (EmfWriter()..rectangle(0, 0, 10, 10)).build();
      final gz = Uint8List.fromList(const GZipEncoder().encode(emf));
      final mf = readMetafile(gz)!;
      expect(mf.format, MetafileFormat.emf);
      expect(readMetafile(gz, gzip: true), isNotNull);
      // A gzip stream that is not a metafile.
      final junk = Uint8List.fromList(
        const GZipEncoder().encode(List.filled(100, 7)),
      );
      expect(readMetafile(junk), isNull);
    });
  });

  group('broken input never throws', () {
    test('garbage, empty and cut headers read as null', () {
      final emf = EmfWriter().build();
      final wmf = WmfWriter(placeable: (0, 0, 10, 10, 1440)).build();
      for (final bytes in [
        Uint8List(0),
        Uint8List(5),
        Uint8List.fromList(List.generate(300, (i) => (i * 37) & 0xFF)),
        Uint8List.sublistView(emf, 0, 60),
        Uint8List.sublistView(wmf, 0, 30),
        Uint8List.fromList([1, 0, 9, 0, 0, 3]),
      ]) {
        expect(readMetafile(bytes), isNull, reason: '${bytes.length} bytes');
        expect(readEmf(bytes), isNull);
        expect(readWmf(bytes), isNull);
      }
    });

    test('a record size past the end or zero stops reading', () {
      final w = EmfWriter()..rectangle(0, 0, 10, 10);
      final b = w.build();
      // Corrupt the rectangle's size field.
      ByteData.sublistView(b).setUint32(88 + 4, 0x7FFFFFF0, Endian.little);
      final mf = readEmf(b)!;
      expect(mf.records, isEmpty);
      expect(mf.truncated, isTrue);
    });
  });

  group('limits (one breach test per metafile limit)', () {
    test('maxMetafileRecords', () {
      final w = EmfWriter();
      for (var i = 0; i < 20; i++) {
        w.rectangle(0, 0, i, i);
      }
      expect(readEmf(w.build()), isNotNull);
      expect(
        readEmf(
          w.build(),
          limits: const ResourceLimits(maxMetafileRecords: 10),
        ),
        isNull,
      );
      final wmf = WmfWriter(placeable: (0, 0, 10, 10, 1440));
      for (var i = 0; i < 20; i++) {
        wmf.rectangle(0, 0, i, i);
      }
      expect(
        readWmf(
          wmf.build(),
          limits: const ResourceLimits(maxMetafileRecords: 10),
        ),
        isNull,
      );
    });

    test('maxMetafileObjects', () {
      const lim = ResourceLimits(maxMetafileObjects: 4);
      // Declared table sizes.
      expect(readEmf(EmfWriter(handles: 5).build(), limits: lim), isNull);
      expect(
        readWmf(
          WmfWriter(placeable: (0, 0, 10, 10, 1440), objects: 5).build(),
          limits: lim,
        ),
        isNull,
      );
      // An object index past the cap.
      final emf = EmfWriter(handles: 2)..createBrush(9, 0, 0);
      expect(readEmf(emf.build(), limits: lim), isNull);
      // A WMF table that keeps growing.
      final wmf = WmfWriter(placeable: (0, 0, 10, 10, 1440), objects: 1);
      for (var i = 0; i < 6; i++) {
        wmf.createBrush(0, 0);
      }
      expect(readWmf(wmf.build(), limits: lim), isNull);
      expect(readWmf(wmf.build()), isNotNull);
    });

    test('maxMetafileSaveDepth', () {
      const lim = ResourceLimits(maxMetafileSaveDepth: 3);
      final emf = EmfWriter();
      final wmf = WmfWriter(placeable: (0, 0, 10, 10, 1440));
      for (var i = 0; i < 4; i++) {
        emf.saveDc();
        wmf.saveDc();
      }
      expect(readEmf(emf.build(), limits: lim), isNull);
      expect(readWmf(wmf.build(), limits: lim), isNull);
      // Restoring keeps the depth down.
      final ok = EmfWriter();
      for (var i = 0; i < 10; i++) {
        ok
          ..saveDc()
          ..restoreDc(-1);
      }
      expect(readEmf(ok.build(), limits: lim), isNotNull);
    });

    test('maxMetafilePolyPoints', () {
      const lim = ResourceLimits(maxMetafilePolyPoints: 5);
      final pts = [for (var i = 0; i < 6; i++) (i, i)];
      expect(
        readEmf((EmfWriter()..poly16(86, pts)).build(), limits: lim),
        isNull,
      );
      expect(
        readWmf(
          (WmfWriter(placeable: (0, 0, 10, 10, 1440))..polygon(pts)).build(),
          limits: lim,
        ),
        isNull,
      );
      expect(
        readEmf(
          (EmfWriter()..poly16(86, pts.take(5).toList())).build(),
          limits: lim,
        ),
        isNotNull,
      );
    });

    test('defaults', () {
      const d = ResourceLimits.defaults;
      expect(d.maxMetafileRecords, 1000000);
      expect(d.maxMetafileObjects, 65535);
      expect(d.maxMetafileSaveDepth, 1024);
      expect(d.maxMetafilePolyPoints, 1000000);
    });
  });

  group('DIB decoding', () {
    test('24-bit bottom-up rows come out top-down', () {
      final dib = splitPackedDib(
        dib24([
          [(255, 0, 0), (0, 255, 0)],
          [(0, 0, 255), (10, 20, 30)],
        ]),
      )!;
      final px = decodeDib(dib)!;
      expect((px.width, px.height), (2, 2));
      expect(px.rgba.sublist(0, 4), [255, 0, 0, 255]);
      expect(px.rgba.sublist(4, 8), [0, 255, 0, 255]);
      expect(px.rgba.sublist(8, 12), [0, 0, 255, 255]);
      expect(px.rgba.sublist(12, 16), [10, 20, 30, 255]);
    });

    test('1-bit with a colour table; mono mask variant', () {
      final dib = splitPackedDib(
        dib1(
          [
            [0, 1],
          ],
          zero: (200, 0, 0),
          one: (0, 0, 200),
        ),
      )!;
      expect(decodeDib(dib)!.rgba, [200, 0, 0, 255, 0, 0, 200, 255]);
      expect(decodeDib(dib, variant: DibVariant.monoMask)!.rgba, [
        255,
        255,
        255,
        255,
        0,
        0,
        0,
        0,
      ]);
    });

    test('inverse luma mask: white is transparent, black opaque', () {
      final dib = splitPackedDib(
        dib24([
          [(255, 255, 255), (0, 0, 0)],
        ]),
      )!;
      final px = decodeDib(dib, variant: DibVariant.inverseLumaMask)!;
      expect(px.rgba[3], 0);
      expect(px.rgba[7], 255);
    });

    test('RLE8 decodes runs, absolute runs and end of line', () {
      // 4 x 2, 8-bit, palette: 0 black, 1 red, 2 green.
      final info = BytesBuilder()
        ..add([40, 0, 0, 0, 4, 0, 0, 0, 2, 0, 0, 0, 1, 0, 8, 0])
        ..add([1, 0, 0, 0]) // BI_RLE8
        ..add(List.filled(12, 0))
        ..add([3, 0, 0, 0, 0, 0, 0, 0])
        ..add([0, 0, 0, 0, 0, 0, 255, 0, 0, 255, 0, 0]);
      final bits = [
        4, 1, 0, 0, // bottom row: 4 x red, end of line
        0, 4, 2, 1, 2, 1, // top row: absolute run g r g r
        0, 1, // end of bitmap
      ];
      final px = decodeDib(MfDib(info.takeBytes(), Uint8List.fromList(bits)))!;
      expect(px.rgba.sublist(0, 4), [0, 255, 0, 255]); // top-left green
      expect(px.rgba.sublist(4, 8), [255, 0, 0, 255]);
      expect(px.rgba.sublist(16, 20), [255, 0, 0, 255]); // bottom row red
    });

    test('32-bit alpha only with the alpha variant (premultiplied)', () {
      final info = BytesBuilder()
        ..add([40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 32, 0])
        ..add(List.filled(24, 0));
      final dib = MfDib(info.takeBytes(), Uint8List.fromList([0, 0, 64, 128]));
      expect(decodeDib(dib)!.rgba, [64, 0, 0, 255]);
      expect(decodeDib(dib, variant: DibVariant.alpha)!.rgba, [64, 0, 0, 128]);
    });

    test('a large DIB is box-averaged below maxDim', () {
      final rows = [
        for (var y = 0; y < 40; y++)
          [for (var x = 0; x < 40; x++) (x.isEven ? 255 : 0, 0, 0)],
      ];
      final px = decodeDib(splitPackedDib(dib24(rows))!, maxDim: 10)!;
      expect((px.width, px.height), (10, 10));
      expect(px.rgba[0], closeTo(128, 1));
    });

    test('broken DIBs decode to null', () {
      expect(decodeDib(MfDib(Uint8List(4), Uint8List(0))), isNull);
      final info = Uint8List(40)
        ..buffer.asByteData().setUint32(0, 40, Endian.little)
        ..buffer.asByteData().setInt32(4, 100000, Endian.little)
        ..buffer.asByteData().setInt32(8, 100000, Endian.little)
        ..buffer.asByteData().setUint16(14, 24, Endian.little);
      expect(decodeDib(MfDib(info, Uint8List(0))), isNull);
    });
  });
}
