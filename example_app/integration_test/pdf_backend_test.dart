// Device tests for the native PDF render backends (Android PdfRenderer, Apple
// CoreGraphics). Run on an emulator or on macOS:
//
//   cd example_app
//   flutter test integration_test/pdf_backend_test.dart -d <emulator-id|macos>
//
// The corpus is test/fixtures/pdf/corpus (bundled through the
// assets/pdf_corpus symlink); sample.pdf is the bundled example.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/backend/native_backend.dart';
import 'package:office_viewer/src/engines/pdf/backend/pdf_backend.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';
import 'package:office_viewer/src/engines/pdf/pdf_structure.dart';

const _corpus = 'assets/pdf_corpus';

/// Files the OS renderers are not required to open (the xref is truncated).
const _mayFailToOpen = {'synth_repair_truncated.pdf'};

/// Every PDF in test/fixtures/pdf/corpus (keep in sync with that folder).
const _corpusFiles = [
  'chrome_cjk.pdf',
  'chrome_images.pdf',
  'chrome_landscape_a4.pdf',
  'chrome_links.pdf',
  'chrome_links_tagged_outline.pdf',
  'chrome_long_60p.pdf',
  'chrome_mixed_sizes.pdf',
  'chrome_multipage.pdf',
  'chrome_single_tiny.pdf',
  'chrome_symbols.pdf',
  'chrome_tables.pdf',
  'pdfkit_cropbox.pdf',
  'pdfkit_encrypted_cjk.pdf',
  'pdfkit_encrypted_owner_only.pdf',
  'pdfkit_encrypted_user.pdf',
  'pdfkit_rotated.pdf',
  'pdfkit_roundtrip_links.pdf',
  'quartz_encrypted_rc4_128.pdf',
  'quartz_encrypted_rc4_40.pdf',
  'quartz_mixed_boxes.pdf',
  'quartz_single_a4.pdf',
  'synth_hybrid_xrefstm.pdf',
  'synth_incremental_addpage.pdf',
  'synth_incremental_chain3.pdf',
  'synth_incremental_xrefstream.pdf',
  'synth_indirect_box_odd_rotate.pdf',
  'synth_junk_prefix.pdf',
  'synth_nested_tree_classic.pdf',
  'synth_nested_tree_objstm.pdf',
  'synth_objstm_pages.pdf',
  'synth_repair_bad_startxref.pdf',
  'synth_repair_truncated.pdf',
  'synth_xrefstream_basic.pdf',
  'synth_xrefstream_predictor.pdf',
];

late Map<String, dynamic> _expected;
late PdfEngine _engine;
late NativePdfBackend _backend;
late PdfBackendCapabilities _caps;
late Directory _tmp;

const bool _perfStrict = bool.fromEnvironment('PERF_STRICT');

bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

Future<Uint8List> _asset(String name) async {
  final data = await rootBundle.load(
    name.contains('/') ? name : '$_corpus/$name',
  );
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Future<OfficeDocumentHandle> _openBytes(Uint8List bytes, {String? password}) =>
    _engine.open(
      DocumentSource.bytes(bytes, fileName: 'x.pdf'),
      options: OpenOptions(password: password),
    );

Future<OfficeDocumentHandle> _openCorpus(
  String name, {
  String? password,
}) async => _openBytes(await _asset(name), password: password);

/// Renders the whole of [part] at [scale] and returns the tile.
Future<PixelTile> _renderPage(
  OfficeDocumentHandle h,
  int part,
  double scale,
) async {
  final size = h.parts[part].size;
  final tile = await h.renderTile(
    TileRequest(
      partIndex: part,
      region: ui.Rect.fromLTWH(0, 0, size.width, size.height),
      scale: scale,
    ),
  ) as PixelTile;
  return tile;
}

int _luma(Uint8List p, int i) {
  // Channel order differs (RGBA vs BGRA) but red and blue weigh the same
  // enough for an ink test; use the green channel plus both outer ones.
  return (p[i] + p[i + 1] * 2 + p[i + 2]) ~/ 4;
}

/// Fraction of pixels that are not (nearly) white, in `[x0,x1) x [y0,y1)`.
double _ink(PixelTile t, {int x0 = 0, int y0 = 0, int? x1, int? y1}) {
  x1 ??= t.width;
  y1 ??= t.height;
  var n = 0;
  var total = 0;
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      total++;
      if (_luma(t.pixels, y * t.rowBytes + x * 4) < 235) n++;
    }
  }
  return total == 0 ? 0 : n / total;
}

/// Mean absolute difference over the colour channels of two same-size tiles.
double _meanDiff(PixelTile a, PixelTile b) {
  expect(b.width, a.width);
  expect(b.height, a.height);
  var sum = 0;
  for (var y = 0; y < a.height; y++) {
    for (var x = 0; x < a.width; x++) {
      final i = y * a.rowBytes + x * 4;
      final j = y * b.rowBytes + x * 4;
      for (var c = 0; c < 3; c++) {
        sum += (a.pixels[i + c] - b.pixels[j + c]).abs();
      }
    }
  }
  return sum / (a.width * a.height * 3);
}

/// Copies the `w x h` region at `(x, y)` of [t] into a new tile.
PixelTile _crop(PixelTile t, int x, int y, int w, int h) {
  final out = Uint8List(w * h * 4);
  for (var r = 0; r < h; r++) {
    out.setRange(
      r * w * 4,
      (r + 1) * w * 4,
      t.pixels,
      (y + r) * t.rowBytes + x * 4,
    );
  }
  return PixelTile(pixels: out, width: w, height: h, format: t.format);
}

/// Rotates [t] clockwise by [degrees] (0, 90, 180 or 270).
PixelTile _rotate(PixelTile t, int degrees) {
  final w = t.width, h = t.height;
  final swap = degrees == 90 || degrees == 270;
  final ow = swap ? h : w, oh = swap ? w : h;
  final out = Uint8List(ow * oh * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final (int ox, int oy) = switch (degrees) {
        90 => (h - 1 - y, x),
        180 => (w - 1 - x, h - 1 - y),
        270 => (y, w - 1 - x),
        _ => (x, y),
      };
      out.setRange(
        (oy * ow + ox) * 4,
        (oy * ow + ox) * 4 + 4,
        t.pixels,
        y * t.rowBytes + x * 4,
      );
    }
  }
  return PixelTile(pixels: out, width: ow, height: oh, format: t.format);
}

double _percentile(List<double> sorted, double p) =>
    sorted[((sorted.length - 1) * p).round()];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _expected = jsonDecode(
      utf8.decode(await _asset('expected_structure.json')),
    ) as Map<String, dynamic>;
    _backend = NativePdfBackend();
    // Backend only: no Dart layer, so every PDF is render-only here. The
    // structure layer is covered by pdf_dartpdf_test.dart.
    _engine = PdfEngine(
      backend: _backend,
      structure: PdfStructureProvider.none,
    );
    _caps = await _backend.capabilities();
    _tmp = await Directory.systemTemp.createTemp('pdf_backend_test');
    debugPrint(
      'PDFBACKEND platform=${_caps.platform} nativePassword='
      '${_caps.supportsNativePassword} concurrency=${_caps.maxConcurrentRenders} '
      'os=${Platform.operatingSystemVersion}',
    );
  });

  tearDownAll(() async {
    try {
      await _tmp.delete(recursive: true);
    } catch (_) {}
  });

  group('capabilities', () {
    test('platform backend identity', () {
      expect(_caps.maxConcurrentRenders, _isAndroid ? 2 : 3);
      expect(
        _caps.pixelFormat,
        _isAndroid ? TilePixelFormat.rgba8888 : TilePixelFormat.bgra8888,
      );
      expect(_engine.isAvailable, isTrue);
    });

    test('the default engine uses the native backend', () async {
      final e = PdfEngine();
      final h = await e.open(
        DocumentSource.bytes(await _asset('assets/sample.pdf')),
      );
      addTearDown(h.close);
      expect(h.parts, isNotEmpty);
    });
  });

  group('sample.pdf', () {
    test('opens from bytes and from a path, renders at 1x/2x/3x', () async {
      final bytes = await _asset('assets/sample.pdf');
      final file = File('${_tmp.path}/sample.pdf')..writeAsBytesSync(bytes);

      final fromBytes = await _openBytes(bytes);
      final fromPath = await _engine.open(DocumentSource.file(file.path));
      addTearDown(fromBytes.close);
      addTearDown(fromPath.close);
      expect(fromPath.parts.length, fromBytes.parts.length);
      expect(fromPath.parts.first.size, fromBytes.parts.first.size);

      for (final scale in [1.0, 2.0, 3.0]) {
        final size = fromBytes.parts.first.size;
        final region = ui.Rect.fromLTWH(
          0,
          0,
          math.min(512 / scale, size.width),
          math.min(512 / scale, size.height),
        );
        final a = await fromBytes.renderTile(
          TileRequest(partIndex: 0, region: region, scale: scale),
        ) as PixelTile;
        final b = await fromPath.renderTile(
          TileRequest(partIndex: 0, region: region, scale: scale),
        ) as PixelTile;
        expect(a.width, (region.width * scale).ceil());
        expect(a.height, (region.height * scale).ceil());
        expect(a.pixels.length, greaterThanOrEqualTo(a.rowBytes * a.height));
        expect(a.format, _caps.pixelFormat);
        // The tile is opaque (an opaque white page) and has content.
        expect(a.pixels[3], 255);
        expect(_ink(a), greaterThan(0.0005), reason: 'blank at ${scale}x');
        expect(_meanDiff(a, b), lessThan(0.5), reason: 'bytes vs path');

        // toImage uploads without a Dart pixel loop.
        final image = await a.toImage();
        expect(image.width, a.width);
        expect(image.height, a.height);
        image.dispose();
      }
    });

    test('every page renders non-blank', () async {
      final h = await _openCorpus('assets/sample.pdf');
      addTearDown(h.close);
      for (var i = 0; i < math.min(h.parts.length, 12); i++) {
        final t = await _renderPage(h, i, 0.5);
        expect(t.width, greaterThan(0));
        expect(_ink(t), greaterThan(0.0), reason: 'page $i of sample.pdf');
      }
    });
  });

  group('corpus', () {
    const names = _corpusFiles;

    for (final name in names) {
      test('$name: page count, sizes and a first tile', () async {
        final exp = _expected[name] as Map<String, dynamic>;
        final encrypted = exp['encrypted'] == true;
        final ownerOnly = exp['owner_only'] == true;
        final password = exp['password'] as String?;

        OfficeDocumentHandle h;
        try {
          if (encrypted && (!ownerOnly || !_caps.supportsNativePassword)) {
            if (_caps.supportsNativePassword) {
              h = await _openCorpus(name, password: password);
            } else {
              await expectLater(
                _openCorpus(name),
                throwsA(isA<PasswordRequiredError>()),
              );
              return;
            }
          } else {
            h = await _openCorpus(name);
          }
        } on OfficeError catch (e) {
          if (_mayFailToOpen.contains(name)) {
            expect(e, isA<CorruptDocumentError>());
            return;
          }
          rethrow;
        }
        addTearDown(h.close);

        final boxes = (exp['mediaBoxes'] as List).cast<List<dynamic>>();
        final rotations = (exp['rotations'] as List).cast<int>();
        expect(h.parts, hasLength(exp['pages'] as int));
        // Android reports whole points; Apple exact.
        final tol = _isAndroid ? 1.01 : 0.02;
        final hasCropBox = name == 'pdfkit_cropbox.pdf';
        for (var i = 0; i < h.parts.length; i++) {
          final b = boxes[i].cast<num>();
          var w = (b[2] - b[0]).toDouble(), ht = (b[3] - b[1]).toDouble();
          if (rotations[i] == 90 || rotations[i] == 270) {
            (w, ht) = (ht, w);
          }
          final s = h.parts[i].size;
          if (hasCropBox) {
            expect(s.width, lessThanOrEqualTo(w + tol));
            expect(s.height, lessThanOrEqualTo(ht + tol));
          } else {
            expect(s.width, closeTo(w, tol), reason: '$name page $i width');
            expect(s.height, closeTo(ht, tol), reason: '$name page $i height');
          }
        }

        // The first tile of the first page: right size, valid pixels.
        final t = await _renderPage(h, 0, 0.5);
        final s0 = h.parts.first.size;
        expect(t.width, (s0.width * 0.5).ceil());
        expect(t.height, (s0.height * 0.5).ceil());
        expect(t.pixels[3], 255);
      });
    }

    test('first page of every readable file has ink', () async {
      for (final name in names) {
        final exp = _expected[name] as Map<String, dynamic>;
        if (exp['encrypted'] == true || _mayFailToOpen.contains(name)) continue;
        final h = await _openCorpus(name);
        final t = await _renderPage(h, 0, 0.5);
        await h.close();
        expect(_ink(t), greaterThan(0.0), reason: '$name is blank');
      }
    });

    test('chrome text starts at the top left, not the bottom', () async {
      final h = await _openCorpus('chrome_multipage.pdf');
      addTearDown(h.close);
      final t = await _renderPage(h, 0, 1);
      final topLeft = _ink(t, x1: t.width ~/ 2, y1: t.height ~/ 4);
      final bottom = _ink(t, y0: t.height * 9 ~/ 10);
      expect(topLeft, greaterThan(0.002));
      expect(topLeft, greaterThan(bottom));
    });

    test('a broken-xref file is repaired or a typed error', () async {
      try {
        final h = await _openCorpus('synth_repair_truncated.pdf');
        await h.close();
      } on OfficeError catch (e) {
        expect(e, isA<CorruptDocumentError>());
      }
    });

    test('garbage bytes are corrupt, not a crash', () async {
      await expectLater(
        _openBytes(Uint8List.fromList(List.filled(64, 7))),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('geometry', () {
    test('a sub-tile equals the same crop of the full page', () async {
      for (final scale in [1.0, 2.0]) {
        final h = await _openCorpus('chrome_tables.pdf');
        addTearDown(h.close);
        final full = await _renderPage(h, 0, scale);
        // Integer point offsets: the crop is pixel aligned at 1x and 2x.
        const left = 100, top = 150, w = 200, ht = 160;
        final tile = await h.renderTile(
          TileRequest(
            partIndex: 0,
            region: ui.Rect.fromLTWH(
              left.toDouble(),
              top.toDouble(),
              w.toDouble(),
              ht.toDouble(),
            ),
            scale: scale,
          ),
        ) as PixelTile;
        final crop = _crop(
          full,
          (left * scale).round(),
          (top * scale).round(),
          (w * scale).round(),
          (ht * scale).round(),
        );
        expect(tile.width, crop.width);
        expect(tile.height, crop.height);
        expect(_ink(crop), greaterThan(0.0), reason: 'chosen crop is blank');
        expect(_meanDiff(tile, crop), lessThan(1.0), reason: '${scale}x');
      }
    });

    test(
      'rotated pages equal their unrotated twins turned by /Rotate',
      () async {
        final rotated = await _openCorpus('pdfkit_rotated.pdf');
        final plain = await _openCorpus('quartz_mixed_boxes.pdf');
        addTearDown(rotated.close);
        addTearDown(plain.close);
        final rotations = (_expected['pdfkit_rotated.pdf']['rotations'] as List)
            .cast<int>();
        expect(rotated.parts.length, plain.parts.length);
        for (var i = 0; i < rotated.parts.length; i++) {
          final r = await _renderPage(rotated, i, 0.5);
          final p = await _renderPage(plain, i, 0.5);
          expect(_ink(p), greaterThan(0.0), reason: 'twin page $i is blank');
          final expectedTile = _rotate(p, rotations[i]);
          // Whole-point sizes on Android can differ by a pixel.
          if ((r.width - expectedTile.width).abs() > 1 ||
              (r.height - expectedTile.height).abs() > 1) {
            fail(
              'page $i (/Rotate ${rotations[i]}): ${r.width}x${r.height} vs '
              '${expectedTile.width}x${expectedTile.height}',
            );
          }
          final w = math.min(r.width, expectedTile.width);
          final h = math.min(r.height, expectedTile.height);
          final diff = _meanDiff(
            _crop(r, 0, 0, w, h),
            _crop(expectedTile, 0, 0, w, h),
          );
          expect(
            diff,
            lessThan(6.0),
            reason: 'page $i (/Rotate ${rotations[i]})',
          );
          if (rotations[i] != 0 && !_isAndroid) {
            expect(
              rotated.parts[i].size.width,
              closeTo(plain.parts[i].size.height, 0.02),
            );
          }
        }
      },
    );

    test(
      'a region past the page edge is clipped, far away is transparent',
      () async {
        final h = await _openCorpus('quartz_single_a4.pdf');
        addTearDown(h.close);
        final size = h.parts.first.size;
        final edge = await h.renderTile(
          TileRequest(
            partIndex: 0,
            region: ui.Rect.fromLTWH(
              size.width - 100,
              size.height - 50,
              512,
              512,
            ),
            scale: 1,
          ),
        ) as PixelTile;
        expect(edge.width, closeTo(100, 1));
        expect(edge.height, closeTo(50, 1));
        final far = await h.renderTile(
          const TileRequest(
            partIndex: 0,
            region: ui.Rect.fromLTWH(9000, 9000, 10, 10),
            scale: 1,
          ),
        ) as PixelTile;
        expect(far.width, 1);
      },
    );

    test('a huge page renders only requested tiles', () async {
      // chrome_mixed_sizes has a 360x864 page; ask for a 4x tile of a corner.
      final h = await _openCorpus('chrome_mixed_sizes.pdf');
      addTearDown(h.close);
      final t = await h.renderTile(
        const TileRequest(
          partIndex: 2,
          region: ui.Rect.fromLTWH(0, 0, 128, 128),
          scale: 4,
        ),
      ) as PixelTile;
      expect(t.width, 512);
      expect(t.height, 512);
    });
  });

  group('concurrency and cancellation', () {
    test('concurrent tiles equal sequential tiles', () async {
      final h = await _openCorpus('chrome_tables.pdf');
      addTearDown(h.close);
      TileRequest req(int i) => TileRequest(
        partIndex: i % h.parts.length.clamp(1, 4),
        region: ui.Rect.fromLTWH((i * 41) % 300.0, (i * 59) % 500.0, 160, 120),
        scale: 2,
      );
      final sequential = <PixelTile>[];
      for (var i = 0; i < 24; i++) {
        sequential.add(await h.renderTile(req(i)) as PixelTile);
      }
      final concurrent = await Future.wait([
        for (var i = 0; i < 24; i++) h.renderTile(req(i)),
      ]);
      for (var i = 0; i < 24; i++) {
        expect(
          _meanDiff(sequential[i], concurrent[i] as PixelTile),
          0,
          reason: 'tile $i differs under concurrency',
        );
      }
    });

    test('queued native requests are cancelled', () async {
      final bytes = await _asset('assets/sample.pdf');
      final doc = await _backend.openDocument(bytes: bytes);
      addTearDown(() => _backend.closeDocument(doc.docId));
      const total = 40;
      final futures = <Future<Object?>>[];
      for (var i = 0; i < total; i++) {
        futures.add(
          _backend
              .renderTile(
                docId: doc.docId,
                page: 0,
                region: ui.Rect.fromLTWH(
                  0,
                  0,
                  math.min(256, doc.pageSizes[0].width),
                  math.min(256, doc.pageSizes[0].height),
                ),
                scale: 3,
                requestId: 900000 + i,
              )
              .then<Object?>((t) => t, onError: (Object e) => e),
        );
      }
      // Fire the cancels back to back: they must reach the native queue
      // while most tiles still wait.
      final cancels = [
        for (var i = 8; i < total; i++) _backend.cancel(900000 + i),
      ];
      await Future.wait(cancels);
      final results = await Future.wait(futures);
      var cancelled = 0;
      for (final r in results) {
        if (r is PdfBackendException) {
          expect(r.code, PdfBackendErrorCode.cancelled);
          cancelled++;
        } else {
          expect(r, isA<PixelTile>());
        }
      }
      debugPrint('PDFBACKEND cancelled $cancelled of $total queued tiles');
      expect(cancelled, greaterThanOrEqualTo(10));
      // The backend still works afterwards.
      final t = await _backend.renderTile(
        docId: doc.docId,
        page: 0,
        region: const ui.Rect.fromLTWH(0, 0, 64, 64),
        scale: 1,
        requestId: 990000,
      );
      expect(t.width, 64);
    });

    test('engine-level cancellation drops queued tiles', () async {
      final h = await _openCorpus('chrome_tables.pdf');
      addTearDown(h.close);
      final sources = [for (var i = 0; i < 30; i++) CancellationSource()];
      final futures = <Future<Object?>>[
        for (var i = 0; i < 30; i++)
          h
              .renderTile(
                TileRequest(
                  partIndex: 0,
                  region: ui.Rect.fromLTWH(i * 5.0, 0, 200, 200),
                  scale: 3,
                ),
                cancel: sources[i].token,
              )
              .then<Object?>((t) => t, onError: (Object e) => e),
      ];
      for (var i = 4; i < 30; i++) {
        sources[i].cancel();
      }
      final results = await Future.wait(futures);
      expect(
        results.whereType<OperationCancelledException>().length,
        greaterThanOrEqualTo(20),
      );
      expect(results.take(4).every((r) => r is PixelTile), isTrue);
    });

    test('closing mid-flight is benign', () async {
      final h = await _openCorpus('chrome_tables.pdf');
      final pending = [
        for (var i = 0; i < 10; i++)
          h.renderTile(
            TileRequest(
              partIndex: 0,
              region: ui.Rect.fromLTWH(i * 10.0, 0, 200, 200),
              scale: 3,
            ),
          ),
      ];
      await h.close();
      for (final f in pending) {
        final t = await f; // never throws
        expect(t.width, greaterThan(0));
      }
      final late = await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: ui.Rect.fromLTWH(0, 0, 10, 10),
          scale: 1,
        ),
      );
      expect(late.width, 1);
    });

    test('opening and closing many documents does not leak or crash', () async {
      final bytes = await _asset('chrome_multipage.pdf');
      for (var i = 0; i < 12; i++) {
        final h = await _openBytes(bytes);
        await _renderPage(h, 0, 0.5);
        await h.close();
      }
    });
  });

  group('temp files', () {
    const channel = MethodChannel('office_viewer/test');

    Future<int> tempCount() async =>
        (await channel.invokeMethod<int>('tempFileCount'))!;

    test('bytes sources use a temp file that is deleted on close', () async {
      if (!_isAndroid) return; // Apple opens from memory; no temp files.
      final before = await tempCount();
      final h = await _openCorpus('chrome_multipage.pdf');
      await _renderPage(h, 0, 0.5);
      expect(await tempCount(), before + 1);
      await h.close();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(await tempCount(), before);
    });

    test('path sources copy nothing', () async {
      if (!_isAndroid) return;
      final file = File('${_tmp.path}/path.pdf')
        ..writeAsBytesSync(await _asset('chrome_multipage.pdf'));
      final before = await tempCount();
      final h = await _engine.open(DocumentSource.file(file.path));
      await _renderPage(h, 0, 0.5);
      expect(await tempCount(), before);
      await h.close();
      expect(
        file.existsSync(),
        isTrue,
        reason: 'the user file is never deleted',
      );
    });

    test('a failed open leaves no temp file', () async {
      if (!_isAndroid) return;
      final before = await tempCount();
      await expectLater(
        _openBytes(Uint8List.fromList(List.filled(256, 3))),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(await tempCount(), before);
    });

    test('documents still in use keep their file until closed', () async {
      if (!_isAndroid) return;
      final before = await tempCount();
      final a = await _openCorpus('chrome_multipage.pdf');
      final b = await _openCorpus('chrome_tables.pdf');
      expect(await tempCount(), before + 2);
      await a.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await tempCount(), before + 1);
      await _renderPage(b, 0, 0.5); // b still renders
      await b.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await tempCount(), before);
    });
  });

  group('passwords', () {
    test('owner-only opens without a prompt', () async {
      if (!_caps.supportsNativePassword) {
        // Without OS password support the probe cannot tell owner-only from
        // user-password files; the Dart layer opens them silently by
        // decrypt-and-rewrite (pdf_dartpdf_test.dart).
        await expectLater(
          _openCorpus('pdfkit_encrypted_owner_only.pdf'),
          throwsA(isA<PasswordRequiredError>()),
        );
        return;
      }
      final h = await _openCorpus('pdfkit_encrypted_owner_only.pdf');
      addTearDown(h.close);
      expect(h.parts, hasLength(1));
      final t = await _renderPage(h, 0, 0.5);
      expect(_ink(t), greaterThan(0.0));
    });

    test('a user password is required when none is given', () async {
      await expectLater(
        _openCorpus('pdfkit_encrypted_user.pdf'),
        throwsA(
          isA<PasswordRequiredError>().having(
            (e) => e is IncorrectPasswordError,
            'is incorrect-password',
            isFalse,
          ),
        ),
      );
    });

    test('native password matrix (where the OS supports passwords)', () async {
      if (!_caps.supportsNativePassword) {
        // API < 30 (or 30-34 without SDK extension 13): without the Dart
        // layer (it decrypts and rewrites, see pdf_dartpdf_test.dart) a typed
        // error.
        await expectLater(
          _openCorpus('pdfkit_encrypted_user.pdf', password: 'open-sesame'),
          throwsA(isA<EncryptionUnsupportedError>()),
        );
        return;
      }
      // Wrong password.
      await expectLater(
        _openCorpus('pdfkit_encrypted_user.pdf', password: 'not-it'),
        throwsA(isA<IncorrectPasswordError>()),
      );
      // Right user passwords, RC4 40/128 (quartz) and R3 (pdfkit) and CJK.
      for (final (file, pw) in const [
        ('pdfkit_encrypted_user.pdf', 'open-sesame'),
        ('quartz_encrypted_rc4_40.pdf', 'user40'),
        ('quartz_encrypted_rc4_128.pdf', 'user128'),
        ('pdfkit_encrypted_cjk.pdf', 'pass-cjk'),
      ]) {
        final h = await _openCorpus(file, password: pw);
        final t = await _renderPage(h, 0, 0.5);
        await h.close();
        expect(_ink(t), greaterThan(0.0), reason: '$file renders blank');
      }
      // The owner password also unlocks.
      final h = await _openCorpus(
        'pdfkit_encrypted_user.pdf',
        password: 'owner-secret',
      );
      await h.close();
      // A password for an unencrypted document is ignored.
      final plain = await _openCorpus('chrome_multipage.pdf', password: 'x');
      await plain.close();
      // A wrong attempt followed by the right one on the same bytes.
      final bytes = await _asset('pdfkit_encrypted_user.pdf');
      await expectLater(
        _openBytes(bytes, password: 'nope'),
        throwsA(isA<IncorrectPasswordError>()),
      );
      final ok = await _openBytes(bytes, password: 'open-sesame');
      await ok.close();
    });
  });

  group('latency', () {
    test('tile latency at 1x, 2x and 3x (512 px tiles)', () async {
      final docs = <OfficeDocumentHandle>[
        await _openCorpus('assets/sample.pdf'),
        await _openCorpus('chrome_tables.pdf'),
        await _openCorpus('chrome_images.pdf'),
      ];
      addTearDown(() async {
        for (final d in docs) {
          await d.close();
        }
      });
      for (final scale in [1.0, 2.0, 3.0]) {
        final render = <double>[];
        final upload = <double>[];
        final side = 512 / scale;
        final sw = Stopwatch();
        for (var i = 0; i < 63; i++) {
          final doc = docs[i % docs.length];
          final part = ((i ~/ docs.length) % math.min(doc.parts.length, 4))
              .toInt();
          final size = doc.parts[part].size;
          final left =
              ((i * 37) % 1000) / 1000 * math.max(0.0, size.width - side);
          final top =
              ((i * 53) % 1000) / 1000 * math.max(0.0, size.height - side);
          sw
            ..reset()
            ..start();
          final tile = await doc.renderTile(
            TileRequest(
              partIndex: part,
              region: ui.Rect.fromLTWH(left, top, side, side),
              scale: scale,
            ),
          ) as PixelTile;
          sw.stop();
          final r = sw.elapsedMicroseconds / 1000;
          sw
            ..reset()
            ..start();
          (await tile.toImage()).dispose();
          sw.stop();
          if (i >= 3) {
            render.add(r);
            upload.add(sw.elapsedMicroseconds / 1000);
          }
        }
        render.sort();
        upload.sort();
        debugPrint(
          'PERF ${_caps.platform} ${Platform.operatingSystemVersion.split(' ').take(3).join('_')} '
          'scale=${scale}x n=${render.length} '
          'render_p50=${_percentile(render, 0.5).toStringAsFixed(1)}ms '
          'render_p95=${_percentile(render, 0.95).toStringAsFixed(1)}ms '
          'render_max=${render.last.toStringAsFixed(1)}ms '
          'upload_p50=${_percentile(upload, 0.5).toStringAsFixed(1)}ms '
          'upload_p95=${_percentile(upload, 0.95).toStringAsFixed(1)}ms',
        );
        // P0 threshold: Android tile p95 < 60 ms at 2x.
        // Emulators are not mid-range phones: enforce with
        // --dart-define=PERF_STRICT=true on a real device.
        if (scale == 2.0 && _isAndroid && _perfStrict) {
          expect(_percentile(render, 0.95), lessThan(60));
        }
      }
    });
  });
}
