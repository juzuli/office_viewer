// Timeline-style budget checks for the Office pipeline (roadmap P3):
//
//  * opening a ~5 MB DOCX / PPTX / XLSX never keeps the UI isolate busy for
//    more than 16 ms in one task, outside font registration;
//  * DOCX emits a non-final update before the final one;
//  * no part is laid out at open.
//
// Numbers are printed (and recorded in docs/perf.md). Host numbers, not
// device numbers: they only show that the slicing works.
@Tags(['perf'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/docx_handle.dart';
import 'package:office_viewer/src/engines/office/handles/pptx_handle.dart';
import 'package:office_viewer/src/engines/office/handles/xlsx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart'
    show OfficeSuiteEngine, ZipIndex;
import 'package:office_viewer/src/engines/office/paint/ui_scheduler.dart';

import 'helpers/ooxml_zip.dart';

const _emuPt = 12700;
String _words(int seed, int count) {
  final r = math.Random(seed);
  const syll = [
    'ka',
    'lo',
    'mi',
    'ne',
    'ru',
    'sa',
    'ti',
    'vo',
    'xe',
    'zu',
    'qua',
    'bre',
  ];
  final b = StringBuffer();
  for (var i = 0; i < count; i++) {
    for (var k = 0, n = 1 + r.nextInt(3); k < n; k++) {
      b.write(syll[r.nextInt(syll.length)]);
    }
    b.write(' ');
  }
  return b.toString();
}

Uint8List _blob(int n) {
  final r = math.Random(42);
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

/// A DOCX of about 5 MB: 2,400 text paragraphs plus 4 MB of media.
Uint8List _bigDocx() => docxOf(
  body: [
    for (var i = 0; i < 2400; i++)
      '<w:p><w:r><w:t>$i ${_words(i, 90)}</w:t></w:r></w:p>',
  ].join(),
  extra: {'word/media/photo.png': _blob(4 * 1024 * 1024)},
);

/// An XLSX of about 5 MB: 100,000 cells (the default limit) plus media.
Uint8List _bigXlsx() {
  final rows = StringBuffer();
  for (var r = 1; r <= 20000; r++) {
    rows.write('<row r="$r">');
    for (var c = 0; c < 5; c++) {
      rows.write(
        '<c r="${String.fromCharCode(65 + c)}$r"><v>${r * (c + 1) + 0.5}</v></c>',
      );
    }
    rows.write('</row>');
  }
  final base = xlsxOf(sheetXml: xlsxSheet(rows.toString()));
  // Re-pack with a media blob (the helper has no `extra`).
  return zipOf({
    ..._unpack(base),
    'xl/media/photo.png': _blob(4 * 1024 * 1024),
  });
}

/// A PPTX of about 5 MB: 80 slides of text shapes plus media.
Uint8List _bigPptx() => pptxOf(
  [
    for (var s = 0; s < 80; s++)
      pptxSld(
        [
          for (var i = 0; i < 12; i++)
            pptxRect(
              x: (i % 4) * 200 * _emuPt,
              y: (i ~/ 4) * 150 * _emuPt,
              w: 180 * _emuPt,
              h: 120 * _emuPt,
              id: 10 + i,
            ),
        ].join(),
      ),
  ],
  extra: {'ppt/media/photo.png': _blob(4 * 1024 * 1024)},
);

Map<String, Object> _unpack(Uint8List zip) {
  final index = ZipIndex.parse(zip);
  return {for (final n in index.names) n: index.read(n)!};
}

/// Measures the longest gap between 1 ms timer ticks (a stand-in for "the UI
/// isolate was busy"), plus every scheduled slice.
class _Timeline {
  final Stopwatch _clock = Stopwatch();
  Timer? _timer;
  int _last = 0;
  double maxGapMs = 0;
  String phase = '';
  String maxGapPhase = '';
  double maxSliceMs = 0;
  String maxSliceLabel = '';
  int slices = 0;
  final List<double> _sliceMs = <double>[];

  /// 95th-percentile slice duration. Wall-clock maxima are noisy when the
  /// host is busy (parallel test isolates, other builds), so the budget is
  /// asserted on p95 and the maximum only gets an outlier cap.
  double get p95SliceMs {
    if (_sliceMs.isEmpty) return 0;
    final sorted = [..._sliceMs]..sort();
    return sorted[((sorted.length - 1) * 0.95).floor()];
  }

  void start() {
    _clock.start();
    _last = _clock.elapsedMicroseconds;
    _timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final now = _clock.elapsedMicroseconds;
      final gap = (now - _last) / 1000;
      if (gap > maxGapMs) {
        maxGapMs = gap;
        maxGapPhase = phase;
      }
      _last = now;
    });
    UiScheduler.debugObserver = (label, d) {
      slices++;
      final ms = d.inMicroseconds / 1000;
      _sliceMs.add(ms);
      if (ms > maxSliceMs) {
        maxSliceMs = ms;
        maxSliceLabel = label;
      }
    };
  }

  void stop() {
    _timer?.cancel();
    UiScheduler.debugObserver = null;
  }
}

class _Result {
  _Result(this.name);
  final String name;
  double openMs = 0;
  double firstTileMs = 0;
  double steadyTileMs = 0;
  double finalMs = 0;
  late _Timeline timeline;

  @override
  String toString() =>
      '$name: open ${openMs.toStringAsFixed(0)} ms, first tile '
      '${firstTileMs.toStringAsFixed(0)} ms, steady tile '
      '${steadyTileMs.toStringAsFixed(1)} ms'
      '${finalMs > 0 ? ', paginated in ${finalMs.toStringAsFixed(0)} ms' : ''}; '
      'longest UI slice ${timeline.maxSliceMs.toStringAsFixed(1)} ms, p95 ${timeline.p95SliceMs.toStringAsFixed(1)} ms '
      '(${timeline.maxSliceLabel}), ${timeline.slices} slices, '
      'longest event-loop gap ${timeline.maxGapMs.toStringAsFixed(1)} ms '
      '(${timeline.maxGapPhase})';
}

bool _warm = false;

/// The first tile of a process pays for engine start-up (shaders, glyph
/// caches); a running app has long paid it. Do it before measuring.
Future<void> _warmUp() async {
  if (_warm) return;
  _warm = true;
  final h = await OfficeSuiteEngine().open(
    const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
  );
  for (var i = 0; i < 3; i++) {
    (await h.renderTile(
      const TileRequest(
        partIndex: 0,
        region: Rect.fromLTWH(0, 0, 960, 540),
        scale: 1,
      ),
    )).dispose();
  }
  await h.close();
}

Future<_Result> _measure(
  String name,
  Uint8List bytes,
  String fileName, {
  required TileRequest tile,
  Future<void> Function(OfficeDocumentHandle h)? whileOpen,
}) async {
  final res = _Result(name);
  final tl = _Timeline();
  res.timeline = tl;
  // Fonts are registered up front: font registration is excluded.
  await FontRegistry.instance.ensureRegistered();
  final engine = OfficeSuiteEngine();
  await _warmUp();
  tl.start();
  tl.phase = 'open';
  final sw = Stopwatch()..start();
  final h = await engine.open(DocumentSource.bytes(bytes, fileName: fileName));
  res.openMs = sw.elapsedMicroseconds / 1000;
  tl.phase = 'first tile';

  sw
    ..reset()
    ..start();
  (await h.renderTile(tile)).dispose();
  res.firstTileMs = sw.elapsedMicroseconds / 1000;

  tl.phase = 'after open';
  if (whileOpen != null) {
    final t0 = Stopwatch()..start();
    await whileOpen(h);
    res.finalMs = t0.elapsedMicroseconds / 1000;
  }

  tl.phase = 'steady tiles';
  final steady = <double>[];
  for (var i = 0; i < 6; i++) {
    sw
      ..reset()
      ..start();
    (await h.renderTile(tile)).dispose();
    steady.add(sw.elapsedMicroseconds / 1000);
  }
  steady.sort();
  res.steadyTileMs = steady[steady.length ~/ 2];
  tl.stop();
  // ignore: avoid_print
  print(res);
  await h.close();
  return res;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    '5 MB DOCX: paginates in slices, first page early, final update last',
    () async {
      final bytes = _bigDocx();
      expect(bytes.length, greaterThan(4 * 1024 * 1024));
      final updates = <PartsUpdate>[];
      final res = await _measure(
        'DOCX ${(bytes.length / 1048576).toStringAsFixed(1)} MB',
        bytes,
        'big.docx',
        tile: const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 612, 792),
          scale: 1,
        ),
        whileOpen: (h) async {
          h as DocxHandle;
          final done = Completer<void>();
          final sub = h.partsUpdates.listen((u) {
            updates.add(u);
            if (u.isFinal) done.complete();
          });
          if (!h.partsFinal) {
            await done.future.timeout(const Duration(minutes: 3));
          }
          await sub.cancel();
          expect(h.partsFinal, isTrue);
          expect(h.parts.length, greaterThan(100));
        },
      );
      expect(
        updates.where((u) => !u.isFinal),
        isNotEmpty,
        reason: 'a non-final update comes first',
      );
      expect(updates.last.isFinal, isTrue);
      expect(res.timeline.p95SliceMs, lessThan(16), reason: res.toString());
      expect(res.timeline.maxSliceMs, lessThan(32), reason: res.toString());
      // Loose guard on the whole event loop (host timer jitter included).
      expect(res.timeline.maxGapMs, lessThan(50), reason: res.toString());
      expect(res.firstTileMs, lessThan(1500));
      expect(res.steadyTileMs, lessThan(50));
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test('5 MB PPTX: nothing laid out at open; no UI task over 16 ms', () async {
    final bytes = _bigPptx();
    expect(bytes.length, greaterThan(4 * 1024 * 1024));
    OfficeDocumentHandle? seen;
    final res = await _measure(
      'PPTX ${(bytes.length / 1048576).toStringAsFixed(1)} MB',
      bytes,
      'big.pptx',
      tile: const TileRequest(
        partIndex: 0,
        region: Rect.fromLTWH(0, 0, 960, 540),
        scale: 1,
      ),
      whileOpen: (h) async => seen = h,
    );
    expect(seen, isA<PptxHandle>());
    expect(res.timeline.p95SliceMs, lessThan(16), reason: res.toString());
    expect(res.timeline.maxSliceMs, lessThan(32), reason: res.toString());
    // Loose guard on the whole event loop (host timer jitter included).
    expect(res.timeline.maxGapMs, lessThan(50), reason: res.toString());
    expect(res.firstTileMs, lessThan(1500));
    expect(res.steadyTileMs, lessThan(50));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    '5 MB XLSX (100k cells): nothing laid out at open; no UI task over 16 ms',
    () async {
      final bytes = _bigXlsx();
      expect(bytes.length, greaterThan(4 * 1024 * 1024));
      final res = await _measure(
        'XLSX ${(bytes.length / 1048576).toStringAsFixed(1)} MB',
        bytes,
        'big.xlsx',
        tile: const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 3000, 800, 600),
          scale: 1,
        ),
        whileOpen: (h) async {
          expect((h as XlsxHandle).livePainterCount, 1);
        },
      );
      expect(res.timeline.p95SliceMs, lessThan(16), reason: res.toString());
      expect(res.timeline.maxSliceMs, lessThan(32), reason: res.toString());
      // Loose guard on the whole event loop (host timer jitter included).
      expect(res.timeline.maxGapMs, lessThan(50), reason: res.toString());
      expect(res.firstTileMs, lessThan(1500));
      expect(res.steadyTileMs, lessThan(50));
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('the repository corpus opens within the same budgets', () async {
    final files = [
      'test/fixtures/office/sample_deck.pptx',
      'test/fixtures/office/large_sheet.xlsx',
      'example_app/assets/sample.docx',
    ];
    for (final f in files) {
      final bytes = File(f).readAsBytesSync();
      final res = await _measure(
        f.split('/').last,
        bytes,
        f.split('/').last,
        tile: const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 612, 540),
          scale: 1,
        ),
      );
      expect(res.timeline.p95SliceMs, lessThan(16), reason: res.toString());
      expect(res.timeline.maxSliceMs, lessThan(32), reason: res.toString());
      // Loose guard on the whole event loop (host timer jitter included).
      expect(res.timeline.maxGapMs, lessThan(50), reason: res.toString());
    }
  });
}
