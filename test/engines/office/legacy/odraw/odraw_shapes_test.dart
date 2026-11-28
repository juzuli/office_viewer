import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_properties.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_records.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_shape_types.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_shapes.dart';

import '../ppt/ppt_writer.dart';

OdDrawing _parse(
  List<ShapeSpec> shapes, {
  OdLimits limits = const OdLimits(),
  List<Prop>? background,
}) {
  final dg = ppDrawing(shapes, background: background);
  final pp = OdRecords.at(dg, 0, dg.length)!;
  return OdDrawingParser(limits: limits).parse(pp.child(0xF002)!);
}

void main() {
  group('shape type table', () {
    test('maps the common shape types to preset names', () {
      expect(odShapeTypePreset(1), 'rect');
      expect(odShapeTypePreset(2), 'roundRect');
      expect(odShapeTypePreset(3), 'ellipse');
      expect(odShapeTypePreset(4), 'diamond');
      expect(odShapeTypePreset(5), 'triangle');
      expect(odShapeTypePreset(6), 'rtTriangle');
      expect(odShapeTypePreset(13), 'rightArrow');
      expect(odShapeTypePreset(20), 'line');
      expect(odShapeTypePreset(32), 'straightConnector1');
      expect(odShapeTypePreset(66), 'leftArrow');
      expect(odShapeTypePreset(67), 'downArrow');
      expect(odShapeTypePreset(68), 'upArrow');
      expect(odShapeTypePreset(96), 'smileyFace');
      expect(odShapeTypePreset(109), 'flowChartProcess');
      expect(odShapeTypePreset(202), 'rect');
    });

    test('freeform, WordArt and unknown types have no preset', () {
      expect(odShapeTypePreset(0), isNull);
      expect(odShapeTypePreset(136), isNull);
      expect(odShapeTypePreset(9999), isNull);
    });

    test('line family', () {
      expect(odShapeIsLine(20), isTrue);
      expect(odShapeIsLine(34), isTrue);
      expect(odShapeIsLine(1), isFalse);
    });
  });

  group('OdDrawingParser', () {
    test('reads shapes with type, flags, spid and client anchor', () {
      final d = _parse([
        ShapeSpec(
          type: 3,
          anchor: (100, 200, 1100, 1200),
          spid: 77,
          flags: spFlipH,
        ),
        ShapeSpec(type: 5, anchor: (0, 0, 10, 20), flags: spFlipV),
      ]);
      final shapes = d.root.children;
      expect(shapes, hasLength(2));
      expect(shapes[0].shapeType, 3);
      expect(shapes[0].spid, 77);
      expect(shapes[0].presetGeometry, 'ellipse');
      expect(shapes[0].isFlipH, isTrue);
      expect(shapes[0].isFlipV, isFalse);
      expect(shapes[0].hasAnchor, isTrue);
      expect(
        OdRect.fromPptClientAnchor(shapes[0].clientAnchor!),
        const OdRect(100, 200, 1100, 1200),
      );
      expect(shapes[1].isFlipV, isTrue);
      expect(d.shapeCount, greaterThanOrEqualTo(2));
      expect(d.drawingId, 1);
    });

    test('groups: own anchor, child space, members with child anchors', () {
      final d = _parse([
        ShapeSpec(
          anchor: (800, 800, 1600, 1600),
          groupSpace: (0, 0, 400, 400),
          children: [
            ShapeSpec(type: 1, childAnchor: (0, 0, 200, 200)),
            ShapeSpec(type: 3, childAnchor: (200, 200, 400, 400)),
            ShapeSpec(
              groupSpace: (0, 0, 50, 50),
              childAnchor: (0, 200, 200, 400),
              children: [ShapeSpec(type: 4, childAnchor: (0, 0, 25, 25))],
            ),
          ],
        ),
      ]);
      final g = d.root.children.single;
      expect(g.isGroup, isTrue);
      expect(g.groupRect, const OdRect(0, 0, 400, 400));
      expect(
        OdRect.fromPptClientAnchor(g.clientAnchor!),
        const OdRect(800, 800, 1600, 1600),
      );
      expect(g.children.map((c) => c.shapeType), [1, 3, 0]);
      expect(g.children[0].childAnchor, const OdRect(0, 0, 200, 200));
      expect(g.children[0].isChild, isTrue);
      final inner = g.children[2];
      expect(inner.isGroup, isTrue);
      expect(inner.groupRect, const OdRect(0, 0, 50, 50));
      expect(inner.children.single.shapeType, 4);
      expect(g.descendants.length, 4);
    });

    test('properties: rotation, fill, line, picture, hidden', () {
      final d = _parse([
        ShapeSpec(
          type: 1,
          anchor: (0, 0, 100, 100),
          props: [
            Prop(0x0004, fixed(45)),
            Prop(0x0181, rgb(255, 0, 0)),
            const Prop(0x01BF, 0x00100010),
            Prop(0x01C0, rgb(0, 0, 255)),
            const Prop(0x01CB, 25400),
            const Prop(0x01CE, 1),
            const Prop(0x01FF, 0x00080008),
            const Prop(0x03BF, 0x00020002),
          ],
        ),
        ShapeSpec.picture((0, 0, 10, 10), 3),
      ]);
      final a = d.root.children[0];
      expect(a.props.rotationDeg, closeTo(45, 1e-9));
      expect(a.props.filled, isTrue);
      expect(a.props.color(OdProp.fillColor)!.rgb!.toARGB32(), 0xFFFF0000);
      expect(a.props.lined, isTrue);
      expect(a.props.color(OdProp.lineColor)!.rgb!.toARGB32(), 0xFF0000FF);
      expect(a.props.lineWidthEmu, 25400);
      expect(a.props.lineDash, 1);
      expect(a.isHidden, isTrue);
      final p = d.root.children[1];
      expect(p.shapeType, 75);
      expect(p.props.blipIndex, 3);
      expect(p.isHidden, isFalse);
    });

    test('a background shape is reported separately', () {
      final d = _parse(
        [ShapeSpec(type: 1, anchor: (0, 0, 1, 1))],
        background: [Prop(0x0181, schemeColor(0))],
      );
      expect(d.background, isNotNull);
      expect(d.background!.isBackground, isTrue);
      expect(d.background!.props.color(OdProp.fillColor)!.isScheme, isTrue);
      expect(d.root.children, hasLength(1));
    });

    test('too many shapes is a ResourceLimitError (maxSlideShapes)', () {
      final shapes = [
        for (var i = 0; i < 20; i++) ShapeSpec(type: 1, anchor: (0, 0, 1, 1)),
      ];
      expect(
        () => _parse(shapes, limits: const OdLimits(maxShapes: 10)),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxSlideShapes',
          ),
        ),
      );
    });

    test(
      'groups nested too deep is a ResourceLimitError (maxGroupNesting)',
      () {
        ShapeSpec nest(int depth) => depth == 0
            ? ShapeSpec(type: 1, childAnchor: (0, 0, 1, 1))
            : ShapeSpec(
                groupSpace: (0, 0, 10, 10),
                childAnchor: (0, 0, 10, 10),
                children: [nest(depth - 1)],
              );
        expect(
          () => _parse([nest(12)], limits: const OdLimits(maxNesting: 5)),
          throwsA(
            isA<ResourceLimitError>().having(
              (e) => e.limit,
              'limit',
              'maxGroupNesting',
            ),
          ),
        );
        expect(
          _parse([nest(4)], limits: const OdLimits(maxNesting: 5)).root,
          isNotNull,
        );
      },
    );

    test('a container without an FSP is skipped', () {
      final dg = cont(0xF002, [
        cont(0xF003, [
          cont(0xF004, [fsp(0, 1, spGroup | spPatriarch)]),
          cont(0xF004, [
            fopt([const Prop(0x0181, 0)]),
          ]),
          cont(0xF004, [fsp(1, 5, spHaveSpt)]),
        ]),
      ]);
      final d = OdDrawingParser().parse(OdRecords.at(dg, 0, dg.length)!);
      expect(d.root.children.map((s) => s.spid), [5]);
    });
  });

  group('OdRect', () {
    test('PPT client anchor: small (i16 top,left,right,bottom) and large', () {
      final small = Uint8List.fromList([
        ...i16(10),
        ...i16(20),
        ...i16(30),
        ...i16(40),
      ]);
      expect(OdRect.fromPptClientAnchor(small), const OdRect(20, 10, 30, 40));
      final big = Uint8List.fromList([
        ...i32(1),
        ...i32(2),
        ...i32(3),
        ...i32(4),
      ]);
      expect(OdRect.fromPptClientAnchor(big), const OdRect(2, 1, 3, 4));
      expect(OdRect.fromPptClientAnchor(Uint8List.fromList([1, 2, 3])), isNull);
      expect(OdRect.fromLtrb32(Uint8List.fromList([1, 2])), isNull);
    });

    test('negative i16 coordinates', () {
      final small = Uint8List.fromList([
        ...i16(-5),
        ...i16(-6),
        ...i16(7),
        ...i16(8),
      ]);
      expect(OdRect.fromPptClientAnchor(small), const OdRect(-6, -5, 7, 8));
    });
  });
}
