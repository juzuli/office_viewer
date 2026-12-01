import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/pptx_handle.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';

OpenJob _job(String path, {String? name}) => OpenJob(
  source: DocumentSource.file(path, fileName: name),
  limits: ResourceLimits.defaults,
  maxBytes: OpenOptions.defaultMaxBytes,
);

Future<OpenSuccess> _viaIsolate(OpenJob job) async {
  // The exact call the engine makes: only sendable data may come back.
  final out = await Isolate.run(() => runOpenPipeline(job));
  expect(out, isA<OpenSuccess>());
  return out as OpenSuccess;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('worker pipeline round trip', () {
    test('DOCX: the IR crosses the isolate boundary', () async {
      final r = await _viaIsolate(_job('example_app/assets/sample.docx'));
      expect(r.format, OfficeFormat.docx);
      expect(r.docx!.body, isNotEmpty);
      expect(r.families, isNotEmpty);
      expect(r.zip.names, isNotEmpty);
    });

    test('PPTX: slides are final sendable content', () async {
      final r = await _viaIsolate(
        _job('test/fixtures/office/sample_deck.pptx'),
      );
      expect(r.format, OfficeFormat.pptx);
      expect(r.slides, hasLength(8));
      final ops = r.slides![4].display.flat;
      expect(ops.whereType<ChartOp>(), hasLength(1));
      expect(ops.whereType<TextOp>(), isNotEmpty);
      expect(r.families, everyElement(isIn(BundledFonts.families)));
    });

    test('XLSX: sheets arrive as row-sorted indexes', () async {
      final r = await _viaIsolate(_job('example_app/assets/large_sheet.xlsx'));
      expect(r.format, OfficeFormat.xlsx);
      final idx = r.sheets!.first.sheet;
      expect(idx.cellCount, greaterThan(0));
      expect(idx.charts, hasLength(2));
      // Row-sorted, columns ascending within a row.
      for (var ri = 0; ri < idx.rowIds.length; ri++) {
        for (var k = idx.rowStart[ri] + 1; k < idx.rowStart[ri + 1]; k++) {
          expect(idx.cellCols[k], greaterThan(idx.cellCols[k - 1]));
        }
        if (ri > 0) expect(idx.rowIds[ri], greaterThan(idx.rowIds[ri - 1]));
      }
    });

    test('a FileSource is read inside the worker', () async {
      // The job holds only a path; the bytes never exist on this isolate.
      final r = await _viaIsolate(
        _job('test/fixtures/office/large_sheet.xlsx'),
      );
      expect(
        r.zip.bytes.length,
        File('test/fixtures/office/large_sheet.xlsx').lengthSync(),
      );
    });

    test('failures are typed data', () async {
      final bad = Directory.systemTemp.createTempSync('ov_pipe');
      addTearDown(() => bad.deleteSync(recursive: true));
      final f = File('${bad.path}/x.docx')..writeAsBytesSync([1, 2, 3, 4, 5]);
      final out = await Isolate.run(() => runOpenPipeline(_job(f.path)));
      expect(out, isA<OpenFailure>());
      expect((out as OpenFailure).toError(), isA<CorruptDocumentError>());
      final missing = await Isolate.run(
        () => runOpenPipeline(_job('${bad.path}/missing.docx')),
      );
      expect((missing as OpenFailure).toError(), isA<CorruptDocumentError>());
    });

    test('each zip is parsed exactly once per open', () async {
      for (final path in [
        'example_app/assets/sample.docx',
        'example_app/assets/large_sheet.xlsx',
        'test/fixtures/office/sample_deck.pptx',
      ]) {
        final before = ZipIndex.parseCount;
        final out = await runOpenPipeline(_job(path));
        expect(out, isA<OpenSuccess>());
        expect(ZipIndex.parseCount - before, 1, reason: path);
      }
    });
  });

  group('lazy layout', () {
    test(
      'PPTX and XLSX parts are final at open and laid out on request',
      () async {
        final engine = OfficeSuiteEngine();
        final deck = await engine.open(
          const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
        ) as PptxHandle;
        expect(deck.preparedParts.length, 0);
        var laidOut = 0;
        for (var i = 0; i < deck.parts.length; i++) {
          final p = deck.preparedPartOrNull(i);
          laidOut += p?.laidOutCount ?? 0;
        }
        expect(laidOut, 0, reason: 'nothing is laid out at open');
        final tile = await deck.renderTile(
          const TileRequest(
            partIndex: 0,
            region: Rect.fromLTWH(0, 0, 960, 540),
            scale: 0.5,
          ),
        );
        tile.dispose();
        expect(deck.preparedPartOrNull(0)!.laidOutCount, greaterThan(0));
        expect(
          deck.preparedPartOrNull(3),
          isNull,
          reason: 'untouched slides stay unprepared',
        );
        await deck.close();

        final sheet = await engine.open(
          const DocumentSource.file('test/fixtures/office/large_sheet.xlsx'),
        ) as XlsxHandle;
        expect(sheet.livePainterCount, 0);
        (await sheet.renderTile(
          const TileRequest(
            partIndex: 0,
            region: Rect.fromLTWH(0, 0, 300, 200),
            scale: 1,
          ),
        )).dispose();
        expect(sheet.livePainterCount, 1);
        await sheet.close();
      },
    );

    test('charts are parsed once (in the worker), never per tile', () async {
      // Inline run so the counter is visible: one chart, one parse.
      final before = ChartModel.debugParseCount;
      final out = await runOpenPipeline(
        _job('test/fixtures/office/sample_deck.pptx'),
      );
      expect(out, isA<OpenSuccess>());
      expect(ChartModel.debugParseCount - before, 1);

      // The engine parses in its worker; the UI isolate never parses again,
      // however many tiles it renders.
      final afterPipeline = ChartModel.debugParseCount;
      final h = await OfficeSuiteEngine().open(
        const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
      );
      for (var i = 0; i < 3; i++) {
        (await h.renderTile(
          TileRequest(
            partIndex: 4,
            region: Rect.fromLTWH(i * 10.0, 0, 400, 300),
            scale: 1,
          ),
        )).dispose();
      }
      expect(ChartModel.debugParseCount, afterPipeline);
      await h.close();
    });
  });

  group('tiles', () {
    test('at most two renders run at once; tiles are ImageTiles', () async {
      final h = await OfficeSuiteEngine().open(
        const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
      ) as PptxHandle;
      expect(h.maxConcurrentRenders, 2);
      final tiles = await Future.wait([
        for (var i = 0; i < 8; i++)
          h.renderTile(
            TileRequest(
              partIndex: i % h.parts.length,
              region: const Rect.fromLTWH(0, 0, 480, 270),
              scale: 0.5,
            ),
          ),
      ]);
      expect(h.renderer.peakConcurrency, lessThanOrEqualTo(2));
      for (final t in tiles) {
        expect(t, isA<ImageTile>());
        t.dispose();
      }
      await h.close();
    });

    test('a cancelled render throws and leaks nothing', () async {
      final h = await OfficeSuiteEngine().open(
        const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
      );
      final source = CancellationSource();
      final f = h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 100, 100),
          scale: 1,
        ),
        cancel: source.token,
      );
      source.cancel();
      await expectLater(f, throwsA(isA<OperationCancelledException>()));
      await h.close();
    });
  });
}
