import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/ooxml_zip.dart';
import 'helpers/tile_pixels.dart';

XlsxSheetIndex _index(Uint8List bytes, {ResourceLimits? limits}) {
  final wb = const XlsxParser().parse(
    PackageReader.open(bytes, limits: limits ?? ResourceLimits.defaults),
  );
  return XlsxSheetIndex.build(wb.sheets.first, wb);
}

Future<XlsxHandle> _open(Uint8List bytes, {ResourceLimits? limits}) async =>
    await OfficeSuiteEngine(limits: limits ?? ResourceLimits.defaults)
            .open(DocumentSource.bytes(bytes, fileName: 'a.xlsx'))
        as XlsxHandle;

const _styles =
    '<styleSheet xmlns="$xNs">'
    '<fonts count="1"><font><sz val="11"/><name val="Liberation Sans"/></font></fonts>'
    '<fills count="1"><fill><patternFill patternType="none"/></fill></fills>'
    '<borders count="1"><border/></borders>'
    '<cellXfs count="4">'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>'
    '<xf numFmtId="2" fontId="0" fillId="0" borderId="0"/>'
    '<xf numFmtId="9" fontId="0" fillId="0" borderId="0"/>'
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment horizontal="right"/></xf>'
    '</cellXfs></styleSheet>';

/// Ink (dark pixels) inside the pixel box of a tile.
Future<int> _inkIn(RenderedTile t, double scale, ui.Rect box) async {
  final px = await pixelsOf(t);
  var n = 0;
  for (
    var y = (box.top * scale).floor();
    y < (box.bottom * scale).ceil();
    y++
  ) {
    for (
      var x = (box.left * scale).floor();
      x < (box.right * scale).ceil();
      x++
    ) {
      if (x >= t.width || y >= t.height) continue;
      if (px[(y * t.width + x) * 4] < 140) n++;
    }
  }
  return n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('XlsxAxis', () {
    test(
      'offsets and lookups are O(log n) and agree with a brute-force scan',
      () {
        final r = math.Random(3);
        final custom = <int, double>{
          for (var i = 0; i < 200; i++)
            r.nextInt(5000): r.nextBool() ? 0.0 : 5.0 + r.nextInt(40),
        };
        final axis = XlsxAxis(15, custom);
        double brute(int i) {
          var s = 0.0;
          for (var k = 0; k < i; k++) {
            s += custom[k] ?? 15;
          }
          return s;
        }

        for (final i in [0, 1, 7, 100, 999, 2500, 4999, 5000]) {
          expect(axis.offset(i), closeTo(brute(i), 1e-6), reason: 'offset($i)');
        }
        for (var n = 0; n < 50; n++) {
          final pos = r.nextDouble() * brute(5000);
          final line = axis.lineAt(pos, maxLine: 6000);
          expect(axis.offset(line), lessThanOrEqualTo(pos + 1e-9));
          expect(axis.offset(line) + axis.size(line), greaterThan(pos - 1e-9));
          expect(
            axis.size(line),
            greaterThan(0),
            reason: 'never a hidden line',
          );
        }
      },
    );

    test('a million-row sheet costs nothing until rows are customised', () {
      final axis = XlsxAxis(15, const {});
      expect(axis.offset(1000000), 15e6);
      expect(axis.customCount, 0);
      expect(axis.lineAt(15e6 + 1), 1000000);
    });
  });

  group('XlsxSheetIndex', () {
    test('display strings are formatted in the worker', () {
      final idx = _index(
        xlsxOf(
          stylesXml: _styles,
          sheetXml: xlsxSheet(
            '<row r="1"><c r="A1" s="1"><v>3.14159</v></c>'
            '<c r="B1" s="2"><v>0.25</v></c><c r="C1" t="b"><v>1</v></c></row>',
          ),
        ),
      );
      expect(idx.texts.take(3).toList(), ['3.14', '25%', 'TRUE']);
      expect(idx.flags[0] & CellFlag.numeric, isNot(0));
      expect(idx.flags[2] & CellFlag.centered, isNot(0));
    });

    test('merges: anchor map and covered cells', () {
      final idx = _index(
        xlsxOf(
          sharedStrings: ['top', 'hidden'],
          sheetXml:
              '<worksheet xmlns="$xNs"><sheetData>'
              '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>'
              '</sheetData><mergeCells count="1"><mergeCell ref="A1:C2"/></mergeCells></worksheet>',
        ),
      );
      expect(idx.mergeCount, 1);
      expect(idx.mergeAnchors[XlsxSheetIndex.anchorKey(0, 0)], 0);
      expect(idx.flags[idx.cellAt(0, 0)] & CellFlag.covered, 0);
      expect(idx.flags[idx.cellAt(1, 0)] & CellFlag.covered, isNot(0));
      expect(idx.cellAt(5, 5), -1);
    });
  });

  group('XlsxTilePainter', () {
    test('paints only the visible cells of a big sheet', () async {
      final rows = StringBuffer();
      const n = 20000;
      for (var r = 1; r <= n; r++) {
        rows.write(
          '<row r="$r"><c r="A$r"><v>$r</v></c><c r="B$r"><v>${r * 2}</v></c>'
          '<c r="C$r"><v>${r * 3}</v></c><c r="D$r"><v>$r.5</v></c></row>',
        );
      }
      final h = await _open(xlsxOf(sheetXml: xlsxSheet(rows.toString())));
      final size = h.parts.first.size;
      // The part extent is clamped for the viewer (24,000 pt).
      expect(size.height, 24000);
      (await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: ui.Rect.fromLTWH(0, 15000, 400, 200),
          scale: 1,
        ),
      )).dispose();
      final painter = h.painterFor(0);
      // ~14 rows x 4 columns (+ a few left-hand overflow candidates).
      expect(painter.lastPaintedCells, inInclusiveRange(40, 80));
      expect(painter.cachedParagraphs, lessThan(80));
      await h.close();
    });

    test('the paragraph cache is bounded (LRU)', () async {
      final rows = [
        for (var r = 1; r <= 400; r++)
          '<row r="$r"><c r="A$r"><v>$r</v></c><c r="B$r"><v>$r</v></c></row>',
      ].join();
      final idx = _index(xlsxOf(sheetXml: xlsxSheet(rows)));
      final painter = XlsxTilePainter(
        idx,
        FontRegistry.instance,
        paragraphCacheCells: 10,
      );
      for (var i = 0; i < 20; i++) {
        final region = ui.Rect.fromLTWH(0, i * 150.0, 200, 150);
        await painter.prepare(region, () => false);
        expect(painter.cachedParagraphs, lessThanOrEqualTo(10));
      }
      painter.dispose();
      expect(painter.cachedParagraphs, 0);
    });

    test(
      'text overflows into empty neighbours and stops at a filled one',
      () async {
        const longText =
            'Overflowing text that is clearly wider than one column';
        Future<int> overflowInk(bool blocked) async {
          final h = await _open(
            xlsxOf(
              stylesXml: _styles,
              sharedStrings: [longText, 'Z'],
              sheetXml: xlsxSheet(
                '<row r="1"><c r="A1" t="s"><v>0</v></c>'
                '${blocked ? '<c r="B1" s="3" t="s"><v>1</v></c>' : ''}</row>',
              ),
            ),
          );
          final colA = XlsxLayout.defaultColPt;
          final tile = await h.renderTile(
            TileRequest(
              partIndex: 0,
              region: ui.Rect.fromLTWH(0, 0, colA * 2, 15),
              scale: 4,
            ),
          );
          // A strip just right of column A, left of where a right-aligned
          // 'Z' in B1 would be drawn.
          final ink = await _inkIn(
            tile,
            4,
            ui.Rect.fromLTWH(colA + 2, 1, 20, 13),
          );
          tile.dispose();
          await h.close();
          return ink;
        }

        expect(await overflowInk(false), greaterThan(10));
        expect(await overflowInk(true), 0);
      },
    );

    test(
      'gridlines are computed, not stored: a tile has ink on empty cells',
      () async {
        final h = await _open(
          xlsxOf(
            sheetXml: xlsxSheet('<row r="1"><c r="A1"><v>1</v></c></row>'),
          ),
        );
        final tile = await h.renderTile(
          const TileRequest(
            partIndex: 0,
            region: ui.Rect.fromLTWH(0, 100, 200, 100),
            scale: 1,
          ),
        );
        expect(await nonWhitePixels(tile), greaterThan(0));
        tile.dispose();
        await h.close();
      },
    );
  });
}
