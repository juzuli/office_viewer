import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_blip.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_records.dart';

import '../ppt/ppt_writer.dart';

OdRecord _at(Uint8List b) => OdRecords.at(b, 0, b.length)!;

void main() {
  // The BStore is read through the reader in ppt_reader_test.dart; here the
  // record level is exercised directly.
  group('readBlip', () {
    test('PNG with one UID', () {
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
      final r = _at(BlipSpec.png(png).record);
      final b = readBlip(r)!;
      expect(b.format, OdBlipFormat.png);
      expect(b.data, png);
      expect(b.format.extension, 'png');
      expect(b.format.isPlaceholder, isFalse);
      expect(b.uid, hasLength(32));
    });

    test('JPEG with two UIDs (odd instance)', () {
      final data = [0xFF, 0xD8, 0xFF, 0xE0, 5];
      final body = Uint8List.fromList([...List.filled(32, 2), 0xFF, ...data]);
      final bytes = rec(0, 0x46B, 0xF01D, body);
      final b = readBlip(OdRecords.at(bytes, 0, bytes.length)!)!;
      expect(b.format, OdBlipFormat.jpeg);
      expect(b.data, data);
      expect(b.format.extension, 'jpg');
    });

    test('DIB gets a bitmap file header with the pixel offset', () {
      // 40 byte BITMAPINFOHEADER, 2x1, 24 bit, no palette, 8 bytes of pixels.
      final header = Uint8List(40);
      final bd = ByteData.sublistView(header);
      bd.setUint32(0, 40, Endian.little);
      bd.setInt32(4, 2, Endian.little);
      bd.setInt32(8, 1, Endian.little);
      bd.setUint16(12, 1, Endian.little);
      bd.setUint16(14, 24, Endian.little);
      final dib = [...header, 1, 2, 3, 4, 5, 6, 0, 0];
      final b = readBlip(_at(BlipSpec.dib(dib).record))!;
      expect(b.format, OdBlipFormat.dib);
      expect(b.format.extension, 'bmp');
      expect(b.data[0], 0x42);
      expect(b.data[1], 0x4D);
      final out = ByteData.sublistView(b.data);
      expect(out.getUint32(2, Endian.little), dib.length + 14);
      expect(out.getUint32(10, Endian.little), 14 + 40);
      expect(b.data.sublist(14), dib);
    });

    test('DIB palette size is counted in the pixel offset', () {
      final header = Uint8List(40);
      final bd = ByteData.sublistView(header);
      bd.setUint32(0, 40, Endian.little);
      bd.setInt32(4, 1, Endian.little);
      bd.setInt32(8, 1, Endian.little);
      bd.setUint16(12, 1, Endian.little);
      bd.setUint16(14, 8, Endian.little);
      final dib = [...header, ...List.filled(256 * 4, 0), 9];
      final b = readBlip(_at(BlipSpec.dib(dib).record))!;
      expect(
        ByteData.sublistView(b.data).getUint32(10, Endian.little),
        14 + 40 + 1024,
      );
    });

    test('EMF stored uncompressed is kept as it is (not a placeholder)', () {
      final emf = List.generate(60, (i) => i);
      final b = readBlip(_at(BlipSpec.emf(emf).record))!;
      expect(b.format, OdBlipFormat.emf);
      // EMF and WMF are drawn by the metafile player; PICT and TIFF are not.
      expect(b.format.isPlaceholder, isFalse);
      expect(OdBlipFormat.wmf.isPlaceholder, isFalse);
      expect(OdBlipFormat.pict.isPlaceholder, isTrue);
      expect(OdBlipFormat.tiff.isPlaceholder, isTrue);
      expect(b.data, emf);
    });

    test('a deflated metafile is inflated', () {
      final emf = List.generate(200, (i) => i % 7);
      final z = const ZLibEncoder().encode(emf);
      final body = Uint8List.fromList([
        ...List.filled(16, 3),
        ...u32(emf.length),
        ...List.filled(24, 0),
        ...u32(z.length),
        0, // deflate
        0xFE,
        ...z,
      ]);
      final bytes = rec(0, 0x216, 0xF01B, body); // WMF
      final b = readBlip(OdRecords.at(bytes, 0, bytes.length)!)!;
      expect(b.format, OdBlipFormat.wmf);
      expect(b.data, emf);
    });

    test('a corrupt deflate stream or a size over the cap gives null', () {
      final body = Uint8List.fromList([
        ...List.filled(16, 3),
        ...u32(100),
        ...List.filled(24, 0),
        ...u32(4),
        0,
        0xFE,
        1,
        2,
        3,
        4,
      ]);
      final bytes = rec(0, 0x3D4, 0xF01A, body);
      expect(readBlip(OdRecords.at(bytes, 0, bytes.length)!), isNull);
      final big = Uint8List.fromList([
        ...List.filled(16, 3),
        ...u32(1 << 30),
        ...List.filled(24, 0),
        ...u32(4),
        0,
        0xFE,
        1,
        2,
        3,
        4,
      ]);
      final bigRec = rec(0, 0x3D4, 0xF01A, big);
      expect(
        readBlip(OdRecords.at(bigRec, 0, bigRec.length)!, maxBytes: 1000),
        isNull,
      );
    });

    test('short bodies give null', () {
      final bytes = rec(0, 0x6E0, 0xF01E, [1, 2, 3]);
      expect(readBlip(OdRecords.at(bytes, 0, bytes.length)!), isNull);
      final dib = rec(0, 0x7A8, 0xF01F, List.filled(20, 0));
      expect(readBlip(OdRecords.at(dib, 0, dib.length)!), isNull);
    });
  });

  group('OdBlipStore', () {
    OdRecord storeOf(List<Uint8List> kids) {
      final bytes = cont(0xF001, kids, inst: kids.length);
      return OdRecords.at(bytes, 0, bytes.length)!;
    }

    Uint8List bse(
      Uint8List blipRec, {
      int fo = 0xFFFFFFFF,
      bool embed = false,
    }) => rec(2, 6, 0xF007, [
      6,
      6,
      ...List.filled(16, 0xAB),
      ...u16(0xFF),
      ...u32(blipRec.length),
      ...u32(2),
      ...u32(fo),
      0,
      0,
      0,
      0,
      if (embed) ...blipRec,
    ]);

    test('embedded BLIPs and 1-based indexing', () {
      final a = BlipSpec.png([1, 2]).record;
      final b = BlipSpec.jpeg([3, 4]).record;
      final s = OdBlipStore.read(
        storeOf([bse(a, embed: true), bse(b, embed: true)]),
        null,
      );
      expect(s.entries, hasLength(2));
      expect(s[1]!.format, OdBlipFormat.png);
      expect(s[2]!.format, OdBlipFormat.jpeg);
      expect(s[0], isNull);
      expect(s[3], isNull);
      expect(s.entries[0].refCount, 2);
      expect(s.entries[0].uid, 'ab' * 16);
    });

    test('delay stream BLIPs are read at foDelay', () {
      final a = BlipSpec.png([1, 2]).record;
      final b = BlipSpec.jpeg([3, 4]).record;
      final stream = Uint8List.fromList([...a, ...b]);
      final s = OdBlipStore.read(
        storeOf([bse(a, fo: 0), bse(b, fo: a.length)]),
        stream,
      );
      expect(s[1]!.data, [1, 2]);
      expect(s[2]!.data, [3, 4]);
    });

    test('a missing or bad foDelay leaves a null slot that still counts', () {
      final a = BlipSpec.png([1]).record;
      final s = OdBlipStore.read(
        storeOf([
          bse(a, fo: 99999),
          bse(a, fo: 0),
          rec(2, 6, 0xF007, [1, 2, 3]),
        ]),
        a,
      );
      expect(s.entries, hasLength(3));
      expect(s[1], isNull);
      expect(s[2], isNotNull);
      expect(s[3], isNull);
    });

    test('a BLIP stored directly in the container', () {
      final a = BlipSpec.png([8]).record;
      final s = OdBlipStore.read(storeOf([a]), null);
      expect(s[1]!.data, [8]);
    });
  });
}
