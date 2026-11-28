import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/odf/odf_package.dart';
import 'package:office_viewer/src/engines/office/odf/odp_to_ir.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/shapes.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';

import '../helpers/odf_writer.dart';
import '../helpers/png.dart';

PptxDocument _convert(Uint8List bytes) {
  final zip = ZipIndex.parse(bytes);
  return OdpConverter(OdfPackage.open(zip, limits: zip.limits)).convert();
}

Uint8List _odp(
  String shapes, {
  String styles = '',
  String common = '',
  Map<String, Uint8List> files = const {},
}) => odfPackage(
  odpMime,
  content: contentXml(
    '<office:presentation><draw:page draw:name="p" draw:master-page-name="Default">$shapes</draw:page></office:presentation>',
    automatic: styles,
  ),
  styles: stylesXml(
    automatic: pageLayout(
      'pm1',
      width: '28cm',
      height: '15.75cm',
      margin: '0cm',
    ),
    common: common,
    master: '<style:master-page style:name="Default" style:page-layout-name="pm1"/>',
  ),
  files: files,
);

String _gfx(String name, String props) =>
    '<style:style style:name="$name" style:family="graphic">'
    '<style:graphic-properties $props/></style:style>';

PptxShape _only(PptxDocument d) => d.slides.single.shapes.single as PptxShape;

const _rect =
    '<draw:rect svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm" draw:style-name="G"/>';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('fills', () {
    test('a linear gradient maps start / end colour and angle', () {
      final d = _convert(
        _odp(
          _rect,
          styles: _gfx(
            'G',
            'draw:fill="gradient" draw:fill-gradient-name="Grad"',
          ),
          common:
              '<draw:gradient draw:name="Grad" draw:style="linear" draw:start-color="#ff0000" '
              'draw:end-color="#0000ff" draw:angle="900" draw:border="0%"/>',
        ),
      );
      final g = _only(d).fill as GradientShapeFill;
      expect(g.stops.first.color, const Color(0xFFFF0000));
      expect(g.stops.last.color, const Color(0xFF0000FF));
      // ODF 90 degrees counter-clockwise: left to right = DrawingML 0.
      expect(g.angleDeg, 0);
      expect(g.path, isNull);
    });

    test('radial gradients put the end colour in the middle', () {
      final d = _convert(
        _odp(
          _rect,
          styles: _gfx(
            'G',
            'draw:fill="gradient" draw:fill-gradient-name="Rad"',
          ),
          common:
              '<draw:gradient draw:name="Rad" draw:style="radial" draw:start-color="#ffffff" '
              'draw:end-color="#000000" draw:cx="30%" draw:cy="40%"/>',
        ),
      );
      final g = _only(d).fill as GradientShapeFill;
      expect(g.path, 'circle');
      expect(g.stops.first.color, const Color(0xFF000000));
      expect(g.stops.last.color, const Color(0xFFFFFFFF));
      expect(g.focus!.l, closeTo(0.3, 1e-9));
      expect(g.focus!.t, closeTo(0.4, 1e-9));
    });

    test('hatches become patterns; bitmaps become picture fills', () {
      final hatch = _convert(
        _odp(
          _rect,
          styles: _gfx('G', 'draw:fill="hatch" draw:fill-hatch-name="H"'),
          common:
              '<draw:hatch draw:name="H" draw:style="single" draw:color="#112233" '
              'draw:distance="0.1cm" draw:rotation="450"/>',
        ),
      );
      final p = _only(hatch).fill as PatternShapeFill;
      expect(p.preset, 'ltUpDiag');
      expect(p.foreground, const Color(0xFF112233));

      final bmp = _convert(
        _odp(
          _rect,
          styles: _gfx(
            'G',
            'draw:fill="bitmap" draw:fill-image-name="Img" style:repeat="repeat"',
          ),
          common:
              '<draw:fill-image draw:name="Img" xlink:href="Pictures/t.png"/>',
          files: {'Pictures/t.png': solidPng(1, 2, 3, w: 4, h: 4)},
        ),
      );
      final pic = _only(bmp).fill as PictureShapeFill;
      expect(pic.imagePartPath, 'Pictures/t.png');
      expect(pic.tile, isNotNull);
    });
  });

  test('a gradient page background reaches the slide', () {
    final bytes = odfPackage(
      odpMime,
      content: contentXml(
        '<office:presentation><draw:page draw:name="p" draw:style-name="dp1" '
        'draw:master-page-name="Default"/></office:presentation>',
        automatic:
            '<style:style style:name="dp1" style:family="drawing-page">'
            '<style:drawing-page-properties draw:fill="gradient" draw:fill-gradient-name="Bg"/>'
            '</style:style>',
      ),
      styles: stylesXml(
        automatic: pageLayout(
          'pm1',
          width: '28cm',
          height: '15.75cm',
          margin: '0cm',
        ),
        common:
            '<draw:gradient draw:name="Bg" draw:style="linear" draw:start-color="#102030" '
            'draw:end-color="#a0b0c0" draw:angle="0"/>',
        master: '<style:master-page style:name="Default" style:page-layout-name="pm1"/>',
      ),
    );
    final bg = _convert(bytes).slides.single.backgroundFill;
    expect(bg, isA<GradientShapeFill>());
    expect((bg! as GradientShapeFill).angleDeg, 90);
  });

  group('geometry', () {
    test('an enhanced path with modifiers and equations becomes a path', () {
      final d = _convert(
        _odp(
          '<draw:custom-shape svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="2cm">'
          '<draw:enhanced-geometry draw:type="non-primitive" svg:viewBox="0 0 100 100" '
          'draw:modifiers="25" '
          'draw:enhanced-path="M 0 0 L ?f0 0 100 100 0 100 Z N">'
          '<draw:equation draw:name="f0" draw:formula="100-\$0"/>'
          '</draw:enhanced-geometry></draw:custom-shape>',
        ),
      );
      final s = _only(d);
      expect(s.customGeometry, isNotNull);
      final path = s.customGeometry!.paths.single;
      expect(path.width, 100);
      // M 0 0, L 75 0, L 100 100, L 0 100, close
      expect(path.path.coords.sublist(0, 4), [0, 0, 75, 0]);
      expect(path.path.verbs.last, PathVerb.close);
    });

    test('a path with arcs falls back to a rectangle with a warning', () {
      final d = _convert(
        _odp(
          '<draw:custom-shape svg:width="4cm" svg:height="2cm">'
          '<draw:enhanced-geometry draw:type="non-primitive" svg:viewBox="0 0 100 100" '
          'draw:enhanced-path="M 0 0 A 0 0 100 100 0 0 100 100 Z N"/></draw:custom-shape>',
        ),
      );
      final s = _only(d);
      expect(s.customGeometry, isNull);
      expect(s.presetGeometry, 'rect');
    });

    test('polygons and svg paths are drawn as custom geometry', () {
      final d = _convert(
        _odp(
          '<draw:polygon svg:x="0cm" svg:y="0cm" svg:width="2cm" svg:height="2cm" '
          'svg:viewBox="0 0 10 10" draw:points="0,0 10,0 10,10"/>'
          '<draw:path svg:x="3cm" svg:y="0cm" svg:width="2cm" svg:height="2cm" '
          'svg:viewBox="0 0 10 10" svg:d="M 0 0 L 10 0 H 10 V 10 C 5 10 0 5 0 0 Z"/>',
        ),
      );
      final shapes = d.slides.single.shapes.cast<PptxShape>();
      expect(shapes, hasLength(2));
      expect(shapes[0].customGeometry!.paths.single.path.verbs, [
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.lineTo,
        PathVerb.close,
      ]);
      expect(
        shapes[1].customGeometry!.paths.single.path.verbs,
        contains(PathVerb.cubicTo),
      );
      expect(d.warnings.join(), isNot(contains('Freeform')));
    });

    test('translate then rotate and plain translate place the box', () {
      // Plain translate: the box sits at the translation.
      var d = _convert(
        _odp(
          '<draw:custom-shape svg:width="2cm" svg:height="1cm" draw:transform="translate (5cm 4cm)">'
          '<draw:enhanced-geometry draw:type="rectangle"/></draw:custom-shape>',
        ),
      );
      var t = _only(d).transform;
      expect(t.x, closeTo(5 * 28.3465, 0.1));
      expect(t.y, closeTo(4 * 28.3465, 0.1));
      expect(t.rotationDeg, closeTo(0, 1e-9));

      // translate (5cm 4cm) rotate(90deg ccw): turned about the box origin
      // after moving, so the centre is origin + R*(w/2, h/2).
      d = _convert(
        _odp(
          '<draw:custom-shape svg:width="2cm" svg:height="1cm" '
          'draw:transform="translate (5cm 4cm) rotate (1.5707963267949)">'
          '<draw:enhanced-geometry draw:type="rectangle"/></draw:custom-shape>',
        ),
      );
      t = _only(d).transform;
      expect(t.rotationDeg, closeTo(-90, 0.01));
      final cx = t.x + t.width / 2, cy = t.y + t.height / 2;
      // CCW 90 degrees turns the centre offset (1cm, 0.5cm) to (0.5cm, -1cm).
      expect(cx, closeTo((5 + 0.5) * 28.3465, 0.2));
      expect(cy, closeTo((4 - 1) * 28.3465, 0.2));
    });
  });

  test('master page shapes are painted under the slide', () async {
    final bytes = odfPackage(
      odpMime,
      content: contentXml(
        '<office:presentation><draw:page draw:name="p" draw:master-page-name="Default"/></office:presentation>',
      ),
      styles: stylesXml(
        automatic: pageLayout(
          'pm1',
          width: '28cm',
          height: '15.75cm',
          margin: '0cm',
        ),
        master:
            '<style:master-page style:name="Default" style:page-layout-name="pm1">'
            '<draw:rect svg:x="0cm" svg:y="14cm" svg:width="28cm" svg:height="1.75cm"/>'
            '</style:master-page>',
      ),
    );
    final d = _convert(bytes);
    expect(d.slides.single.shapes, hasLength(1));
  });
}
