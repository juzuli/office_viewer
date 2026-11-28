import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer_engine_convert/office_viewer_engine_convert.dart';
import 'package:office_viewer_engine_dart/office_viewer_engine_dart.dart';
import 'package:office_viewer_engine_convert/src/bindings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fixtures = Directory('test/fixtures');
  final haveNative = () {
    try {
      return OfficeOxideBindings.isAvailable;
    } on Object {
      return false;
    }
  }();

  const noNative = 'Office Oxide native library is not available on this host';
  final String? skipNoNative = haveNative ? null : noNative;

  group('LegacyConverter mapping', () {
    test('supports only doc/xls/ppt', () {
      expect(LegacyConverter.supports(OfficeFormat.doc), isTrue);
      expect(LegacyConverter.supports(OfficeFormat.xls), isTrue);
      expect(LegacyConverter.supports(OfficeFormat.ppt), isTrue);
      expect(LegacyConverter.supports(OfficeFormat.docx), isFalse);
      expect(LegacyConverter.supports(OfficeFormat.pdf), isFalse);
    });

    test('rejects non-OLE bytes', () async {
      final c = LegacyConverter();
      await expectLater(
        c.convert(
          Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
          OfficeFormat.doc,
        ),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test(
      'rejects oversized input before touching the native library',
      () async {
        final c = LegacyConverter();
        await expectLater(
          c.convert(Uint8List(64), OfficeFormat.doc, maxBytes: 8),
          throwsA(isA<ResourceLimitError>()),
        );
      },
    );

    test(
      'runs the native conversion off the calling isolate (P1-14)',
      () async {
        // Statics are per isolate: if convert() ran the FFI call on this
        // isolate, the bindings singleton would exist here afterwards.
        OfficeOxideBindings.debugReset();
        final bytes = await File('${fixtures.path}/sample.doc').readAsBytes();
        final out = await LegacyConverter().convert(bytes, OfficeFormat.doc);
        expect(out.sublist(0, 2), [0x50, 0x4B]);
        expect(
          OfficeOxideBindings.debugHasInstance,
          isFalse,
          reason: 'native convert must not run on the UI isolate',
        );
      },
      skip: skipNoNative,
    );

    test(
      'native failure inside the worker maps to CorruptDocumentError',
      () async {
        // Valid CFB magic, but nothing after it.
        final bad = Uint8List(512)
          ..setAll(0, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);
        await expectLater(
          LegacyConverter().convert(bad, OfficeFormat.doc),
          throwsA(isA<CorruptDocumentError>()),
        );
      },
      skip: skipNoNative,
    );

    test('temp workspace is removed after convert', () async {
      final root = await Directory.systemTemp.createTemp('ov_convert_test_');
      addTearDown(() => root.delete(recursive: true));
      final bytes = await File('${fixtures.path}/sample.xls').readAsBytes();
      await LegacyConverter(tempRoot: root).convert(bytes, OfficeFormat.xls);
      expect(root.listSync(), isEmpty);
    }, skip: skipNoNative);
  });

  group('ConvertOfficeEngine.supports', () {
    test('legacy only, not web', () {
      final e = ConvertOfficeEngine();
      expect(e.id, 'convert');
      expect(e.supports(OfficeFormat.doc), isTrue);
      expect(e.supports(OfficeFormat.xls), isTrue);
      expect(e.supports(OfficeFormat.ppt), isTrue);
      expect(e.supports(OfficeFormat.docx), isFalse);
      expect(e.supports(OfficeFormat.xlsx), isFalse);
    });
  });

  group('ConvertOfficeEngine.open messaging', () {
    test('supports legacy formats even when the native lib is absent', () {
      expect(ConvertOfficeEngine().supports(OfficeFormat.doc), isTrue);
    });

    test('missing native library is EngineUnavailableError', () async {
      final e = ConvertOfficeEngine();
      await expectLater(
        e.open(
          DocumentSource.bytes(
            Uint8List.fromList([
              0xD0,
              0xCF,
              0x11,
              0xE0,
              0xA1,
              0xB1,
              0x1A,
              0xE1,
            ]),
            fileName: 'a.doc',
          ),
        ),
        throwsA(isA<EngineUnavailableError>()),
      );
    }, skip: haveNative ? 'native library is present on this host' : null);
  });

  group('convert → Dart tiles', () {
    for (final entry in [
      ('sample.doc', OfficeFormat.doc, PartKind.page),
      ('sample.xls', OfficeFormat.xls, PartKind.sheet),
      ('sample.ppt', OfficeFormat.ppt, PartKind.slide),
    ]) {
      final (name, format, kind) = entry;
      test('$name converts and tiles', () async {
        final file = File('${fixtures.path}/$name');
        expect(file.existsSync(), isTrue, reason: name);

        final engine = ConvertOfficeEngine(ooxmlEngine: DartOfficeEngine());
        final handle = await engine.open(
          DocumentSource.bytes(await file.readAsBytes(), fileName: name),
        );
        addTearDown(handle.close);

        expect(handle.parts, isNotEmpty);
        expect(handle.parts.first.kind, kind);

        final tile = await handle.renderTile(
          TileRequest(
            partIndex: 0,
            region: Rect.fromLTWH(
              0,
              0,
              handle.parts.first.size.width.clamp(1, 256),
              handle.parts.first.size.height.clamp(1, 256),
            ),
            scale: 1.0,
          ),
        );
        expect(tile.width, greaterThan(0));
        expect(tile.height, greaterThan(0));
        expect(tile.rgba.length, tile.width * tile.height * 4);
      }, skip: skipNoNative);
    }
  });
}
