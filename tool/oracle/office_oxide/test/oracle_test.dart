// Oracle tests. The conversion tests need the Office Oxide native library
// (the committed macOS arm64 prebuild, or OFFICE_OXIDE_LIB) and are skipped
// elsewhere. Run on macOS:   dart test
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:office_oxide_oracle/office_oxide_oracle.dart';
import 'package:test/test.dart';

void main() {
  final fixtures = Directory('../../../test/fixtures/legacy');
  final haveNative = () {
    try {
      return OfficeOxideBindings.isAvailable;
    } on Object {
      return false;
    }
  }();
  final String? skipNoNative = haveNative
      ? null
      : 'Office Oxide native library is not available on this host';

  group('LegacyFormat', () {
    test('maps names and extensions', () {
      expect(LegacyFormat.fromName('a.DOC'), LegacyFormat.doc);
      expect(LegacyFormat.fromName('dir/b.xls'), LegacyFormat.xls);
      expect(LegacyFormat.fromName('c.ppt'), LegacyFormat.ppt);
      expect(LegacyFormat.fromName('c.pptx'), isNull);
      expect(LegacyFormat.doc.targetExtension, 'docx');
    });
  });

  group('LegacyConverter', () {
    test('rejects non-OLE bytes', () async {
      await expectLater(
        LegacyConverter().convert(
          Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
          LegacyFormat.doc,
        ),
        throwsA(isA<LegacyConvertException>()),
      );
    });

    test(
      'rejects oversized input before touching the native library',
      () async {
        await expectLater(
          LegacyConverter().convert(
            Uint8List(64),
            LegacyFormat.doc,
            maxBytes: 8,
          ),
          throwsA(isA<LegacyConvertException>()),
        );
      },
    );

    test('runs the native conversion off the calling isolate', () async {
      // Statics are per isolate: if convert() ran the FFI call on this
      // isolate, the bindings singleton would exist here afterwards.
      OfficeOxideBindings.debugReset();
      final bytes = await File('${fixtures.path}/sample.doc').readAsBytes();
      final out = await LegacyConverter().convert(bytes, LegacyFormat.doc);
      expect(out.sublist(0, 2), [0x50, 0x4B]);
      expect(
        OfficeOxideBindings.debugHasInstance,
        isFalse,
        reason: 'native convert must not run on the calling isolate',
      );
    }, skip: skipNoNative);

    test(
      'native failure inside the worker is a LegacyConvertException',
      () async {
        // Valid CFB magic, but nothing after it.
        final bad = Uint8List(512)
          ..setAll(0, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);
        await expectLater(
          LegacyConverter().convert(bad, LegacyFormat.doc),
          throwsA(isA<LegacyConvertException>()),
        );
      },
      skip: skipNoNative,
    );

    test('temp workspace is removed after convert', () async {
      final root = await Directory.systemTemp.createTemp('oracle_test_');
      addTearDown(() => root.delete(recursive: true));
      final bytes = await File('${fixtures.path}/sample.xls').readAsBytes();
      await LegacyConverter(tempRoot: root).convert(bytes, LegacyFormat.xls);
      expect(root.listSync(), isEmpty);
    }, skip: skipNoNative);

    for (final (name, format) in [
      ('sample.doc', LegacyFormat.doc),
      ('sample.xls', LegacyFormat.xls),
      ('sample.ppt', LegacyFormat.ppt),
    ]) {
      test('$name converts to a ${format.targetExtension} zip', () async {
        final bytes = await File('${fixtures.path}/$name').readAsBytes();
        final out = await LegacyConverter().convert(bytes, format);
        expect(out.length, greaterThan(100));
        expect(out.sublist(0, 2), [0x50, 0x4B]);
      }, skip: skipNoNative);
    }
  });

  group('dumpXlsx', () {
    for (final (fixture, expected) in [
      ('sample.xls', 'sample.xls.json'),
      ('synthetic/basic.xls', 'synthetic_basic.xls.json'),
      ('synthetic/large_sst.xls', 'synthetic_large_sst.xls.json'),
    ]) {
      test('$fixture reproduces the committed expected JSON', () async {
        final bytes = await File('${fixtures.path}/$fixture').readAsBytes();
        final xlsx = await LegacyConverter().convert(bytes, LegacyFormat.xls);
        final json = const JsonEncoder.withIndent('  ').convert(dumpXlsx(xlsx));
        final committed = await File('${fixtures.path}/expected/$expected')
            .readAsString();
        expect('$json\n', committed);
      }, skip: skipNoNative);
    }

    test('sample.xls dump has the three sheets and typed cells', () async {
      final bytes = await File('${fixtures.path}/sample.xls').readAsBytes();
      final xlsx = await LegacyConverter().convert(bytes, LegacyFormat.xls);
      final dump = dumpXlsx(xlsx);
      final sheets = (dump['sheets']! as List).cast<Map<String, Object?>>();
      expect(sheets.map((s) => s['name']), [
        'First Sheet',
        'Sheet Number 2',
        'Sheet3',
      ]);
      final cells = (sheets[1]['cells']! as Map).cast<String, Object?>();
      expect(cells['D7'], containsPair('value', '13'));
      expect(cells['A6'], containsPair('kind', 'str'));
    }, skip: skipNoNative);
  });
}
