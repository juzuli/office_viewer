import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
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

const _styles =
    '<style:style style:name="Gfx" style:family="graphic">'
    '<style:graphic-properties draw:fill="solid" draw:fill-color="#ffcc00" '
    'draw:stroke="solid" svg:stroke-color="#112233" svg:stroke-width="0.1cm"/>'
    '<style:text-properties fo:font-size="20pt" fo:font-weight="bold"/>'
    '</style:style>'
    '<style:style style:name="dp1" style:family="drawing-page">'
    '<style:drawing-page-properties draw:fill="solid" draw:fill-color="#003366"/>'
    '</style:style>'
    '<style:style style:name="Center" style:family="paragraph">'
    '<style:paragraph-properties fo:text-align="center"/></style:style>'
    '<style:style style:name="Red" style:family="text">'
    '<style:text-properties fo:color="#ff0000" fo:font-style="italic"/></style:style>';

Uint8List _odp(
  String pages, {
  Map<String, Uint8List> files = const {},
}) => odfPackage(
  odpMime,
  content: contentXml(
    '<office:presentation>$pages</office:presentation>',
    automatic: _styles,
  ),
  styles: stylesXml(
    automatic: pageLayout(
      'pm1',
      width: '28cm',
      height: '15.75cm',
      margin: '0cm',
    ),
    common:
        '<style:style style:name="mdp" style:family="drawing-page">'
        '<style:drawing-page-properties draw:fill="solid" draw:fill-color="#eeeeee"/>'
        '</style:style>',
    master:
        '<style:master-page style:name="Default" style:page-layout-name="pm1" '
        'draw:style-name="mdp">'
        '<draw:frame presentation:class="title" svg:x="1cm" svg:y="1cm" '
        'svg:width="10cm" svg:height="2cm"><draw:text-box><text:p>Master title</text:p>'
        '</draw:text-box></draw:frame>'
        '<draw:rect svg:x="0cm" svg:y="14cm" svg:width="28cm" svg:height="1.75cm" '
        'draw:style-name="Gfx"/></style:master-page>',
  ),
  files: files,
);

PptxShape _shape(PptxShapeNode n) => n as PptxShape;

String _body(PptxShape s) => s.textBody!.paragraphs
    .map((p) => p.runs.map((r) => r.text).join())
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('slides', () {
    test('size, names, backgrounds and master decoration', () {
      final doc = _convert(
        _odp(
          '<draw:page draw:name="Intro" draw:style-name="dp1" '
          'draw:master-page-name="Default"/>'
          '<draw:page draw:name="Plain" draw:master-page-name="Default"/>',
        ),
      );
      expect(doc.slideSize.width, closeTo(793.7, 0.5));
      expect(doc.slideSize.height, closeTo(446.4, 0.5));
      expect(doc.slides.map((s) => s.name), ['Intro', 'Plain']);
      expect(
        (doc.slides[0].backgroundFill as SolidShapeFill).color.toARGB32(),
        0xFF003366,
      );
      // The slide's own style wins; the master's fill is the fallback.
      expect(
        (doc.slides[1].backgroundFill as SolidShapeFill).color.toARGB32(),
        0xFFEEEEEE,
      );
      // Master placeholders are not drawn; its rectangle is.
      expect(doc.slides[0].shapes, hasLength(1));
      final deco = _shape(doc.slides[0].shapes.single);
      expect(deco.presetGeometry, 'rect');
      expect(deco.transform.y, closeTo(396.85, 0.1));
    });

    test('text boxes: runs, alignment, bullets, line breaks', () {
      final doc = _convert(
        _odp(
          '<draw:page draw:name="p" draw:master-page-name="Default">'
          '<draw:frame svg:x="2cm" svg:y="3cm" svg:width="12cm" svg:height="5cm" '
          'draw:style-name="Gfx"><draw:text-box>'
          '<text:p text:style-name="Center">Hello <text:span text:style-name="Red">red</text:span> world</text:p>'
          '<text:list><text:list-item><text:p>bullet one</text:p></text:list-item>'
          '<text:list-item><text:list><text:list-item><text:p>nested</text:p></text:list-item></text:list></text:list-item></text:list>'
          '<text:p>two<text:line-break/>lines</text:p>'
          '</draw:text-box></draw:frame></draw:page>',
        ),
      );
      final s = _shape(doc.slides.single.shapes.last);
      expect(s.transform.x, closeTo(56.69, 0.1));
      expect(s.transform.width, closeTo(340.2, 0.1));
      expect((s.fill as SolidShapeFill).color.toARGB32(), 0xFFFFCC00);
      expect(s.outline!.widthPt, closeTo(2.83, 0.05));
      final p = s.textBody!.paragraphs;
      expect(p[0].style.alignment.name, 'center');
      expect(p[0].runs.map((r) => r.text), ['Hello ', 'red', ' world']);
      expect(p[0].runs[1].style.italic, isTrue);
      expect(p[0].runs[1].style.color.toARGB32(), 0xFFFF0000);
      expect(p[0].runs[0].style.fontSizePt, 20);
      expect(p[0].runs[0].style.bold, isTrue);
      expect(p[1].bullet, '•');
      expect(p[1].level, 0);
      expect(p[2].level, 1);
      expect(p[3].runs.single.text, 'two\nlines');
    });

    test('custom shapes map to presets; unknown ones become rectangles', () {
      final doc = _convert(
        _odp(
          '<draw:page draw:name="p" draw:master-page-name="Default">'
          '<draw:custom-shape svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm" draw:style-name="Gfx">'
          '<text:p>inside</text:p><draw:enhanced-geometry draw:type="ellipse"/></draw:custom-shape>'
          '<draw:custom-shape svg:x="6cm" svg:y="1cm" svg:width="4cm" svg:height="3cm">'
          '<draw:enhanced-geometry draw:type="diamond"/></draw:custom-shape>'
          '<draw:custom-shape svg:x="11cm" svg:y="1cm" svg:width="4cm" svg:height="3cm">'
          '<draw:enhanced-geometry draw:type="mso-spt100"/></draw:custom-shape>'
          '<draw:custom-shape svg:x="16cm" svg:y="1cm" svg:width="4cm" svg:height="3cm">'
          '<draw:enhanced-geometry draw:type="ooxml-roundRect"/></draw:custom-shape>'
          '</draw:page>',
        ),
      );
      final shapes = doc.slides.single.shapes.skip(1).map(_shape).toList();
      expect(shapes.map((s) => s.presetGeometry), [
        'ellipse',
        'diamond',
        'rect',
        'roundRect',
      ]);
      expect(_body(shapes[0]), 'inside');
      expect(doc.warnings.join(), contains('drawn as rectangles'));
    });

    test('rect, ellipse, lines, groups (flattened) and freeforms', () {
      final doc = _convert(
        _odp(
          '<draw:page draw:name="p" draw:master-page-name="Default">'
          '<draw:rect svg:x="1cm" svg:y="1cm" svg:width="2cm" svg:height="1cm" draw:style-name="Gfx"/>'
          '<draw:ellipse svg:x="4cm" svg:y="1cm" svg:width="2cm" svg:height="2cm"/>'
          '<draw:line svg:x1="1cm" svg:y1="5cm" svg:x2="5cm" svg:y2="3cm" draw:style-name="Gfx"/>'
          '<draw:g><draw:rect svg:x="7cm" svg:y="1cm" svg:width="1cm" svg:height="1cm"/>'
          '<draw:g><draw:ellipse svg:x="9cm" svg:y="1cm" svg:width="1cm" svg:height="1cm"/></draw:g></draw:g>'
          '<draw:polygon svg:x="0cm" svg:y="0cm" svg:width="1cm" svg:height="1cm" svg:viewBox="0 0 1 1" draw:points="0,0 1,0 1,1"/>'
          '</draw:page>',
        ),
      );
      final s = doc.slides.single.shapes.skip(1).map(_shape).toList();
      expect(s.map((x) => x.presetGeometry), [
        'rect',
        'ellipse',
        'line',
        'rect',
        'ellipse',
        null, // the polygon: custom geometry now
      ]);
      expect(s[5].customGeometry, isNotNull);
      final line = s[2];
      expect(line.transform.width, closeTo(113.4, 0.1));
      expect(line.transform.flipV, isTrue); // goes up to the right
      expect(line.outline!.fill!.color.toARGB32(), 0xFF112233);
      expect(doc.warnings.join(), isNot(contains('Freeform')));
    });

    test('images come from the package; tables become PptxTable', () {
      final png = solidPng(1, 2, 3, w: 4, h: 4);
      final doc = _convert(
        _odp(
          '<draw:page draw:name="p" draw:master-page-name="Default">'
          '<draw:frame svg:x="1cm" svg:y="1cm" svg:width="4cm" svg:height="3cm">'
          '<draw:image xlink:href="Pictures/a.png"/></draw:frame>'
          '<draw:frame svg:x="1cm" svg:y="6cm" svg:width="8cm" svg:height="3cm">'
          '<draw:image xlink:href="https://example.com/x.png"/></draw:frame>'
          '<draw:frame svg:x="10cm" svg:y="2cm" svg:width="8cm" svg:height="3cm">'
          '<table:table><table:table-column table:number-columns-repeated="2"/>'
          '<table:table-row><table:table-cell><text:p>a</text:p></table:table-cell>'
          '<table:table-cell><text:p>b</text:p></table:table-cell></table:table-row>'
          '</table:table></draw:frame></draw:page>',
          files: {'Pictures/a.png': png},
        ),
      );
      final nodes = doc.slides.single.shapes.skip(1).toList();
      expect(nodes[0], isA<PptxPicture>());
      expect((nodes[0] as PptxPicture).imagePartPath, 'Pictures/a.png');
      final table = nodes[1] as PptxTable;
      expect(table.rows.single.cells.map((c) => c.text), ['a', 'b']);
      expect(table.columnWidthsPt, hasLength(2));
      expect(doc.warnings.join(), contains('not stored in the file'));
    });

    test('rotation: rotate + translate places the rotated box', () {
      final doc = _convert(
        _odp(
          '<draw:page draw:name="p" draw:master-page-name="Default">'
          '<draw:custom-shape svg:width="2cm" svg:height="1cm" '
          'draw:transform="rotate (1.5707963267949) translate (5cm 4cm)">'
          '<draw:enhanced-geometry draw:type="rectangle"/></draw:custom-shape>'
          '</draw:page>',
        ),
      );
      final t = _shape(doc.slides.single.shapes.last).transform;
      expect(t.rotationDeg, closeTo(-90, 0.01));
      // Centre of the unrotated box (6cm, 4.5cm) turned by +90 degrees.
      final cx = t.x + t.width / 2, cy = t.y + t.height / 2;
      expect(cx, closeTo(4.5 * 28.3465, 0.1));
      expect(cy, closeTo(-6 * 28.3465, 0.1));
    });
  });

  group('through the engine', () {
    test('opens as an odp handle with one part per slide', () async {
      final bytes = _odp(
        '<draw:page draw:name="a" draw:master-page-name="Default"/>'
        '<draw:page draw:name="b" draw:master-page-name="Default"/>',
      );
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(bytes, fileName: 'deck.odp'),
      );
      expect(h.format, OfficeFormat.odp);
      expect(h.parts.map((p) => p.name), ['a', 'b']);
      await h.close();
    });

    test('an empty presentation still opens (one blank slide)', () async {
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(_odp(''), fileName: 'e.odp'),
      );
      expect(h.parts, hasLength(1));
      await h.close();
    });
  });
}
