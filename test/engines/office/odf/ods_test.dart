import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/odf/odf_package.dart';
import 'package:office_viewer/src/engines/office/odf/ods_to_ir.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';

import '../helpers/odf_writer.dart';

XlsxWorkbook _convert(Uint8List bytes, {ResourceLimits? limits}) {
  final zip = ZipIndex.parse(bytes);
  return OdsConverter(
    OdfPackage.open(zip, limits: zip.limits),
    limits: limits,
  ).convert();
}

Uint8List _ods(String tables, {String automatic = '', String? styles}) =>
    odfPackage(
      odsMime,
      content: contentXml(
        '<office:spreadsheet>$tables</office:spreadsheet>',
        automatic: automatic,
      ),
      styles: styles,
    );

String _txt(XlsxSheet s, String ref) => s.cells[ref]?.inlineText ?? '<none>';

const _cols =
    '<table:table-column table:style-name="co1" table:number-columns-repeated="4"/>';

const _auto =
    '<style:style style:name="co1" style:family="table-column">'
    '<style:table-column-properties style:column-width="3cm"/></style:style>'
    '<style:style style:name="ro1" style:family="table-row">'
    '<style:table-row-properties style:row-height="1cm" '
    'style:use-optimal-row-height="false"/></style:style>'
    '<style:style style:name="Bold" style:family="table-cell">'
    '<style:text-properties fo:font-weight="bold" fo:color="#ff0000"/></style:style>'
    '<style:style style:name="Fill" style:family="table-cell">'
    '<style:table-cell-properties fo:background-color="#ffff00" '
    'fo:border="0.74pt solid #000000" fo:wrap-option="wrap" '
    'style:vertical-align="middle"/><style:paragraph-properties '
    'fo:text-align="center"/></style:style>'
    '<style:style style:name="ta_hidden" style:family="table">'
    '<style:table-properties table:display="false"/></style:style>';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('cells', () {
    test('values show the stored text; the type picks the alignment', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="Data">$_cols'
          '<table:table-row>'
          '<table:table-cell office:value-type="string"><text:p>Name</text:p></table:table-cell>'
          '<table:table-cell office:value-type="float" office:value="12.5"><text:p>12,50 €</text:p></table:table-cell>'
          '<table:table-cell office:value-type="boolean" office:boolean-value="true"><text:p>TRUE</text:p></table:table-cell>'
          '<table:table-cell office:value-type="date" office:date-value="2024-03-05"><text:p>03/05/24</text:p></table:table-cell>'
          '</table:table-row><table:table-row>'
          '<table:table-cell office:value-type="percentage" office:value="0.25"/>'
          '<table:table-cell office:value-type="time" office:time-value="PT01H30M00S"/>'
          '<table:table-cell office:value-type="float" office:value="3" table:formula="of:=1+2"><text:p>3</text:p></table:table-cell>'
          '<table:table-cell office:value-type="string" office:string-value="from attr"/>'
          '</table:table-row></table:table>',
          automatic: _auto,
        ),
      );
      final s = wb.sheets.single;
      expect(s.name, 'Data');
      XlsxHorizontalAlign align(String r) =>
          wb.styles.xf(s.cells[r]!.styleIndex).hAlign;
      expect(_txt(s, 'A1'), 'Name');
      expect(align('A1'), XlsxHorizontalAlign.general);
      expect(_txt(s, 'B1'), '12,50 €');
      expect(align('B1'), XlsxHorizontalAlign.right);
      expect(align('C1'), XlsxHorizontalAlign.center);
      expect(align('D1'), XlsxHorizontalAlign.right);
      expect(_txt(s, 'A2'), '25%');
      expect(_txt(s, 'B2'), 'PT01H30M00S');
      expect(s.cells['C2']!.formula, 'of:=1+2');
      expect(_txt(s, 'D2'), 'from attr');
    });

    test('cell styles: font, fill, borders, wrap, alignment', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S">$_cols<table:table-row>'
          '<table:table-cell table:style-name="Bold" office:value-type="string"><text:p>b</text:p></table:table-cell>'
          '<table:table-cell table:style-name="Fill" office:value-type="string"><text:p>f</text:p></table:table-cell>'
          '</table:table-row></table:table>',
          automatic: _auto,
        ),
      );
      final s = wb.sheets.single;
      final a = wb.styles.xf(s.cells['A1']!.styleIndex);
      expect(a.font(wb.styles).bold, isTrue);
      expect(a.font(wb.styles).color.toARGB32(), 0xFFFF0000);
      final b = wb.styles.xf(s.cells['B1']!.styleIndex);
      expect(b.fill(wb.styles).fgColor!.toARGB32(), 0xFFFFFF00);
      expect(b.border(wb.styles).left.style, XlsxBorderStyle.thin);
      expect(b.wrapText, isTrue);
      expect(b.hAlign, XlsxHorizontalAlign.center);
      expect(b.vAlign, XlsxVerticalAlign.center);
    });

    test('rotation, shrink-to-fit and line styles of borders', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S">$_cols<table:table-row>'
          '<table:table-cell table:style-name="Rot" office:value-type="string"><text:p>r</text:p></table:table-cell>'
          '<table:table-cell table:style-name="Down" office:value-type="string"><text:p>d</text:p></table:table-cell>'
          '<table:table-cell table:style-name="Lines" office:value-type="string"><text:p>l</text:p></table:table-cell>'
          '</table:table-row></table:table>',
          automatic:
              '$_auto'
              '<style:style style:name="Rot" style:family="table-cell">'
              '<style:table-cell-properties style:rotation-angle="90" style:shrink-to-fit="true"/></style:style>'
              '<style:style style:name="Down" style:family="table-cell">'
              '<style:table-cell-properties style:rotation-angle="270"/></style:style>'
              '<style:style style:name="Lines" style:family="table-cell">'
              '<style:table-cell-properties fo:border-left="0.74pt dotted #000000" '
              'fo:border-right="0.74pt double #000000" fo:border-top="0.74pt dashed #000000" '
              'fo:border-bottom="0.74pt solid #000000"/></style:style>',
        ),
      );
      final s = wb.sheets.single;
      final rot = wb.styles.xf(s.cells['A1']!.styleIndex);
      expect(rot.rotationDegrees, 90);
      expect(rot.shrinkToFit, isTrue);
      expect(wb.styles.xf(s.cells['B1']!.styleIndex).rotationDegrees, -90);
      final b = wb.styles.xf(s.cells['C1']!.styleIndex).border(wb.styles);
      expect(b.left.style, XlsxBorderStyle.dotted);
      expect(b.right.style, XlsxBorderStyle.double);
      expect(b.top.style, XlsxBorderStyle.dashed);
      expect(b.bottom.style, XlsxBorderStyle.thin);
    });

    test('merges, column widths and row heights', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S">$_cols'
          '<table:table-row table:style-name="ro1">'
          '<table:table-cell table:number-columns-spanned="2" '
          'table:number-rows-spanned="2" office:value-type="string"><text:p>m</text:p></table:table-cell>'
          '<table:covered-table-cell/>'
          '<table:table-cell office:value-type="string"><text:p>c</text:p></table:table-cell>'
          '</table:table-row><table:table-row>'
          '<table:covered-table-cell table:number-columns-repeated="2"/>'
          '<table:table-cell office:value-type="string"><text:p>d</text:p></table:table-cell>'
          '</table:table-row></table:table>',
          automatic: _auto,
        ),
      );
      final s = wb.sheets.single;
      expect(s.merges, hasLength(1));
      final m = s.merges.single;
      expect((m.minCol, m.minRow, m.maxCol, m.maxRow), (0, 0, 1, 1));
      // Covered cells advance the column: "c" sits in C1, "d" in C2.
      expect(_txt(s, 'C1'), 'c');
      expect(_txt(s, 'C2'), 'd');
      expect(s.columnWidths.single.maxCol, 3);
      expect(s.columnWidths.single.customWidth, isTrue);
      expect(s.rowHeights.single.heightPt, closeTo(28.35, 0.1));
    });

    test('hidden sheets, rows and columns', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="Hidden" table:style-name="ta_hidden"/>'
          '<table:table table:name="Shown">'
          '<table:table-column table:style-name="co1"/>'
          '<table:table-column table:style-name="co1" table:visibility="collapse"/>'
          '<table:table-row table:visibility="collapse"><table:table-cell '
          'office:value-type="string"><text:p>gone</text:p></table:table-cell></table:table-row>'
          '<table:table-row><table:table-cell office:value-type="string"><text:p>kept</text:p>'
          '</table:table-cell></table:table-row></table:table>',
          automatic: _auto,
        ),
      );
      expect(wb.sheets.map((s) => s.name), ['Shown']);
      final s = wb.sheets.single;
      expect(s.columnWidths.where((c) => c.hidden).single.minCol, 1);
      expect(s.rowHeights.single.hidden, isTrue);
      expect(s.rowHeights.single.row, 0);
    });

    test('hyperlinks', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S"><table:table-row>'
          '<table:table-cell office:value-type="string"><text:p>'
          '<text:a xlink:href="https://example.com/">site</text:a></text:p></table:table-cell>'
          '<table:table-cell office:value-type="string"><text:p>'
          '<text:a xlink:href="#Other.A1">in</text:a></text:p></table:table-cell>'
          '</table:table-row></table:table>',
        ),
      );
      final l = wb.sheets.single.hyperlinks;
      expect(l, hasLength(2));
      expect(l[0].target, 'https://example.com/');
      expect(l[1].location, 'Other.A1');
    });
  });

  group('repeat clamps', () {
    test('empty repeated cells, rows and columns are not materialised', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S">'
          '<table:table-column table:number-columns-repeated="1024"/>'
          '<table:table-row><table:table-cell office:value-type="string"><text:p>a</text:p></table:table-cell>'
          '<table:table-cell table:number-columns-repeated="1023"/></table:table-row>'
          '<table:table-row table:number-rows-repeated="1048575">'
          '<table:table-cell table:number-columns-repeated="1024"/></table:table-row>'
          '</table:table>',
        ),
      );
      final s = wb.sheets.single;
      expect(s.cells, hasLength(1));
      expect(s.usedRange.maxRow, 0);
      expect(s.usedRange.maxCol, 0);
    });

    test('a cell with content repeats, a row with content repeats', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S"><table:table-row table:number-rows-repeated="3">'
          '<table:table-cell table:number-columns-repeated="4" '
          'office:value-type="string"><text:p>x</text:p></table:table-cell>'
          '</table:table-row></table:table>',
        ),
      );
      final s = wb.sheets.single;
      expect(s.cells, hasLength(12));
      expect(_txt(s, 'D3'), 'x');
    });

    test('a visibly styled empty repeated cell is kept, clamped', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S"><table:table-row>'
          '<table:table-cell table:style-name="Fill" '
          'table:number-columns-repeated="1000"/></table:table-row></table:table>',
          automatic: _auto,
        ),
      );
      expect(wb.sheets.single.cells.length, OdsConverter.maxStyledEmptyRepeat);
    });

    test('a column count beyond the sheet width is cut', () {
      final wb = _convert(
        _ods(
          '<table:table table:name="S"><table:table-row>'
          '<table:table-cell office:value-type="string" '
          'table:number-columns-repeated="1000000"><text:p>w</text:p></table:table-cell>'
          '</table:table-row></table:table>',
        ),
        limits: const ResourceLimits(maxSheetCells: 1 << 30),
      );
      expect(wb.sheets.single.cells.length, OdsConverter.maxColumns);
    });

    test('maxSheetCells truncates with a warning, across sheets', () {
      const row =
          '<table:table-row table:number-rows-repeated="100">'
          '<table:table-cell office:value-type="float" office:value="1" '
          'table:number-columns-repeated="10"><text:p>1</text:p></table:table-cell>'
          '</table:table-row>';
      final wb = _convert(
        _ods(
          '<table:table table:name="A">$row</table:table>'
          '<table:table table:name="B">$row</table:table>',
        ),
        limits: const ResourceLimits(maxSheetCells: 1500),
      );
      final total = wb.sheets.fold<int>(0, (a, s) => a + s.cells.length);
      expect(total, 1500);
      expect(wb.sheets.first.truncated, isFalse);
      expect(wb.sheets.last.truncated, isTrue);
      expect(wb.warnings.single, contains('1500'));
    });
  });

  group('through the engine', () {
    test('opens as an ods handle with one part per visible sheet', () async {
      final bytes = _ods(
        '<table:table table:name="One"><table:table-row><table:table-cell '
        'office:value-type="string"><text:p>x</text:p></table:table-cell>'
        '</table:table-row></table:table>'
        '<table:table table:name="Two"/>',
      );
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(bytes, fileName: 'book.ods'),
      );
      expect(h.format, OfficeFormat.ods);
      expect(h.parts.map((p) => p.name), ['One', 'Two']);
      await h.close();
    });

    test('an encrypted manifest entry is refused', () async {
      final bytes = odfPackage(
        odsMime,
        content: contentXml('<office:spreadsheet/>'),
        manifestExtra:
            '<manifest:file-entry manifest:full-path="styles.xml" '
            'manifest:media-type="text/xml"><manifest:encryption-data '
            'manifest:checksum-type="SHA1/1K" manifest:checksum="AA=="/>'
            '</manifest:file-entry>',
      );
      final out = await runOpenPipeline(jobForBytes(bytes, fileName: 'a.ods'));
      expect((out as OpenFailure).toError(), isA<EncryptionUnsupportedError>());
    });
  });
}
