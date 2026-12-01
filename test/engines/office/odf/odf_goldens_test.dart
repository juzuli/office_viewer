// Golden renders of an ODT (a real textutil file), an ODS and an ODP through
// the Office engine.
//
// Tagged `golden`: macOS only (other hosts antialias text differently).
// Regenerate with:
//
//   flutter test --tags golden --update-goldens \
//     test/engines/office/odf/odf_goldens_test.dart
@Tags(['golden'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../helpers/odf_writer.dart';
import '../helpers/png.dart';

final bool _skip = !Platform.isMacOS;

Uint8List _ods() => odfPackage(
  odsMime,
  content: contentXml(
    '<office:spreadsheet><table:table table:name="Budget">'
    '<table:table-column table:style-name="co1" table:number-columns-repeated="4"/>'
    '<table:table-row table:style-name="ro1">'
    '<table:table-cell table:style-name="Head" office:value-type="string"><text:p>Item</text:p></table:table-cell>'
    '<table:table-cell table:style-name="Head" office:value-type="string"><text:p>Qty</text:p></table:table-cell>'
    '<table:table-cell table:style-name="Head" office:value-type="string"><text:p>Price</text:p></table:table-cell>'
    '<table:table-cell table:style-name="Head" office:value-type="string"><text:p>Done</text:p></table:table-cell>'
    '</table:table-row>'
    '<table:table-row><table:table-cell office:value-type="string"><text:p>Bolts</text:p></table:table-cell>'
    '<table:table-cell office:value-type="float" office:value="120"><text:p>120</text:p></table:table-cell>'
    '<table:table-cell office:value-type="currency" office:value="4.5"><text:p>€4.50</text:p></table:table-cell>'
    '<table:table-cell office:value-type="boolean" office:boolean-value="true"><text:p>TRUE</text:p></table:table-cell></table:table-row>'
    '<table:table-row><table:table-cell office:value-type="string"><text:p>Nuts</text:p></table:table-cell>'
    '<table:table-cell office:value-type="float" office:value="75"><text:p>75</text:p></table:table-cell>'
    '<table:table-cell office:value-type="currency" office:value="2.25"><text:p>€2.25</text:p></table:table-cell>'
    '<table:table-cell office:value-type="boolean" office:boolean-value="false"><text:p>FALSE</text:p></table:table-cell></table:table-row>'
    '<table:table-row><table:table-cell table:number-columns-spanned="3" table:style-name="Total" '
    'office:value-type="string"><text:p>Merged total row</text:p></table:table-cell>'
    '<table:covered-table-cell table:number-columns-repeated="2"/>'
    '<table:table-cell table:style-name="Total" office:value-type="percentage" office:value="0.35"><text:p>35%</text:p></table:table-cell></table:table-row>'
    '</table:table></office:spreadsheet>',
    automatic:
        '<style:style style:name="co1" style:family="table-column">'
        '<style:table-column-properties style:column-width="3cm"/></style:style>'
        '<style:style style:name="ro1" style:family="table-row">'
        '<style:table-row-properties style:row-height="0.8cm"/></style:style>'
        '<style:style style:name="Head" style:family="table-cell">'
        '<style:table-cell-properties fo:background-color="#3465a4" '
        'fo:border="0.74pt solid #000000"/><style:text-properties '
        'fo:font-weight="bold" fo:color="#ffffff"/></style:style>'
        '<style:style style:name="Total" style:family="table-cell">'
        '<style:table-cell-properties fo:background-color="#ffffcc"/>'
        '<style:text-properties fo:font-style="italic"/></style:style>',
  ),
);

Uint8List _odp() => odfPackage(
  odpMime,
  content: contentXml(
    '<office:presentation><draw:page draw:name="Title" draw:style-name="dp1" '
    'draw:master-page-name="Default">'
    '<draw:frame svg:x="2cm" svg:y="1.5cm" svg:width="24cm" svg:height="3cm">'
    '<draw:text-box><text:p text:style-name="Title">OpenDocument deck</text:p></draw:text-box></draw:frame>'
    '<draw:frame svg:x="2cm" svg:y="5.5cm" svg:width="14cm" svg:height="7cm">'
    '<draw:text-box><text:list><text:list-item><text:p text:style-name="Body">First point</text:p></text:list-item>'
    '<text:list-item><text:p text:style-name="Body">Second point</text:p></text:list-item></text:list></draw:text-box></draw:frame>'
    '<draw:custom-shape svg:x="18cm" svg:y="5.5cm" svg:width="6cm" svg:height="4cm" draw:style-name="Gfx">'
    '<text:p text:style-name="Body">Ellipse</text:p><draw:enhanced-geometry draw:type="ellipse"/></draw:custom-shape>'
    '<draw:rect svg:x="18cm" svg:y="10.5cm" svg:width="6cm" svg:height="2cm" draw:style-name="Gfx2"/>'
    '<draw:frame svg:x="2cm" svg:y="12cm" svg:width="3cm" svg:height="2cm"><draw:image xlink:href="Pictures/p.png"/></draw:frame>'
    '</draw:page></office:presentation>',
    automatic:
        '<style:style style:name="dp1" style:family="drawing-page">'
        '<style:drawing-page-properties draw:fill="solid" draw:fill-color="#f3f6fb"/></style:style>'
        '<style:style style:name="Title" style:family="paragraph">'
        '<style:paragraph-properties fo:text-align="center"/>'
        '<style:text-properties fo:font-size="36pt" fo:font-weight="bold" fo:color="#1c3d6e"/></style:style>'
        '<style:style style:name="Body" style:family="paragraph">'
        '<style:text-properties fo:font-size="24pt" fo:color="#222222"/></style:style>'
        '<style:style style:name="Gfx" style:family="graphic"><style:graphic-properties draw:fill="solid" '
        'draw:fill-color="#ffcc66" draw:stroke="solid" svg:stroke-color="#aa6600" svg:stroke-width="0.1cm"/></style:style>'
        '<style:style style:name="Gfx2" style:family="graphic"><style:graphic-properties draw:fill="solid" '
        'draw:fill-color="#66aa66" draw:stroke="none"/></style:style>',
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
        '<draw:rect svg:x="0cm" svg:y="15cm" svg:width="28cm" svg:height="0.75cm" draw:style-name="Bar"/>'
        '</style:master-page>',
    common:
        '<style:style style:name="Bar" style:family="graphic"><style:graphic-properties '
        'draw:fill="solid" draw:fill-color="#1c3d6e" draw:stroke="none"/></style:style>',
  ),
  files: {'Pictures/p.png': solidPng(200, 40, 40, w: 30, h: 20)},
);

Future<void> _golden(
  WidgetTester tester,
  Uint8List bytes,
  String name,
  String golden, {
  double scale = 1.5,
}) async {
  final handle = (await tester.runAsync(
    () => OfficeSuiteEngine().open(DocumentSource.bytes(bytes, fileName: name)),
  ))!;
  addTearDown(() => handle.close());
  final part = handle.parts.first;
  final tile =
      (await tester.runAsync(
            () => handle.renderTile(
              TileRequest(
                partIndex: 0,
                region: Offset.zero & part.size,
                scale: scale,
              ),
            ),
          ))!
          as ImageTile;
  await expectLater(tile.image, matchesGoldenFile('goldens/$golden'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('ODT (textutil sample) renders as a page', (tester) async {
    await _golden(
      tester,
      File('test/fixtures/odf/sample.odt').readAsBytesSync(),
      'sample.odt',
      'sample_odt.png',
    );
  }, skip: _skip);

  testWidgets('ODS renders as a sheet', (tester) async {
    await _golden(tester, _ods(), 'budget.ods', 'sample_ods.png', scale: 2);
  }, skip: _skip);

  testWidgets('ODP renders as a slide', (tester) async {
    await _golden(tester, _odp(), 'deck.odp', 'sample_odp.png', scale: 1);
  }, skip: _skip);
}
