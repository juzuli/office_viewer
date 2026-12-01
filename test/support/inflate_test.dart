import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' as ref;
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/support/inflate.dart';

/// Bytes that compress somewhat: words from a small vocabulary plus noise.
Uint8List _sample(int n, int seed) {
  final r = Random(seed);
  const words = ['alpha ', 'beta ', 'gamma ', 'delta ', '\n', 'office ', 'ü€'];
  final out = BytesBuilder();
  while (out.length < n) {
    if (r.nextInt(10) == 0) {
      out.addByte(r.nextInt(256));
    } else {
      out.add(
        words[r.nextInt(words.length)].codeUnits.map((c) => c & 0xFF).toList(),
      );
    }
  }
  return Uint8List.sublistView(out.takeBytes(), 0, n);
}

/// LSB-first bit writer for hand-built deflate streams.
class _BitWriter {
  final _out = <int>[];
  int _buf = 0;
  int _n = 0;

  void bits(int v, int n) {
    for (var i = 0; i < n; i++) {
      _buf |= ((v >> i) & 1) << _n;
      if (++_n == 8) {
        _out.add(_buf);
        _buf = 0;
        _n = 0;
      }
    }
  }

  /// A Huffman code is written most significant bit first.
  void code(int v, int n) {
    for (var i = n - 1; i >= 0; i--) {
      bits((v >> i) & 1, 1);
    }
  }

  void align() {
    if (_n > 0) {
      _out.add(_buf);
      _buf = 0;
      _n = 0;
    }
  }

  void bytes(List<int> b) {
    align();
    _out.addAll(b);
  }

  Uint8List done() {
    align();
    return Uint8List.fromList(_out);
  }
}

void main() {
  group('round trips against an independent compressor', () {
    for (final level in [0, 1, 6, 9]) {
      for (final size in [0, 1, 100, 70000, 300000]) {
        test('raw deflate, level $level, $size bytes', () {
          final data = _sample(size, size + level);
          final packed = Uint8List.fromList(
            ref.Deflate(data, level: level).getBytes(),
          );
          expect(inflateRaw(packed, maxBytes: size + 1), data);
        });
      }
    }

    test('zlib', () {
      final data = _sample(50000, 7);
      final packed = Uint8List.fromList(
        const ref.ZLibEncoder().encodeBytes(data),
      );
      expect(
        zlibDecode(packed, maxBytes: 1 << 20, sizeHint: data.length),
        data,
      );
    });

    test('gzip, with a file name in the header', () {
      final data = _sample(20000, 8);
      // Header with FNAME, then raw deflate, CRC-32 and size.
      final body = ref.Deflate(data).getBytes();
      final crc = ref.getCrc32(data);
      int le(int v, int i) => (v >> (8 * i)) & 0xFF;
      final packed = Uint8List.fromList([
        0x1F, 0x8B, 8, 0x08, 0, 0, 0, 0, 0, 3, //
        ...'a.emf'.codeUnits, 0,
        ...body,
        for (var i = 0; i < 4; i++) le(crc, i),
        for (var i = 0; i < 4; i++) le(data.length, i),
      ]);
      expect(isGzip(packed), isTrue);
      expect(gunzip(packed, maxBytes: 1 << 20), data);
      // And what a real encoder writes.
      final std = Uint8List.fromList(const ref.GZipEncoder().encodeBytes(data));
      expect(gunzip(std, maxBytes: 1 << 20), data);
    });
  });

  test('a stored block after a Huffman block is read from the right byte', () {
    // Non-final fixed-Huffman block: "AB" then end of block; then a final
    // stored block "xyz". The end-of-block code leaves buffered bits that
    // must be given back before the stored block's byte-aligned header.
    final w = _BitWriter()
      ..bits(0, 1) // BFINAL
      ..bits(1, 2); // fixed Huffman
    for (final c in 'AB'.codeUnits) {
      w.code(0x30 + c, 8); // literals 0-143: 8-bit codes from 0x30
    }
    w
      ..code(0, 7) // end of block (256)
      ..bits(1, 1) // BFINAL
      ..bits(0, 2) // stored
      ..bytes([3, 0, 0xFC, 0xFF, 0x78, 0x79, 0x7A]);
    expect(String.fromCharCodes(inflateRaw(w.done(), maxBytes: 100)), 'ABxyz');
  });

  group('strict decoding rejects damage', () {
    final data = _sample(40000, 3);
    final packed = Uint8List.fromList(ref.Deflate(data).getBytes());

    test('truncated', () {
      final cut = Uint8List.sublistView(packed, 0, packed.length ~/ 2);
      expect(
        () => inflateRaw(cut, maxBytes: 1 << 20),
        throwsA(isA<InflateFormatException>()),
      );
    });

    test('invalid block type', () {
      expect(
        () => inflateRaw(Uint8List.fromList([0x07, 0, 0]), maxBytes: 10),
        throwsA(isA<InflateFormatException>()),
      );
    });

    test('stored block whose length check does not match', () {
      final bad = Uint8List.fromList([0x01, 3, 0, 0, 0, 1, 2, 3]);
      expect(
        () => inflateRaw(bad, maxBytes: 10),
        throwsA(isA<InflateFormatException>()),
      );
      // Lenient decoding (PDF) accepts it.
      expect(inflateRaw(bad, maxBytes: 10, strict: false), [1, 2, 3]);
    });

    test('not a zlib stream', () {
      expect(
        () => zlibDecode(packed, maxBytes: 1 << 20),
        throwsA(isA<InflateFormatException>()),
      );
    });

    test('not gzip', () {
      expect(
        () => gunzip(packed, maxBytes: 1 << 20),
        throwsA(isA<InflateFormatException>()),
      );
    });

    test('random garbage never escapes as anything but the two exceptions', () {
      final r = Random(42);
      for (var i = 0; i < 300; i++) {
        final junk = Uint8List.fromList(
          List.generate(r.nextInt(200), (_) => r.nextInt(256)),
        );
        try {
          inflateRaw(junk, maxBytes: 1 << 16);
        } on InflateFormatException {
          // expected
        } on InflateLimitException {
          // expected
        }
        // Lenient mode never throws a format error.
        try {
          inflateRaw(junk, maxBytes: 1 << 16, strict: false);
        } on InflateLimitException {
          // expected
        }
      }
    });
  });

  group('the output cap', () {
    test('a bomb stops at the cap', () {
      final zeros = Uint8List(4 << 20);
      final packed = Uint8List.fromList(ref.Deflate(zeros).getBytes());
      expect(packed.length, lessThan(10000));
      expect(
        () => inflateRaw(packed, maxBytes: 1 << 20),
        throwsA(isA<InflateLimitException>()),
      );
      expect(
        () => inflateRaw(packed, maxBytes: 1 << 20, strict: false),
        throwsA(isA<InflateLimitException>()),
      );
    });

    test('exactly the cap is allowed', () {
      final data = _sample(1000, 1);
      final packed = Uint8List.fromList(ref.Deflate(data).getBytes());
      expect(inflateRaw(packed, maxBytes: 1000, sizeHint: 1000), data);
      expect(
        () => inflateRaw(packed, maxBytes: 999),
        throwsA(isA<InflateLimitException>()),
      );
    });
  });

  group('crc32', () {
    test('the standard check value', () {
      expect(crc32(Uint8List.fromList('123456789'.codeUnits)), 0xCBF43926);
      expect(crc32(Uint8List(0)), 0);
    });

    test('matches an independent implementation, also on a range', () {
      final data = _sample(100000, 5);
      expect(crc32(data), ref.getCrc32(data));
      expect(
        crc32(data, 10, 5000),
        ref.getCrc32(Uint8List.sublistView(data, 10, 5000)),
      );
    });
  });
}
