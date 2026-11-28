import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_properties.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_records.dart';

import '../ppt/ppt_writer.dart';

OdProperties _props(List<Prop> props, {List<List<Prop>> more = const []}) {
  final p = OdProperties();
  for (final list in [props, ...more]) {
    final bytes = fopt(list);
    p.addFrom(OdRecords.at(bytes, 0, bytes.length)!);
  }
  return p;
}

void main() {
  group('OdProperties', () {
    test('simple values, defaults and presence', () {
      final p = _props([
        const Prop(0x0181, 0x00FF0000),
        const Prop(0x01CB, 12700),
      ]);
      expect(p.has(OdProp.fillColor), isTrue);
      expect(p.has(OdProp.lineColor), isFalse);
      expect(p.raw(OdProp.lineWidth), 12700);
      expect(p.lineWidthEmu, 12700);
      expect(OdProperties().lineWidthEmu, 9525, reason: 'default 0.75 pt');
      expect(p.intOr(0x9999, 5), 5);
      expect(OdProperties().isEmpty, isTrue);
    });

    test('later tables override earlier ones', () {
      final p = _props(
        [const Prop(0x0181, 1), const Prop(0x01CB, 100)],
        more: [
          [const Prop(0x0181, 2)],
        ],
      );
      expect(p.raw(OdProp.fillColor), 2);
      expect(p.raw(OdProp.lineWidth), 100);
    });

    test('fixed point values, rotation and crop', () {
      final p = _props([
        Prop(0x0004, fixed(-90)),
        Prop(0x0100, fixed(0.25)),
        Prop(0x0103, fixed(0.5)),
      ]);
      expect(p.rotationDeg, closeTo(-90, 1e-9));
      expect(p.crop, [0, 0.25, 0.5, 0]);
      expect(OdProperties().crop, isNull);
      expect(OdProperties().rotationDeg, 0);
    });

    test('boolean groups: the use bit decides', () {
      final p = _props([
        const Prop(0x01BF, 0x00110011), // fFilled use+value, fNoFillHitTest
        const Prop(0x01FF, 0x00080000), // fLine used but false
        const Prop(0x03BF, 0x00000002), // fHidden value set, use bit not set
      ]);
      expect(p.filled, isTrue);
      expect(p.lined, isFalse);
      expect(p.flag(OdProp.groupBools, 0x02), isNull);
      expect(OdProperties().filled, isNull);
    });

    test('colours: rgb, scheme index, system index', () {
      final rgbColor = OdColorRef(rgb(10, 20, 30));
      expect(rgbColor.rgb!.toARGB32(), 0xFF0A141E);
      expect(rgbColor.isScheme, isFalse);
      final scheme = OdColorRef(schemeColor(5));
      expect(scheme.isScheme, isTrue);
      expect(scheme.red, 5);
      expect(scheme.rgb, isNull);
      const sys = OdColorRef(0x10000008);
      expect(sys.isSystem, isTrue);
      expect(sys.rgb, isNull);
      const pal = OdColorRef(0x01000003);
      expect(pal.isPalette, isTrue);
    });

    test('picture index, adjust values, text insets and anchor', () {
      final p = _props([
        const Prop(0x0104, 4, blip: true),
        const Prop(0x0147, 5400),
        const Prop(0x0149, 100),
        const Prop(0x0081, 0),
        const Prop(0x0087, 1),
      ]);
      expect(p.blipIndex, 4);
      expect(p.adjustValues, {1: 5400, 3: 100});
      expect(p.textLeftEmu, 0);
      expect(p.textTopEmu, 45720);
      expect(p.anchorText, 1);
      expect(OdProperties().blipIndex, isNull);
    });

    test('complex properties: geometry text and gradient stops', () {
      final shade = Uint8List.fromList([
        ...u16(2), ...u16(2), ...u16(8), // n, alloc, cbElem
        ...u32(rgb(255, 0, 0)), ...i32(0),
        ...u32(rgb(0, 0, 255)), ...i32(65536),
      ]);
      final p = _props([
        Prop(0x00C0, 0, complex: utf16('Hi\u0000')),
        Prop(0x0197, 0, complex: shade),
        const Prop(0x0180, 7),
      ]);
      expect(p.geometryText, 'Hi');
      final stops = p.shadeColors!;
      expect(stops, hasLength(2));
      expect(stops[0].$1, 0);
      expect(stops[1].$1, 1);
      expect(stops[1].$2.rgb!.toARGB32(), 0xFF0000FF);
      expect(p.fillType, 7);
    });

    test('opacity is 16.16 and clamped', () {
      final p = _props([Prop(0x0182, fixed(0.5)), Prop(0x01C1, fixed(3))]);
      expect(p.opacity(OdProp.fillOpacity), closeTo(0.5, 1e-9));
      expect(p.opacity(OdProp.lineOpacity), 1);
      expect(p.opacity(OdProp.fillBackOpacity), 1);
    });

    test('a damaged property count does not read past the record', () {
      final bytes = Uint8List.fromList([
        ...u16(3 | (500 << 4)), // inst: 500 properties
        ...u16(0xF00B),
        ...u32(12),
        ...u16(0x0181), ...u32(7),
        ...u16(0x01CB), ...u32(9),
      ]);
      final p = OdProperties()..addFrom(OdRecords.at(bytes, 0, bytes.length)!);
      expect(p.raw(OdProp.fillColor), 7);
      expect(p.raw(OdProp.lineWidth), 9);
    });

    test('a complex length past the record is ignored', () {
      final bytes = Uint8List.fromList([
        ...u16(3 | (1 << 4)),
        ...u16(0xF00B),
        ...u32(6 + 2),
        ...u16(0x8000 | 0x00C0),
        ...u32(500),
        1,
        2,
      ]);
      final p = OdProperties()..addFrom(OdRecords.at(bytes, 0, bytes.length)!);
      expect(p.geometryText, isNull);
    });
  });
}
