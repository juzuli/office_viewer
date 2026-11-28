import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_records.dart';

import '../ppt/ppt_writer.dart';

void main() {
  group('OdRecords', () {
    test('parses the header: version, instance, type, length', () {
      final bytes = rec(0x2, 0x123, 0xF00A, [1, 2, 3, 4]);
      final r = OdRecords.at(bytes, 0, bytes.length)!;
      expect(r.ver, 2);
      expect(r.inst, 0x123);
      expect(r.type, 0xF00A);
      expect(r.length, 4);
      expect(r.isContainer, isFalse);
      expect(r.dataStart, 8);
      expect(r.end, 12);
      expect(r.data, [1, 2, 3, 4]);
      expect(r.truncated, isFalse);
    });

    test('walks siblings and containers', () {
      final bytes = cat([
        cont(0xF004, [
          rec(2, 0, 0xF00A, u32(5)),
          cont(0xF003, [
            rec(0, 0, 0xF010, [9, 9]),
          ]),
        ]),
        rec(0, 0, 0x0FA8, [65, 66]),
      ]);
      final top = OdRecords.read(bytes, 0, bytes.length);
      expect(top.map((r) => r.type), [0xF004, 0x0FA8]);
      expect(top[0].isContainer, isTrue);
      final kids = top[0].children;
      expect(kids.map((r) => r.type), [0xF00A, 0xF003]);
      expect(kids[1].children.single.type, 0xF010);
      expect(top[0].child(0xF003), isNotNull);
      expect(top[0].child(0xBEEF), isNull);
      expect(OdRecords.find(top, 0xF010)!.data, [9, 9]);
      expect(OdRecords.find(top, 0xBEEF), isNull);
      expect(top[1].children, isEmpty, reason: 'an atom has no children');
    });

    test('a length past the parent is clamped and flagged', () {
      final bytes = Uint8List.fromList([
        ...u16(0),
        ...u16(0xF00A),
        ...u32(1000),
        1,
        2,
        3,
      ]);
      final r = OdRecords.at(bytes, 0, bytes.length)!;
      expect(r.truncated, isTrue);
      expect(r.length, 3);
      expect(r.data, [1, 2, 3]);
    });

    test('no room for a header ends the walk', () {
      final bytes = cat([
        rec(0, 0, 0x0FA8, [1]),
        [1, 2, 3],
      ]);
      expect(OdRecords.read(bytes, 0, bytes.length), hasLength(1));
      expect(OdRecords.at(bytes, 0, 4), isNull);
      expect(OdRecords.at(bytes, -1, 10), isNull);
      expect(OdRecords.at(bytes, 0, bytes.length + 5), isNull);
    });

    test('a zero length record does not loop', () {
      final bytes = cat([for (var i = 0; i < 50; i++) rec(0, 0, 0x0FA8, [])]);
      expect(OdRecords.read(bytes, 0, bytes.length), hasLength(50));
    });
  });

  group('OdLimits', () {
    test('typed errors name the limit', () {
      const l = OdLimits(maxShapes: 3, maxNesting: 2);
      expect(l.shapes(4).limit, 'maxSlideShapes');
      expect(l.nesting(3).limit, 'maxGroupNesting');
    });
  });
}
