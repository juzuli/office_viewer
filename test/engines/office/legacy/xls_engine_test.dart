import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../helpers/biff_writer.dart';
import '../helpers/cfb_writer.dart';
import '../helpers/tile_pixels.dart';

Uint8List _pattern(int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) i & 0xFF]);

Future<OfficeDocumentHandle> _open(
  Uint8List bytes, {
  String name = 'a.xls',
  OpenOptions options = const OpenOptions(),
  ResourceLimits limits = ResourceLimits.defaults,
}) =>
    OfficeSuiteEngine(limits: limits)
        .open(DocumentSource.bytes(bytes, fileName: name), options: options);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('compound file routing in the Office engine', () {
    test('encrypted OOXML: password required, then unsupported until P8', () {
      final enc = buildCfbFile(
        {'EncryptionInfo': _pattern(40), 'EncryptedPackage': _pattern(100)},
        storages: ['\u0006DataSpaces'],
      );
      expect(
        _open(enc, name: 'secret.docx'),
        throwsA(isA<PasswordRequiredError>()),
      );
      expect(
        _open(
          enc,
          name: 'secret.xlsx',
          options: const OpenOptions(password: 'pw'),
        ),
        throwsA(isA<EncryptionUnsupportedError>()),
      );
    });

    test('IRM-protected packages are EncryptionUnsupportedError', () {
      final irm = buildCfbFile({
        '\u0006DataSpaces/TransformInfo/DRMEncryptedTransform/\u0006Primary':
            _pattern(16),
        'EncryptedPackage': _pattern(64),
      });
      expect(_open(irm), throwsA(isA<EncryptionUnsupportedError>()));
    });

    test('a Word compound file names its real format', () {
      expect(
        _open(buildCfbFile({'WordDocument': _pattern(50)}), name: 'a.xls'),
        throwsA(
          isA<FormatMismatchError>().having(
            (e) => e.actual,
            'actual',
            OfficeFormat.doc,
          ),
        ),
      );
    });

    test('a PowerPoint compound file without a Current User stream is '
        'PowerPoint 95', () {
      expect(
        _open(
          buildCfbFile({'PowerPoint Document': _pattern(50)}),
          name: 'a.xls',
        ),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'message',
            'PowerPoint 95 is not supported',
          ),
        ),
      );
    });

    test('an unrecognised compound file is unsupported', () {
      expect(
        _open(buildCfbFile({'Contents': _pattern(50)})),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e is FormatMismatchError,
            'is mismatch',
            isFalse,
          ),
        ),
      );
    });

    test('a damaged compound file is CorruptDocumentError', () {
      final good = buildCfbFile({'Workbook': _pattern(6000)});
      expect(
        _open(Uint8List.sublistView(good, 0, 700)),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(
        _open(buildCfbFile({'A': _pattern(10)}, loopDirectory: true)),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('a directory over maxCfbEntries is a ResourceLimitError', () {
      final big = buildCfbFile({
        for (var i = 0; i < 30; i++) 'S$i': _pattern(4),
      });
      expect(
        _open(big, limits: const ResourceLimits(maxCfbEntries: 10)),
        throwsA(
          isA<ResourceLimitError>().having(
            (e) => e.limit,
            'limit',
            'maxCfbEntries',
          ),
        ),
      );
    });

    test('Excel 95 and encrypted XLS are typed errors', () {
      expect(
        _open(
          buildXls(
            sheets: [SheetSpec('S', const [])],
            version: 0x0500,
            streamName: 'Book',
          ),
        ),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'message',
            contains('Excel 95'),
          ),
        ),
      );
      expect(
        _open(
          buildXls(
            sheets: [SheetSpec('S', const [])],
            extraGlobals: [Biff.filePass()],
          ),
        ),
        throwsA(isA<PasswordRequiredError>()),
      );
    });
  });

  group('XLS through the engine', () {
    test('opens, lists visible sheets and renders styled cells', () async {
      final bytes = buildXls(
        sheets: [
          SheetSpec('Data', [
            Biff.colInfo(0, 0, 24),
            Biff.labelSst(0, 0, 2, 0),
            Biff.number(1, 0, 1, 42),
            Biff.mergeCells([(3, 3, 0, 2)]),
            Biff.blank(3, 0, 2),
          ]),
          SheetSpec('Secret', [Biff.number(0, 0, 1, 1)], state: 1),
          SheetSpec('More', [Biff.number(0, 0, 1, 7)]),
        ],
        sst: ['Header'],
        styles: [
          for (var i = 0; i < 5; i++) Biff.font('Arial'),
          Biff.xf(const XfSpec(style: true)),
          Biff.xf(const XfSpec()),
          Biff.xf(const XfSpec(fill: 1, fore: 10, back: 65)),
        ],
      );
      final handle = await _open(bytes);
      addTearDown(handle.close);
      expect(handle.format, OfficeFormat.xls);
      expect(handle.parts.map((p) => p.name), ['Data', 'More']);
      final part = handle.parts.first;
      final tile = await handle.renderTile(
        TileRequest(partIndex: 0, region: Offset.zero & part.size, scale: 1),
      );
      expect(tile.width, greaterThan(0));
      // The red-filled header cell and the merged filled cell paint colour.
      final px = await pixelsOf(tile);
      var red = 0;
      for (var i = 0; i + 3 < px.length; i += 4) {
        if (px[i] > 200 && px[i + 1] < 60 && px[i + 2] < 60) red++;
      }
      expect(red, greaterThan(100));
    });

    test('the sample renders non-blank tiles for every sheet', () async {
      final handle = await _open(
        File('test/fixtures/legacy/sample.xls').readAsBytesSync(),
        name: 'sample.xls',
      );
      addTearDown(handle.close);
      for (final part in handle.parts) {
        final tile = await handle.renderTile(
          TileRequest(
            partIndex: part.index,
            region: Offset.zero & part.size,
            scale: 1,
          ),
        );
        expect(await nonWhitePixels(tile), greaterThan(0), reason: part.name);
      }
    });
  });
}
