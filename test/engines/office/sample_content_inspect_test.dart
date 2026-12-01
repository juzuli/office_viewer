import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/tile_pixels.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final samplesDir = Directory('${Directory.current.path}/example_app/assets');

  Future<OfficeDocumentHandle> open(String name) async {
    final bytes = await File('${samplesDir.path}/$name').readAsBytes();
    return OfficeSuiteEngine().open(
      DocumentSource.bytes(bytes, fileName: name),
    );
  }

  test('sample.docx has contentful page and non-white tile', () async {
    final h = await open('sample.docx') as DocxHandle;
    expect(h.parts.length, greaterThanOrEqualTo(1));
    final dl = h.paginator.pages.first.display;
    final textOps = dl.flat.whereType<TextOp>().length;
    expect(dl.ops.length, greaterThan(1));
    expect(textOps, greaterThan(0));
    final tile = await h.renderTile(
      const TileRequest(
        partIndex: 0,
        region: Rect.fromLTWH(0, 0, 200, 200),
        scale: 1,
      ),
    );
    expect(await nonWhitePixels(tile), greaterThan(0));
    tile.dispose();
    await h.close();
  });

  test('large_sheet.xlsx has cells painted', () async {
    final h = await open('large_sheet.xlsx') as XlsxHandle;
    expect(h.parts.first.kind, PartKind.sheet);
    expect(h.sheets.first.sheet.cellCount, greaterThan(0));
    final tile = await h.renderTile(
      const TileRequest(
        partIndex: 0,
        region: Rect.fromLTWH(0, 0, 200, 200),
        scale: 1,
      ),
    );
    expect(await nonWhitePixels(tile), greaterThan(0));
    tile.dispose();
    await h.close();
  });

  test('sample_deck.pptx has shapes/text on slide 1', () async {
    final h = await open('sample_deck.pptx') as PptxHandle;
    expect(h.parts.first.kind, PartKind.slide);
    final dl = h.slides.first.display;
    expect(h.parts.length, greaterThanOrEqualTo(1));
    expect(dl.flat.whereType<TextOp>(), isNotEmpty);
    // Title sits mid-slide after layout inheritance; sample that band.
    final tile = await h.renderTile(
      const TileRequest(
        partIndex: 0,
        region: Rect.fromLTWH(40, 150, 400, 220),
        scale: 1,
      ),
    );
    expect(await nonWhitePixels(tile), greaterThan(0));
    tile.dispose();
    await h.close();
  });
}
