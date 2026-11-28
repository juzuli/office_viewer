// These tests also run under JavaScript:
//   flutter test --platform chrome test/platform/web_safe_int_test.dart

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/container/zip_index.dart';
import 'package:office_viewer/src/support/web_safe_int.dart';

ByteData _bytes(List<int> b) => ByteData.sublistView(Uint8List.fromList(b));

/// A stored one-entry ZIP64 archive: every size and offset of the central
/// directory comes from the zip64 extra field, and the end of central
/// directory record carries the 0xFFFF / 0xFFFFFFFF markers.
Uint8List _zip64(String name, List<int> content) {
  final out = BytesBuilder();
  void u16(int v) => out.add([v & 0xFF, (v >> 8) & 0xFF]);
  void u32(int v) =>
      out.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
  void u64(int v) {
    u32(v % 0x100000000);
    u32(v ~/ 0x100000000);
  }

  final nameBytes = utf8.encode(name);
  final crc = _crc32(content);
  // Local header (plain sizes: only the central directory is zip64).
  u32(0x04034b50);
  u16(45);
  u16(0);
  u16(0); // stored
  u16(0);
  u16(0);
  u32(crc);
  u32(content.length);
  u32(content.length);
  u16(nameBytes.length);
  u16(0);
  out.add(nameBytes);
  out.add(content);
  final cdOffset = out.length;

  u32(0x02014b50);
  u16(45);
  u16(45);
  u16(0);
  u16(0); // stored
  u16(0);
  u16(0);
  u32(crc);
  u32(0xFFFFFFFF); // csize
  u32(0xFFFFFFFF); // usize
  u16(nameBytes.length);
  u16(4 + 24); // extra
  u16(0);
  u16(0);
  u16(0);
  u32(0);
  u32(0xFFFFFFFF); // local header offset
  out.add(nameBytes);
  u16(0x0001);
  u16(24);
  u64(content.length); // usize
  u64(content.length); // csize
  u64(0); // local header offset
  final cdSize = out.length - cdOffset;

  final z64Offset = out.length;
  u32(0x06064b50);
  u64(44);
  u16(45);
  u16(45);
  u32(0);
  u32(0);
  u64(1);
  u64(1);
  u64(cdSize);
  u64(cdOffset);
  u32(0x07064b50);
  u32(0);
  u64(z64Offset);
  u32(1);
  u32(0x06054b50);
  u16(0);
  u16(0);
  u16(0xFFFF);
  u16(0xFFFF);
  u32(0xFFFFFFFF);
  u32(0xFFFFFFFF);
  u16(0);
  return out.toBytes();
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

void main() {
  group('readUint64Le', () {
    test('reads small values like getUint64', () {
      expect(readUint64Le(_bytes([1, 0, 0, 0, 0, 0, 0, 0]), 0), 1);
      expect(
        readUint64Le(_bytes([0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0]), 0),
        0xFFFFFFFF,
      );
    });

    test('combines both halves', () {
      // 2^32 + 2
      expect(readUint64Le(_bytes([2, 0, 0, 0, 1, 0, 0, 0]), 0), 4294967298);
      // 2^53 - 1, the largest value JavaScript holds exactly.
      expect(
        readUint64Le(_bytes([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x1F, 0]), 0),
        maxSafeInteger,
      );
    });

    test('honours the offset', () {
      expect(readUint64Le(_bytes([9, 9, 7, 0, 0, 0, 0, 0, 0, 0]), 2), 7);
    });

    test('clamps what JavaScript cannot hold, never negative', () {
      expect(
        readUint64Le(_bytes([0, 0, 0, 0, 0, 0, 0x20, 0]), 0),
        maxSafeInteger,
      );
      expect(
        readUint64Le(
          _bytes([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]),
          0,
        ),
        maxSafeInteger,
      );
      expect(
        readUint64Le(_bytes([0, 0, 0, 0, 0, 0, 0, 0x80]), 0),
        maxSafeInteger,
      );
    });
  });

  group('ZIP64 central directory', () {
    test('is read through the zip64 records', () {
      final zip = ZipIndex.parse(
        _zip64('hello.txt', utf8.encode('hello zip64')),
      );
      expect(zip.names, ['hello.txt']);
      expect(zip.info('hello.txt')!.size, 11);
      expect(utf8.decode(zip.read('hello.txt')!), 'hello zip64');
    });
  });
}
