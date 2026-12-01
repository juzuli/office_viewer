// P9b: optional row/column headers (OfficeViewOptions.sheetHeaders) as pinned
// bands, and showGridLines.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../../view/view_harness.dart';
import 'helpers/ooxml_zip.dart';
import 'helpers/tile_pixels.dart';

String _rows(int n) => [
  for (var r = 1; r <= n; r++)
    '<row r="$r"><c r="A$r" t="inlineStr"><is><t>a$r</t></is></c></row>',
].join();

Uint8List _book({String views = '', int rows = 60}) =>
    xlsxOf(sheetXml: xlsxSheet(_rows(rows), pre: views));

Future<XlsxHandle> _open(Uint8List bytes) async =>
    await OfficeSuiteEngine().open(
      DocumentSource.bytes(bytes, fileName: 'a.xlsx'),
    ) as XlsxHandle;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('index', () {
    test('headers shift every coordinate and pin the bands', () async {
      final h = await _open(_book());
      addTearDown(h.close);
      final plain = h.sheets.single.sheet;
      final sized = plain.size;
      expect(plain.headerW, 0);
      expect(h.parts.single.stickyRows, 0);

      h.setSheetHeaders(true);
      final idx = h.sheets.single.sheet;
      expect(idx.headerH, 16);
      expect(idx.headerW, greaterThanOrEqualTo(24));
      expect(idx.colLeft(0), idx.headerW);
      expect(idx.rowTop(0), idx.headerH);
      expect(idx.size.width, closeTo(sized.width + idx.headerW, 1e-6));
      expect(idx.size.height, closeTo(sized.height + idx.headerH, 1e-6));
      // The lookups are the inverse of the offsets.
      expect(idx.colAt(idx.colLeft(3) + 1), 3);
      expect(idx.rowAt(idx.rowTop(5) + 1), 5);
      final part = h.parts.single;
      expect(part.stickyRows, 16);
      expect(part.stickyCols, idx.headerW);
      expect(part.size, idx.size);
      expect(part.revision, greaterThan(0));

      h.setSheetHeaders(false);
      expect(h.sheets.single.sheet.headerW, 0);
      expect(h.parts.single.stickyRows, 0);
    });

    test('frozen panes add to the header band', () async {
      final h = await _open(
        _book(
          views: '<sheetViews><sheetView><pane xSplit="1" ySplit="2" state="frozen"/></sheetView></sheetViews>',
        ),
      );
      addTearDown(h.close);
      final before = h.parts.single;
      h.setSheetHeaders(true);
      final after = h.parts.single;
      expect(after.stickyRows, closeTo(before.stickyRows + 16, 1e-6));
      expect(
        after.stickyCols,
        closeTo(before.stickyCols + h.sheets.single.sheet.headerW, 1e-6),
      );
    });

    test(
      'a toggle is published as a parts update and moves the text',
      () async {
        final h = await _open(_book());
        addTearDown(h.close);
        final before = (await h.loadText(0))!.fragments.first.bounds;
        final updates = <PartsUpdate>[];
        final sub = h.partsUpdates.listen(updates.add);
        addTearDown(sub.cancel);
        h.setSheetHeaders(true);
        await Future<void>.delayed(Duration.zero);
        expect(updates, hasLength(1));
        expect(updates.single.changed, {0});
        final after = (await h.loadText(0))!.fragments.first.bounds;
        expect(
          after.left,
          closeTo(before.left + h.sheets.single.sheet.headerW, 1e-6),
        );
        expect(after.top, closeTo(before.top + 16, 1e-6));
      },
    );
  });

  group('painting', () {
    test('the header bands are grey with letters and numbers', () async {
      final h = await _open(
        _book(views: '<sheetViews><sheetView showGridLines="0"/></sheetViews>'),
      );
      addTearDown(h.close);
      Future<(RenderedTile, Uint8List)> render() async {
        final t = await h.renderTile(
          TileRequest(
            partIndex: 0,
            region: ui.Offset.zero & h.parts.single.size,
            scale: 3,
          ),
        );
        return (t, await pixelsOf(t));
      }

      final (t0, p0) = await render();
      expect(p0[(5 * t0.width + 5) * 4], 255, reason: 'no header: white');

      h.setSheetHeaders(true);
      final (t1, p1) = await render();
      int v(int x, int y) => p1[(y * t1.width + x) * 4];
      // A pixel inside the corner / top band / left band is header grey.
      expect(v(4, 4), 0xF2);
      expect(v(120, 3), 0xF2);
      expect(v(4, 100), 0xF2);
      // The column header "A" has ink: dark pixels in the first column.
      final idx = h.sheets.single.sheet;
      var ink = 0;
      for (var y = 0; y < (idx.headerH * 3).round(); y++) {
        for (
          var x = (idx.headerW * 3).round();
          x < (idx.colLeft(1) * 3).round();
          x++
        ) {
          if (p1[(y * t1.width + x) * 4] < 160) ink++;
        }
      }
      expect(ink, greaterThan(8));
      // And the row headers: ink in the left band over row 1.
      var rowInk = 0;
      for (
        var y = (idx.rowTop(0) * 3).round();
        y < (idx.rowTop(1) * 3).round();
        y++
      ) {
        for (var x = 0; x < (idx.headerW * 3).round(); x++) {
          if (p1[(y * t1.width + x) * 4] < 160) rowInk++;
        }
      }
      expect(rowInk, greaterThan(8));
    });
  });

  group('the view option', () {
    testWidgets('sheetHeaders pins the bands while the sheet scrolls', (
      tester,
    ) async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [OfficeSuiteEngine()]),
      );
      addTearDown(c.dispose);
      final h = await pumpView(tester, controller: c, load: false);
      await tester.runAsync(
        () =>
            c.load(DocumentSource.bytes(_book(rows: 400), fileName: 'a.xlsx')),
      );
      await tester.pump();
      await tester.pump();
      await h.settle();
      expect(c.parts.single.stickyRows, 0);

      c.setViewOptions(c.viewOptions.copyWith(sheetHeaders: true));
      await tester.pump();
      await tester.pump();
      await h.settle();
      expect(c.parts.single.stickyRows, 16);
      expect(c.parts.single.stickyCols, greaterThan(20));

      h.viewport.scrollBy(const Offset(0, 800));
      await h.settle();
      final geo = h.viewport.geometry!;
      expect(geo.stickyShift(0).dy, greaterThan(100));
      final band = geo.partRectToViewport(
        0,
        const Rect.fromLTWH(30, 0, 40, 16),
      );
      expect(band.top, closeTo(0, 1e-6), reason: 'the header stays on screen');
      expect(tester.takeException(), isNull);

      c.setViewOptions(c.viewOptions.copyWith(sheetHeaders: false));
      await tester.pump();
      await tester.pump();
      expect(c.parts.single.stickyRows, 0);

      // Let the renders in flight finish before the tree goes away.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
