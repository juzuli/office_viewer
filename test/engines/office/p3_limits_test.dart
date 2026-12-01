import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/paint/prepared_part.dart';
import 'package:office_viewer/src/engines/office/paint/prepared_part_cache.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/ooxml/xml/guarded_parse.dart';

import 'helpers/ooxml_zip.dart';

const _emuPt = 12700;

Future<Object?> _openError(
  Uint8List bytes,
  String name,
  ResourceLimits limits,
) async {
  try {
    await OfficeSuiteEngine(limits: limits)
        .open(DocumentSource.bytes(bytes, fileName: name));
  } catch (e) {
    return e;
  }
  return null;
}

Matcher _breach(String limit) => isA<ResourceLimitError>()
    .having((e) => e.limit, 'limit', limit)
    .having((e) => e.actual, 'actual', isNotNull)
    .having((e) => e.max, 'max', isNotNull);

Uint8List _randomBytes(int n, [int seed = 7]) {
  final r = math.Random(seed);
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

/// Overwrites the declared uncompressed size of the first central-directory
/// record (a lying header).
Uint8List _lieAboutSize(Uint8List zip, int declared) {
  final out = Uint8List.fromList(zip);
  final d = ByteData.sublistView(out);
  for (var i = 0; i + 46 < out.length; i++) {
    if (d.getUint32(i, Endian.little) == 0x02014b50) {
      d.setUint32(i + 24, declared, Endian.little);
      return out;
    }
  }
  throw StateError('no central directory');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('zip guards (one breach test per limit)', () {
    test('maxCompressedBytes: checked before the zip is read', () async {
      final bytes = docxOf(body: '<w:p><w:r><w:t>x</w:t></w:r></w:p>');
      final e = await _openError(
        bytes,
        'a.docx',
        ResourceLimits(maxCompressedBytes: bytes.length - 1),
      );
      expect(e, _breach('maxCompressedBytes'));
    });

    test('maxEntries', () async {
      final bytes = zipOf({for (var i = 0; i < 30; i++) 'p$i.txt': 'x'});
      final e = await _openError(
        bytes,
        'a.docx',
        const ResourceLimits(maxEntries: 10),
      );
      expect(e, _breach('maxEntries'));
    });

    test('maxUncompressedBytes: summed declared sizes at open', () async {
      final bytes = docxOf(
        body: '<w:p><w:r><w:t>${'abc ' * 400}</w:t></w:r></w:p>',
      );
      final e = await _openError(
        bytes,
        'a.docx',
        const ResourceLimits(maxUncompressedBytes: 1000),
      );
      expect(e, _breach('maxUncompressedBytes'));
    });

    test('maxCompressionRatio: whole package', () async {
      final bomb = zipOf({'zeros.bin': Uint8List(2 * 1024 * 1024)});
      final e = await _openError(
        bomb,
        'a.docx',
        const ResourceLimits(maxCompressionRatio: 50),
      );
      expect(e, _breach('maxCompressionRatio'));
    });

    test('per-entry ratio and size are checked BEFORE inflating', () {
      // One entry is a 1 MB zero bomb, the other incompressible: the package
      // average looks harmless, the single entry is not.
      final zip = ZipIndex.parse(
        zipOf({
          'bomb.xml': Uint8List(1024 * 1024),
          'noise.bin': _randomBytes(3 * 1024 * 1024),
        }),
        limits: const ResourceLimits(maxCompressionRatio: 100),
      );
      expect(zip.names, hasLength(2));
      expect(
        () => zip.read('bomb.xml'),
        throwsA(_breach('maxCompressionRatio')),
      );
      expect(zip.read('noise.bin'), isNotNull);
    });

    test('a header that lies about the size cannot balloon memory', () {
      final zip = ZipIndex.parse(
        _lieAboutSize(zipOf({'a.bin': Uint8List(100000)}), 10),
      );
      expect(() => zip.read('a.bin'), throwsA(isA<CorruptDocumentError>()));
    });
  });

  group('guarded XML', () {
    test('maxXmlDepth', () {
      final xml = '${'<a>' * 20}${'</a>' * 20}';
      expect(
        () => guardXmlBytes(
          Uint8List.fromList(xml.codeUnits),
          const ResourceLimits(maxXmlDepth: 10),
        ),
        throwsA(_breach('maxXmlDepth')),
      );
      guardXmlBytes(
        Uint8List.fromList(xml.codeUnits),
        const ResourceLimits(maxXmlDepth: 20),
      );
    });

    test('maxElementCount, comments/CDATA/self-closing are not elements', () {
      final flood = '<r>${'<c/>' * 50}</r>';
      expect(
        () => guardXmlBytes(
          Uint8List.fromList(flood.codeUnits),
          const ResourceLimits(maxElementCount: 40),
        ),
        throwsA(_breach('maxElementCount')),
      );
      const quiet = '<r><!-- <a><a><a> --><![CDATA[<b><b>]]><c a=">"/></r>';
      guardXmlBytes(
        Uint8List.fromList(quiet.codeUnits),
        const ResourceLimits(maxElementCount: 2, maxXmlDepth: 2),
      );
    });

    test('a deep part is rejected by the engine before parsing', () async {
      final deep = '${'<w:p>' * 40}${'</w:p>' * 40}';
      final bytes = docxOf(body: deep);
      final e = await _openError(
        bytes,
        'a.docx',
        const ResourceLimits(maxXmlDepth: 16),
      );
      expect(e, _breach('maxXmlDepth'));
      final flood = await _openError(
        docxOf(body: '<w:p/>' * 200),
        'a.docx',
        const ResourceLimits(maxElementCount: 100),
      );
      expect(flood, _breach('maxElementCount'));
    });
  });

  group('structure limits', () {
    test('maxSlideShapes', () async {
      final shapes = [
        for (var i = 0; i < 6; i++)
          pptxRect(x: 0, y: 0, w: _emuPt, h: _emuPt, id: 10 + i),
      ].join();
      final e = await _openError(
        pptxOf([pptxSld(shapes)]),
        'a.pptx',
        const ResourceLimits(maxSlideShapes: 5),
      );
      expect(e, _breach('maxSlideShapes'));
    });

    test('maxGroupNesting', () async {
      var xml = pptxRect(x: 0, y: 0, w: _emuPt, h: _emuPt);
      for (var i = 0; i < 5; i++) {
        xml = pptxGroup(xml, x: 0, y: 0, w: _emuPt * 100, h: _emuPt * 100);
      }
      final e = await _openError(
        pptxOf([pptxSld(xml)]),
        'a.pptx',
        const ResourceLimits(maxGroupNesting: 3),
      );
      expect(e, _breach('maxGroupNesting'));
    });

    test('maxMergedRanges', () async {
      final merges = [
        for (var i = 0; i < 6; i++)
          '<mergeCell ref="A${i * 2 + 1}:B${i * 2 + 2}"/>',
      ].join();
      final bytes = xlsxOf(
        sheetXml:
            '<worksheet xmlns="$xNs"><sheetData>'
            '<row r="1"><c r="A1"><v>1</v></c></row></sheetData>'
            '<mergeCells count="6">$merges</mergeCells></worksheet>',
      );
      final e = await _openError(
        bytes,
        'a.xlsx',
        const ResourceLimits(maxMergedRanges: 5),
      );
      expect(e, _breach('maxMergedRanges'));
    });

    test('maxTableCells in a worksheet', () async {
      final rows = [
        for (var r = 1; r <= 5; r++)
          '<row r="$r">${[for (var c = 0; c < 4; c++) '<c r="${String.fromCharCode(65 + c)}$r"><v>1</v></c>'].join()}</row>',
      ].join();
      final e = await _openError(
        xlsxOf(sheetXml: xlsxSheet(rows)),
        'a.xlsx',
        const ResourceLimits(maxTableCells: 19),
      );
      expect(e, _breach('maxTableCells'));
      expect(
        await _openError(
          xlsxOf(sheetXml: xlsxSheet(rows)),
          'a.xlsx',
          const ResourceLimits(maxTableCells: 20),
        ),
        isNull,
      );
    });

    test('maxTableCells in a document', () async {
      String row() =>
          '<w:tr>${'<w:tc><w:p><w:r><w:t>c</w:t></w:r></w:p></w:tc>' * 3}</w:tr>';
      final bytes = docxOf(
        body:
            '<w:tbl><w:tblGrid><w:gridCol w:w="2000"/></w:tblGrid>${row() * 4}</w:tbl>',
      );
      final e = await _openError(
        bytes,
        'a.docx',
        const ResourceLimits(maxTableCells: 11),
      );
      expect(e, _breach('maxTableCells'));
    });
  });

  group('cache budgets bound memory', () {
    test(
      'displayListCacheBytes: LRU evicts and disposes by estimated cost',
      () {
        final cache = PreparedPartCache(maxBytes: 1);
        final fonts = FontRegistry();
        PreparedPart make() =>
            PreparedPart(DisplayList.blankWhite(const Size(10, 10)), fonts);
        final a = cache.obtain(0, make);
        final b = cache.obtain(1, make);
        final c = cache.obtain(2, make);
        cache.recharge();
        // The budget is tiny: only the most recent part stays.
        expect(cache.length, 1);
        expect(cache.peek(2), same(c));
        expect(a.isDisposed, isTrue);
        expect(b.isDisposed, isTrue);
        // A part in use by a render is disposed only when unpinned.
        final d = cache.obtain(3, make)..pin();
        cache.recharge();
        expect(c.isDisposed, isTrue);
        cache.obtain(4, make);
        cache.recharge();
        expect(d.isDisposed, isFalse);
        d.unpin();
        expect(d.isDisposed, isTrue);
      },
    );

    test('the engine sizes the cache from ResourceLimits', () async {
      final h =
          await OfficeSuiteEngine(
                limits: const ResourceLimits(displayListCacheBytes: 12345),
              ).open(
                DocumentSource.bytes(
                  pptxOf([pptxSld(pptxRect(x: 0, y: 0, w: _emuPt, h: _emuPt))]),
                  fileName: 'a.pptx',
                ),
              )
              as OfficeSuiteHandle;
      expect(h.preparedParts.maxBytes, 12345);
      expect(
        h.images.limits.imageCacheBytes,
        ResourceLimits.defaults.imageCacheBytes,
      );
      await h.close();
    });
  });
}
