// The DOC reader through the Office engine: routing by content, progressive
// pagination, picture rendering through the synthesized image package, typed
// errors for unsupported/encrypted/damaged files.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/handles/docx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../../helpers/cfb_writer.dart';
import '../../helpers/png.dart';
import '../../helpers/tile_pixels.dart';
import 'doc_writer.dart';

Future<OfficeDocumentHandle> _open(Uint8List bytes, {String name = 'a.doc'}) =>
    OfficeSuiteEngine().open(DocumentSource.bytes(bytes, fileName: name));

Future<void> _final(OfficeDocumentHandle h) async {
  final dh = h as DocxHandle;
  await dh.whenFinal;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('sample.doc opens as DOC, paginates to two pages and renders', () async {
    final handle = await _open(
      File('test/fixtures/legacy/sample.doc').readAsBytesSync(),
      name: 'sample.doc',
    );
    addTearDown(handle.close);
    await _final(handle);
    expect(handle.format, OfficeFormat.doc);
    expect(handle.partsFinal, isTrue);
    expect(handle.parts, hasLength(2)); // the page break splits it
    final tile = await handle.renderTile(
      TileRequest(
        partIndex: 0,
        region: Offset.zero & handle.parts.first.size,
        scale: 1,
      ),
    );
    expect(await nonWhitePixels(tile), greaterThan(500));
    // A4 from the section properties.
    expect(handle.parts.first.size.width, closeTo(595.35, 0.01));
  });

  test('routing is by content: any extension opens a Word document', () async {
    final bytes = File('test/fixtures/legacy/sample.doc').readAsBytesSync();
    for (final name in ['x.doc', 'x.bin', 'x.docx']) {
      final h = await _open(bytes, name: name);
      expect(h.format, OfficeFormat.doc, reason: name);
      await h.close();
    }
  });

  test('an inline picture renders through the synthesized package', () async {
    final w = DocWriter();
    final loc = w.addPicture(
      solidPng(220, 20, 20, w: 8, h: 8),
      widthPt: 200,
      heightPt: 100,
    );
    w.main
      ..run('Above')
      ..endPara()
      ..run('\x01', chpx: grp([fSpec(), picLocation(loc)]))
      ..endPara();
    final handle = await _open(w.build());
    addTearDown(handle.close);
    await _final(handle);
    final tile = await handle.renderTile(
      TileRequest(
        partIndex: 0,
        region: Offset.zero & handle.parts.first.size,
        scale: 1,
      ),
    );
    final px = await pixelsOf(tile);
    var red = 0;
    for (var i = 0; i + 3 < px.length; i += 4) {
      if (px[i] > 180 && px[i + 1] < 60 && px[i + 2] < 60) red++;
    }
    // 200 x 100 pt picture, minus resampling at the edges.
    expect(red, greaterThan(15000));
  });

  test('tables, headers and page numbers paginate and render', () async {
    final w = DocWriter();
    for (var i = 0; i < 4; i++) {
      w.main.para('Paragraph $i with some text to fill the page.');
    }
    w.main.table(
      [
        ['a', 'b'],
        ['c', 'd'],
      ],
      boundaries: [0, 3000, 6000],
      tapExtra: grp([sprmTableBorders80(brc80(8, 1, 0))]),
    );
    w.header(0, HeaderKind.defaultFooter, (s) {
      s.run('Page ');
      s.run(
        '\x13 PAGE \x14'
        '1\x15',
      );
      s.endPara();
    });
    final handle = await _open(w.build());
    addTearDown(handle.close);
    await _final(handle);
    expect(handle.parts, hasLength(1));
    final tile = await handle.renderTile(
      TileRequest(
        partIndex: 0,
        region: Offset.zero & handle.parts.first.size,
        scale: 1,
      ),
    );
    expect(await nonWhitePixels(tile), greaterThan(1000));
  });

  group('typed errors through the engine', () {
    test('Word 6/95 is UnsupportedFormatError', () async {
      final w = DocWriter(nFib: 0x65);
      w.main.para('x');
      final b = w.buildStreams();
      // Word 6/95 documents carry a different magic; patch the FIB.
      b.word.buffer.asByteData().setUint16(0, 0xA5DC, Endian.little);
      final file = buildCfbFile({'WordDocument': b.word, '1Table': b.table});
      await expectLater(
        _open(file),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'message',
            contains('Word 6/95'),
          ),
        ),
      );
    });

    test('an encrypted document asks for a password', () async {
      final w = DocWriter()..extraFlags = 0x0100;
      w.main.para('x');
      await expectLater(
        _open(w.build()),
        throwsA(isA<PasswordRequiredError>()),
      );
    });

    test('an obfuscated (XOR) document is unsupported', () async {
      final w = DocWriter()..extraFlags = 0x0100 | 0x8000;
      w.main.para('x');
      await expectLater(
        _open(w.build()),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('a damaged document is CorruptDocumentError', () async {
      final good = DocWriter()..main.para('hello');
      final b = good.buildStreams();
      final truncated = buildCfbFile({
        'WordDocument': Uint8List.sublistView(b.word, 0, 100),
        '1Table': b.table,
      });
      await expectLater(_open(truncated), throwsA(isA<CorruptDocumentError>()));
      final noTable = buildCfbFile({'WordDocument': b.word});
      await expectLater(_open(noTable), throwsA(isA<CorruptDocumentError>()));
    });
  });
}
