// P9b: frozen panes become sticky regions (PartInfo.stickyRows/stickyCols),
// and showGridLines is read from the sheet view.
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/odf/odf_package.dart';
import 'package:office_viewer/src/engines/office/odf/ods_to_ir.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/odf_writer.dart';
import 'helpers/ooxml_zip.dart';

String _rows(int n) => [
  for (var r = 1; r <= n; r++)
    '<row r="$r"><c r="A$r" t="inlineStr"><is><t>a$r</t></is></c>'
        '<c r="B$r" t="inlineStr"><is><t>b$r</t></is></c>'
        '<c r="C$r" t="inlineStr"><is><t>c$r</t></is></c></row>',
].join();

Future<XlsxHandle> _open(String views) async {
  final bytes = xlsxOf(sheetXml: xlsxSheet(_rows(40), pre: views));
  return await OfficeSuiteEngine().open(
    DocumentSource.bytes(bytes, fileName: 'a.xlsx'),
  ) as XlsxHandle;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('XLSX sheet views', () {
    test('frozen panes become sticky extents of the part', () async {
      final h = await _open(
        '<sheetViews><sheetView workbookViewId="0">'
        '<pane xSplit="1" ySplit="2" topLeftCell="B3" activePane="bottomRight" state="frozen"/>'
        '</sheetView></sheetViews>',
      );
      addTearDown(h.close);
      final p = h.parts.single;
      // Default row 15 pt, default column 8.43 chars = 64.7 pt (7px digits).
      expect(p.stickyRows, closeTo(30, 1e-6));
      expect(p.stickyCols, closeTo(h.sheets.single.sheet.colLeft(1), 1e-6));
      expect(p.stickyCols, greaterThan(40));
    });

    test('an unfrozen (split) or plain view pins nothing', () async {
      final h = await _open(
        '<sheetViews><sheetView workbookViewId="0">'
        '<pane xSplit="1" ySplit="2" state="split"/></sheetView></sheetViews>',
      );
      addTearDown(h.close);
      expect(h.parts.single.stickyRows, 0);
      expect(h.parts.single.stickyCols, 0);
      final h2 = await _open('');
      addTearDown(h2.close);
      expect(h2.parts.single.stickyRows, 0);
    });

    test('only rows frozen: no column band', () async {
      final h = await _open(
        '<sheetViews><sheetView><pane ySplit="1" state="frozen"/></sheetView></sheetViews>',
      );
      addTearDown(h.close);
      expect(h.parts.single.stickyRows, closeTo(15, 1e-6));
      expect(h.parts.single.stickyCols, 0);
    });

    test('showGridLines="0" is honoured', () async {
      final h = await _open(
        '<sheetViews><sheetView showGridLines="0"/></sheetViews>',
      );
      addTearDown(h.close);
      expect(h.sheets.single.sheet.showGridLines, isFalse);
      final h2 = await _open('<sheetViews><sheetView/></sheetViews>');
      addTearDown(h2.close);
      expect(h2.sheets.single.sheet.showGridLines, isTrue);
    });

    test('PartInfo equality and hash include the sticky extents', () {
      const a = PartInfo(
        index: 0,
        kind: PartKind.sheet,
        size: Size(10, 10),
        stickyRows: 5,
      );
      const b = PartInfo(index: 0, kind: PartKind.sheet, size: Size(10, 10));
      expect(a == b, isFalse);
      expect(
        a ==
            const PartInfo(
              index: 0,
              kind: PartKind.sheet,
              size: Size(10, 10),
              stickyRows: 5,
            ),
        isTrue,
      );
    });
  });

  group('ODS settings', () {
    XlsxWorkbook convert(String settings) {
      const table =
          '<table:table table:name="S1"><table:table-column/>'
          '<table:table-row><table:table-cell office:value-type="string"><text:p>x</text:p></table:table-cell></table:table-row>'
          '</table:table>';
      final bytes = odfPackage(
        odsMime,
        content: contentXml('<office:spreadsheet>$table</office:spreadsheet>'),
        files: {'settings.xml': Uint8List.fromList(utf8.encode(settings))},
      );
      final zip = ZipIndex.parse(bytes);
      return OdsConverter(OdfPackage.open(zip, limits: zip.limits)).convert();
    }

    String settings(String items, {String view = ''}) =>
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<office:document-settings $odfNs xmlns:config="urn:oasis:names:tc:opendocument:xmlns:config:1.0">'
        '<office:settings><config:config-item-set config:name="ooo:view-settings">'
        '<config:config-item-map-indexed config:name="Views"><config:config-item-map-entry>'
        '$view<config:config-item-map-named config:name="Tables">'
        '<config:config-item-map-entry config:name="S1">$items</config:config-item-map-entry>'
        '</config:config-item-map-named></config:config-item-map-entry></config:config-item-map-indexed>'
        '</config:config-item-set></office:settings></office:document-settings>';

    String item(String name, String v, [String type = 'int']) =>
        '<config:config-item config:name="$name" config:type="$type">$v</config:config-item>';

    test('fixed splits are frozen rows and columns', () {
      final wb = convert(
        settings(
          item('HorizontalSplitMode', '2', 'short') +
              item('VerticalSplitMode', '2', 'short') +
              item('HorizontalSplitPosition', '2') +
              item('VerticalSplitPosition', '3'),
        ),
      );
      expect(wb.sheets.single.frozenCols, 2);
      expect(wb.sheets.single.frozenRows, 3);
    });

    test('a movable split is not a freeze; ShowGrid=false hides the grid', () {
      final wb = convert(
        settings(
          item('HorizontalSplitMode', '1', 'short') +
              item('HorizontalSplitPosition', '2'),
          view: item('ShowGrid', 'false', 'boolean'),
        ),
      );
      expect(wb.sheets.single.frozenCols, 0);
      expect(wb.sheets.single.showGridLines, isFalse);
    });
  });
}
