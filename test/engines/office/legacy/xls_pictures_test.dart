// P9b: pictures of a legacy workbook (MSODRAWINGGROUP picture table and
// MSODRAWING shapes with sheet anchors) through the OfficeArt reader.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/legacy/xls/xls_to_ir.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../helpers/biff_writer.dart';
import '../helpers/png.dart';
import '../helpers/tile_pixels.dart';

Uint8List _u16(int v) =>
    (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List();
Uint8List _u32(int v) =>
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();

/// One OfficeArt record: version/instance, type and body.
Uint8List _rec(int ver, int inst, int type, List<int> body) =>
    Uint8List.fromList([
      ..._u16((inst << 4) | ver),
      ..._u16(type),
      ..._u32(body.length),
      ...body,
    ]);

/// An FBSE holding a PNG BLIP.
Uint8List _bse(Uint8List png) {
  final blip = _rec(0, 0x6E0, 0xF01E, [...List.filled(16, 7), 0xFF, ...png]);
  final header = [
    6, 6, // btWin32, btMacOS: PNG
    ...List.filled(16, 7), // uid
    0, 0, // tag
    ..._u32(blip.length),
    ..._u32(1), // refCount
    ..._u32(0xFFFFFFFF), // foDelay
    0, 0, 0, 0, // usage, cbName, unused
  ];
  return _rec(2, 6, 0xF007, [...header, ...blip]);
}

/// The workbook's `MSODRAWINGGROUP` payload with one picture.
Uint8List _group(Uint8List png) => _rec(0xF, 0, 0xF000, [
  ..._rec(0, 0, 0xF006, List.filled(16, 0)),
  ..._rec(0xF, 1, 0xF001, _bse(png)),
]);

/// A picture shape with [pib] anchored from (c1,r1) to (c2,r2).
Uint8List _shape(
  int id,
  int pib,
  (int, int, int, int) cells, {
  int dx1 = 0,
  int dy1 = 0,
}) {
  final (c1, r1, c2, r2) = cells;
  final fsp = _rec(2, 75, 0xF00A, [..._u32(id), ..._u32(0x0A00)]);
  // pib property: id 0x0104 with the "blip" flag (0x4000).
  final opt = _rec(3, 1, 0xF00B, [..._u16(0x4104), ..._u32(pib)]);
  final anchor = _rec(0, 0, 0xF010, [
    ..._u16(0), // flags
    ..._u16(c1), ..._u16(dx1), ..._u16(r1), ..._u16(dy1),
    ..._u16(c2), ..._u16(0), ..._u16(r2), ..._u16(0),
  ]);
  return _rec(0xF, 0, 0xF004, [...fsp, ...opt, ...anchor]);
}

/// The sheet's `MSODRAWING` payload for [shapes].
Uint8List _drawing(List<Uint8List> shapes) {
  final group = _rec(0xF, 0, 0xF003, [
    // The patriarch group shape.
    ..._rec(0xF, 0, 0xF004, [
      ..._rec(1, 0, 0xF009, List.filled(16, 0)),
      ..._rec(2, 0, 0xF00A, [..._u32(1024), ..._u32(0x05)]),
    ]),
    for (final s in shapes) ...s,
  ]);
  return _rec(0xF, 1, 0xF002, [
    ..._rec(0, 1, 0xF008, [..._u32(1), ..._u32(1024)]),
    ...group,
  ]);
}

XlsxWorkbook _book(List<Uint8List> shapes, {Uint8List? png}) =>
    XlsReader().readStream(
      buildWorkbookStream(
        extraGlobals: [Biff.record(0x00EB, _group(png ?? solidPng(0, 0, 255)))],
        sheets: [
          SheetSpec('S', [
            Biff.label(0, 0, 0, 'x'),
            Biff.record(0x00EC, _drawing(shapes)),
          ]),
        ],
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  test('a picture shape becomes a sheet picture with its anchor', () {
    final wb = _book([_shape(1025, 1, (1, 2, 3, 6), dx1: 512, dy1: 128)]);
    final pic = wb.sheets.single.pictures.single;
    expect(pic.anchor.fromCol, 1);
    expect(pic.anchor.fromRow, 2);
    expect(pic.anchor.toCol, 3);
    expect(pic.anchor.toRow, 6);
    expect(pic.anchor.fromColFrac, 0.5);
    expect(pic.anchor.fromRowFrac, 0.5);
    expect(wb.media.keys, [pic.imagePath]);
    expect(wb.media[pic.imagePath]!.sublist(1, 4), 'PNG'.codeUnits);
    expect(wb.warnings.join(), isNot(contains('Pictures')));
  });

  test(
    'two shapes sharing a picture register it once; a missing blip skips',
    () {
      final wb = _book([
        _shape(1025, 1, (0, 0, 1, 1)),
        _shape(1026, 1, (2, 0, 3, 1)),
        _shape(1027, 9, (4, 0, 5, 1)),
      ]);
      expect(wb.sheets.single.pictures, hasLength(2));
      expect(wb.media, hasLength(1));
      expect(wb.warnings.join(), contains('could not be read'));
    },
  );

  test('a workbook without drawings has no pictures', () {
    final wb = XlsReader().readStream(
      buildWorkbookStream(
        sheets: [
          SheetSpec('S', [Biff.label(0, 0, 0, 'x')]),
        ],
      ),
    );
    expect(wb.sheets.single.pictures, isEmpty);
    expect(wb.media, isEmpty);
  });

  test('a damaged drawing is reported, not thrown', () {
    final wb = XlsReader().readStream(
      buildWorkbookStream(
        extraGlobals: [
          Biff.record(0x00EB, [1, 2, 3]),
        ],
        sheets: [
          SheetSpec('S', [
            Biff.label(0, 0, 0, 'x'),
            Biff.record(0x00EC, [0xFF, 0xFF, 2, 0xF0, 99, 0, 0, 0]),
          ]),
        ],
      ),
    );
    expect(wb.sheets.single.pictures, isEmpty);
  });

  testWidgets('the picture is painted in an opened .xls', (tester) async {
    final bytes = buildXls(
      extraGlobals: [
        Biff.record(0x00EB, _group(solidPng(0, 0, 255, w: 8, h: 8))),
      ],
      sheets: [
        SheetSpec('S', [
          Biff.label(0, 0, 0, 'x'),
          Biff.record(0x00EC, _drawing([_shape(1025, 1, (1, 1, 3, 4))])),
        ]),
      ],
    );
    final handle =
        (await tester.runAsync(
              () => OfficeSuiteEngine().open(
                DocumentSource.bytes(bytes, fileName: 'p.xls'),
              ),
            ))!
            as XlsxHandle;
    addTearDown(handle.close);
    final idx = handle.sheets.single.sheet;
    expect(idx.drawingOps, isNotEmpty);
    final tile = (await tester.runAsync(
      () => handle.renderTile(
        TileRequest(
          partIndex: 0,
          region: ui.Rect.fromLTWH(0, 0, idx.size.width, idx.size.height),
          scale: 1,
        ),
      ),
    ))!;
    final px = (await tester.runAsync(() => pixelsOf(tile)))!;
    final x = (idx.colLeft(1) + 20).round(), y = (idx.rowTop(1) + 10).round();
    final i = (y * tile.width + x) * 4;
    expect((px[i], px[i + 1], px[i + 2]), (0, 0, 255));
  });
}
