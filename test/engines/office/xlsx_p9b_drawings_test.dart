// P9b: pictures and text shapes on worksheets (one-cell, two-cell and
// absolute anchors).
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/ooxml_zip.dart';
import 'helpers/png.dart';
import 'helpers/tile_pixels.dart';

const _xdr =
    'http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing';

String _pic(
  String anchor,
  String id, {
  String srcRect = '',
}) => anchor.replaceFirst(
  '@@',
  '<xdr:pic><xdr:nvPicPr><xdr:cNvPr id="2" name="Pic"/><xdr:cNvPicPr/></xdr:nvPicPr>'
      '<xdr:blipFill><a:blip r:embed="$id"/>$srcRect<a:stretch><a:fillRect/></a:stretch></xdr:blipFill>'
      '<xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></a:xfrm><a:prstGeom prst="rect"/></xdr:spPr></xdr:pic>',
);

String _two(int c1, int r1, int c2, int r2, {int c1Off = 0, int r1Off = 0}) =>
    '<xdr:twoCellAnchor><xdr:from><xdr:col>$c1</xdr:col><xdr:colOff>$c1Off</xdr:colOff><xdr:row>$r1</xdr:row><xdr:rowOff>$r1Off</xdr:rowOff></xdr:from>'
    '<xdr:to><xdr:col>$c2</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>$r2</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>@@<xdr:clientData/></xdr:twoCellAnchor>';

String _one(int c, int r, int cx, int cy) =>
    '<xdr:oneCellAnchor><xdr:from><xdr:col>$c</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>$r</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>'
    '<xdr:ext cx="$cx" cy="$cy"/>@@<xdr:clientData/></xdr:oneCellAnchor>';

String _abs(int x, int y, int cx, int cy) =>
    '<xdr:absoluteAnchor><xdr:pos x="$x" y="$y"/><xdr:ext cx="$cx" cy="$cy"/>@@<xdr:clientData/></xdr:absoluteAnchor>';

String _shape(
  String anchor, {
  String fill = 'FF0000',
  String text = '',
}) => anchor.replaceFirst(
  '@@',
  '<xdr:sp macro="" textlink=""><xdr:nvSpPr><xdr:cNvPr id="3" name="Box"/><xdr:cNvSpPr/></xdr:nvSpPr>'
      '<xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
      '<a:solidFill><a:srgbClr val="$fill"/></a:solidFill><a:ln w="12700"><a:solidFill><a:srgbClr val="000000"/></a:solidFill></a:ln></xdr:spPr>'
      '${text.isEmpty ? '' : '<xdr:txBody><a:bodyPr anchor="ctr"/><a:lstStyle/><a:p><a:pPr algn="ctr"/><a:r><a:rPr lang="en-US" sz="1400" b="1"><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill></a:rPr><a:t>$text</a:t></a:r></a:p></xdr:txBody>'}'
      '</xdr:sp>',
);

Uint8List _book(
  List<String> anchors, {
  String cols = '',
  Uint8List? image,
}) => zipOf({
  '[Content_Types].xml':
      '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Default Extension="png" ContentType="image/png"/>'
      '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/></Types>',
  '_rels/.rels': relsXml([('rId1', 'officeDocument', 'xl/workbook.xml')]),
  'xl/workbook.xml':
      '<workbook xmlns="$xNs" xmlns:r="$rNs"><sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>',
  'xl/_rels/workbook.xml.rels': relsXml([
    ('rId1', 'worksheet', 'worksheets/sheet1.xml'),
  ]),
  'xl/worksheets/sheet1.xml':
      '<worksheet xmlns="$xNs" xmlns:r="$rNs"><sheetViews><sheetView showGridLines="0"/></sheetViews>'
      '$cols<sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>x</t></is></c></row></sheetData><drawing r:id="rId1"/></worksheet>',
  'xl/worksheets/_rels/sheet1.xml.rels': relsXml([
    ('rId1', 'drawing', '../drawings/drawing1.xml'),
  ]),
  'xl/drawings/drawing1.xml':
      '<xdr:wsDr xmlns:xdr="$_xdr" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="$rNs">${anchors.join()}</xdr:wsDr>',
  'xl/drawings/_rels/drawing1.xml.rels': relsXml([
    ('rId1', 'image', '../media/image1.png'),
  ]),
  'xl/media/image1.png': image ?? solidPng(0, 0, 255, w: 8, h: 8),
});

XlsxSheetIndex _index(Uint8List bytes) {
  final wb = const XlsxParser().parse(
    PackageReader.open(bytes, limits: ResourceLimits.defaults),
  );
  return XlsxSheetIndex.build(wb.sheets.first, wb);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('anchors', () {
    test('a two-cell anchor follows the real column widths', () {
      final idx = _index(
        _book(
          [_pic(_two(1, 1, 3, 4), 'rId1')],
          cols:
              '<cols><col min="2" max="3" width="20" customWidth="1"/></cols>',
        ),
      );
      final image = idx.drawingOps.whereType<ImageOp>().single;
      expect(image.image.path, 'xl/media/image1.png');
      expect(image.dst.left, closeTo(idx.colLeft(1), 1e-6));
      expect(image.dst.right, closeTo(idx.colLeft(3), 1e-6));
      // Two 20-char columns are much wider than the default 2 x 48 pt.
      expect(image.dst.width, greaterThan(150));
      expect(image.dst.top, closeTo(idx.rowTop(1), 1e-6));
      expect(image.dst.bottom, closeTo(idx.rowTop(4), 1e-6));
    });

    test('one-cell anchors use their extent, absolute ones the position', () {
      final idx = _index(
        _book([
          _pic(_one(1, 2, 1270000, 635000), 'rId1'),
          _shape(_abs(2540000, 1270000, 635000, 635000)),
        ]),
      );
      final image = idx.drawingOps.whereType<ImageOp>().single;
      expect(image.dst.width, closeTo(100, 1e-6));
      expect(image.dst.height, closeTo(50, 1e-6));
      expect(image.dst.left, closeTo(idx.colLeft(1), 1e-6));
      final box = idx.drawingOps.whereType<PathOp>().single;
      final b = box.path.bounds;
      expect(b.left, closeTo(idx.colLeft(0) + 200, 1e-6));
      expect(b.top, closeTo(idx.rowTop(0) + 100, 1e-6));
      expect(b.width, closeTo(50, 1e-6));
    });

    test('srcRect becomes a crop; the painted range covers the picture', () {
      final idx = _index(
        _book([
          _pic(
            _two(0, 0, 12, 40),
            'rId1',
            srcRect: '<a:srcRect l="25000" t="10000" r="25000" b="0"/>',
          ),
        ]),
      );
      final image = idx.drawingOps.whereType<ImageOp>().single;
      expect(image.srcCrop, const ui.Rect.fromLTRB(0.25, 0.1, 0.75, 1));
      expect(idx.lastCol, greaterThanOrEqualTo(12));
      expect(idx.lastRow, greaterThanOrEqualTo(40));
    });

    test('a shape with text keeps fill, line and text', () {
      final idx = _index(
        _book([_shape(_two(1, 1, 4, 5), fill: '00AA00', text: 'Hello')]),
      );
      final path = idx.drawingOps.whereType<PathOp>().single;
      expect(path.paint.fill, const ui.Color(0xFF00AA00));
      expect(path.paint.stroke, const ui.Color(0xFF000000));
      final text = idx.drawingOps.whereType<TextOp>().single;
      expect(text.block.plainText, 'Hello');
      final run = text.block.paras.single.firstStyle;
      expect(run.fontSizePt, 14);
      expect(run.bold, isTrue);
      expect(run.color, const ui.Color(0xFFFFFFFF));
    });
  });

  group('painting', () {
    testWidgets('the picture and the shape reach the pixels', (tester) async {
      final handle =
          (await tester.runAsync(
                () => OfficeSuiteEngine().open(
                  DocumentSource.bytes(
                    _book([
                      _pic(_one(1, 1, 1270000, 1270000), 'rId1'),
                      _shape(_one(4, 1, 1270000, 1270000), fill: 'FF0000'),
                    ]),
                    fileName: 'a.xlsx',
                  ),
                ),
              ))!
              as XlsxHandle;
      addTearDown(handle.close);
      final tile = (await tester.runAsync(
        () => handle.renderTile(
          const TileRequest(
            partIndex: 0,
            region: ui.Rect.fromLTWH(0, 0, 400, 100),
            scale: 1,
          ),
        ),
      ))!;
      final px = await tester.runAsync(() => pixelsOf(tile));
      (int, int, int) at(double xPt, double yPt) {
        final i = (yPt.round() * tile.width + xPt.round()) * 4;
        return (px![i], px[i + 1], px[i + 2]);
      }

      final idx = handle.sheets.single.sheet;
      final picX = idx.colLeft(1) + 30, picY = idx.rowTop(1) + 30;
      expect(at(picX, picY), (0, 0, 255), reason: 'the blue picture');
      final boxX = idx.colLeft(4) + 30, boxY = idx.rowTop(1) + 30;
      expect(at(boxX, boxY), (255, 0, 0), reason: 'the red shape');
    });
  });
}
