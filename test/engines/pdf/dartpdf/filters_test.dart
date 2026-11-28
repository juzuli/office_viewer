import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/filters/decode.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/filters/flate.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/filters/simple_filters.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/objects.dart';

Uint8List _b(String s) => Uint8List.fromList(latin1.encode(s));

Uint8List _zlib(List<int> data, {int level = 6}) =>
    Uint8List.fromList(const ZLibEncoder().encode(data, level: level));

PdfObject _id(PdfObject? o) => o ?? PdfNull.instance;

void main() {
  group('Flate', () {
    test('round trip: text, zeros, random, stored blocks, empty', () {
      final rnd = Random(7);
      final cases = <List<int>>[
        utf8.encode('The quick brown fox jumps over the lazy dog. ' * 400),
        List<int>.filled(200000, 0),
        List<int>.generate(70000, (_) => rnd.nextInt(256)),
        <int>[],
        [1],
      ];
      for (final data in cases) {
        for (final level in [0, 1, 6, 9]) {
          final out = inflate(_zlib(data, level: level));
          expect(out, data, reason: 'len ${data.length} level $level');
        }
      }
    });

    test('raw deflate without a zlib header is accepted', () {
      final z = _zlib(utf8.encode('raw raw raw raw raw'));
      final raw = Uint8List.sublistView(z, 2, z.length - 4);
      expect(utf8.decode(inflate(raw)), 'raw raw raw raw raw');
    });

    test('truncated and corrupt streams yield a prefix, never throw', () {
      final data = utf8.encode('0123456789' * 5000);
      final z = _zlib(data);
      final cut = inflate(Uint8List.sublistView(z, 0, z.length ~/ 2));
      expect(cut.length, greaterThan(0));
      expect(cut.length, lessThan(data.length));
      expect(cut, data.sublist(0, cut.length));
      final bad = Uint8List.fromList(z);
      for (var i = 20; i < bad.length; i += 37) {
        bad[i] ^= 0xFF;
      }
      expect(() => inflate(bad), returnsNormally);
      expect(() => inflate(Uint8List.fromList([1, 2, 3])), returnsNormally);
      expect(inflate(Uint8List(0)), isEmpty);
    });

    test('decompression bombs are capped', () {
      final bomb = _zlib(List<int>.filled(5 * 1024 * 1024, 0), level: 9);
      expect(bomb.length, lessThan(20000));
      expect(
        () => inflate(bomb, maxBytes: 1024 * 1024),
        throwsA(isA<PdfLimitException>()),
      );
    });
  });

  group('LZW, ASCII, RunLength', () {
    test('LZW: example from ISO 32000-1 7.4.4.2', () {
      final out = lzwDecode(
        Uint8List.fromList([
          0x80,
          0x0B,
          0x60,
          0x50,
          0x22,
          0x0C,
          0x0C,
          0x85,
          0x01,
        ]),
      );
      expect(out, [45, 45, 45, 45, 45, 65, 45, 45, 45, 66]);
    });

    test('LZW: code length growth and EarlyChange 0/1 round trip', () {
      // Encoder written here so both EarlyChange settings are exercised.
      for (final early in [1, 0]) {
        final data = Uint8List.fromList([
          for (var i = 0; i < 30000; i++) (i * 7 + (i ~/ 13)) & 0xFF,
        ]);
        expect(lzwDecode(_lzwEncode(data, early), earlyChange: early), data);
      }
    });

    test('ASCIIHex', () {
      expect(asciiHexDecode(_b('48 65 6C6c 6F>')), _b('Hello'));
      expect(asciiHexDecode(_b('4>')), [0x40]);
    });

    test('ASCII85', () {
      expect(ascii85Decode(_b('<~87cURDZ~>')), _b('Hello'));
      expect(ascii85Decode(_b('87cURD]i,"Ebo80~>')), _b('Hello World!'));
      expect(ascii85Decode(_b('z~>')), [0, 0, 0, 0]);
    });

    test('RunLength', () {
      final enc = Uint8List.fromList([2, 97, 98, 99, 254, 120, 128, 9, 9]);
      expect(runLengthDecode(enc), _b('abcxxx'));
    });
  });

  group('predictors', () {
    // Encode rows with each PNG filter type and check the decoder inverts it.
    test('PNG 10..15 (None, Sub, Up, Average, Paeth)', () {
      final rnd = Random(3);
      const cols = 11, colors = 3;
      const rowBytes = cols * colors;
      final rows = [
        for (var r = 0; r < 20; r++)
          Uint8List.fromList([
            for (var i = 0; i < rowBytes; i++) rnd.nextInt(256),
          ]),
      ];
      final enc = BytesBuilder();
      for (var r = 0; r < rows.length; r++) {
        final ft = r % 5;
        enc.addByte(ft);
        final prev = r == 0 ? Uint8List(rowBytes) : rows[r - 1];
        for (var i = 0; i < rowBytes; i++) {
          final a = i >= colors ? rows[r][i - colors] : 0;
          final b = prev[i];
          final c = i >= colors ? prev[i - colors] : 0;
          final x = rows[r][i];
          int pred;
          switch (ft) {
            case 1:
              pred = a;
            case 2:
              pred = b;
            case 3:
              pred = (a + b) >> 1;
            case 4:
              final p = a + b - c;
              final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
              pred = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c);
            default:
              pred = 0;
          }
          enc.addByte((x - pred) & 0xFF);
        }
      }
      final out = applyPredictor(
        enc.takeBytes(),
        predictor: 15,
        colors: colors,
        columns: cols,
      );
      expect(out, [for (final r in rows) ...r]);
    });

    test('TIFF predictor 2 (8 and 16 bit)', () {
      final orig = Uint8List.fromList([
        10,
        20,
        30,
        40,
        50,
        60,
      ]); // 2 px x 3 colors
      final enc = Uint8List.fromList([10, 20, 30, 30, 30, 30]);
      expect(applyPredictor(enc, predictor: 2, colors: 3, columns: 2), orig);
      final enc16 = Uint8List.fromList([0, 1, 0, 1, 0, 1]);
      expect(
        applyPredictor(
          enc16,
          predictor: 2,
          colors: 1,
          bitsPerComponent: 16,
          columns: 3,
        ),
        [0, 1, 0, 2, 0, 3],
      );
    });

    test('truncated final row does not throw', () {
      final out = applyPredictor(
        Uint8List.fromList([2, 1, 2, 3, 2, 1]),
        predictor: 12,
        columns: 3,
      );
      expect(out.length, 4); // 3 bytes of row 0 + 1 of the cut row
    });
  });

  group('filter chains', () {
    PdfStream stream(Map<String, PdfObject> d, Uint8List data) =>
        PdfStream(PdfDict(d), data);

    test('array of filters with DecodeParms; abbreviations', () {
      final text = _b('hello filters');
      final z = _zlib(text);
      final hex = _b(
        '${z.map((e) => e.toRadixString(16).padLeft(2, '0')).join()}>',
      );
      final s = stream({
        'Filter': PdfArray([const PdfName('AHx'), const PdfName('Fl')]),
        'DecodeParms': PdfArray([PdfNull.instance, PdfNull.instance]),
      }, hex);
      final r = decodeStream(s, _id);
      expect(r.pendingFilter, isNull);
      expect(r.bytes, text);
    });

    test('image codecs stop the chain and are reported', () {
      final s = stream({
        'Filter': PdfArray([
          const PdfName('FlateDecode'),
          const PdfName('DCTDecode'),
        ]),
      }, _zlib([1, 2, 3]));
      final r = decodeStream(s, _id);
      expect(r.pendingFilter, 'DCTDecode');
      expect(r.bytes, [1, 2, 3]);
    });

    test('Flate with predictor via DecodeParms', () {
      final raw = Uint8List.fromList([2, 1, 1, 1, 2, 1, 1, 1]); // Up rows of 3
      final s = stream({
        'Filter': const PdfName('FlateDecode'),
        'DecodeParms': PdfDict({
          'Predictor': const PdfNum(12, isInt: true),
          'Columns': const PdfNum(3, isInt: true),
        }),
      }, _zlib(raw));
      expect(decodeStream(s, _id).bytes, [1, 1, 1, 2, 2, 2]);
    });

    test('limits: decoded size cap raises PdfLimitException', () {
      final s = stream({
        'Filter': const PdfName('FlateDecode'),
      }, _zlib(List.filled(100000, 0)));
      expect(
        () =>
            decodeStream(s, _id, limits: const PdfLimits(maxStreamBytes: 1000)),
        throwsA(isA<PdfLimitException>()),
      );
    });
  });
}

/// A straightforward LZW encoder (PDF flavour) for the round-trip test.
Uint8List _lzwEncode(Uint8List data, int early) {
  final out = <int>[];
  var bitBuf = 0, bitCnt = 0;
  void put(int code, int len) {
    bitBuf = (bitBuf << len) | code;
    bitCnt += len;
    while (bitCnt >= 8) {
      out.add((bitBuf >> (bitCnt - 8)) & 0xFF);
      bitCnt -= 8;
    }
    bitBuf &= (1 << bitCnt) - 1;
  }

  var table = <String, int>{};
  void reset() {
    table = {for (var i = 0; i < 256; i++) String.fromCharCode(i): i};
  }

  reset();
  var next = 258, len = 9;
  put(256, len);
  var w = '';
  for (final b in data) {
    final c = String.fromCharCode(b);
    if (table.containsKey(w + c)) {
      w += c;
    } else {
      put(table[w]!, len);
      table[w + c] = next++;
      // The decoder is one entry behind; widen like the decoder will.
      final limit = next + early - 1;
      if (limit >= 2048) {
        len = 12;
      } else if (limit >= 1024) {
        len = 11;
      } else if (limit >= 512) {
        len = 10;
      }
      if (next >= 4094) {
        put(256, len);
        reset();
        next = 258;
        len = 9;
      }
      w = c;
    }
  }
  if (w.isNotEmpty) put(table[w]!, len);
  put(257, len);
  if (bitCnt > 0) out.add((bitBuf << (8 - bitCnt)) & 0xFF);
  return Uint8List.fromList(out);
}
