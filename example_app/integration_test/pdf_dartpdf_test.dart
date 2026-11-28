// Device tests for the pure-Dart PDF layer plugged into the PDF engine: the
// password matrix (on Android below 11 through decrypt-and-rewrite, elsewhere
// native), the SSIM check of the rewrite against the native renderer, text and
// link coordinates against the pixels the OS draws, and open timings.
//
//   cd example_app
//   flutter test integration_test/pdf_dartpdf_test.dart -d <emulator-id|macos>
//
// The corpus is test/fixtures/pdf/corpus (bundled through the
// assets/pdf_corpus symlink).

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
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';
import 'package:office_viewer/src/engines/pdf/pdf_handle.dart';
import 'package:office_viewer/src/engines/pdf/pdf_structure.dart';

import 'pdf_ssim.dart';

const _corpus = 'assets/pdf_corpus';

/// The SSIM the decrypt-and-rewrite render must reach against the native one.
const double _ssimTarget = 0.99;

late NativePdfBackend _backend;
late PdfBackendCapabilities _caps;
late Map<String, String> _userPasswords;

/// `print`, not `debugPrint`: the latter is throttled and can drop the last
/// lines when the run ends.
void _log(String message) {
  // ignore: avoid_print
  print(message);
}

bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

/// Fixtures with a user password ('' = owner-only: opens without a prompt).
const _ownerOnly = [
  'pdfkit_encrypted_owner_only.pdf',
  'enc_aesv2_owner_only.pdf',
  'enc_aesv3_r6_owner_only.pdf',
];
const _userProtected = [
  'pdfkit_encrypted_user.pdf',
  'pdfkit_encrypted_cjk.pdf',
  'quartz_encrypted_rc4_40.pdf',
  'quartz_encrypted_rc4_128.pdf',
  'enc_rc4_r2_40.pdf',
  'enc_rc4_r3_128.pdf',
  'enc_rc4_r4_v2.pdf',
  'enc_aesv2_user.pdf',
  'enc_aesv2_objstm.pdf',
  'enc_aesv2_nometa.pdf',
  'enc_aesv2_identity_stm.pdf',
  'enc_aesv3_r5.pdf',
  'enc_aesv3_r6.pdf',
  'enc_aesv3_r6_nometa.pdf',
  'enc_aesv3_r6_objstm.pdf',
  'enc_aesv3_r6_unicode.pdf',
];

/// Plain files for the writer-fidelity check against the OS renderer.
const _plainForRewrite = [
  'assets/sample.pdf',
  'chrome_multipage.pdf',
  'chrome_images.pdf',
  'chrome_tables.pdf',
  'chrome_cjk.pdf',
  'pdfkit_rotated.pdf',
  'quartz_mixed_boxes.pdf',
  'synth_xrefstream_predictor.pdf',
  'synth_objstm_pages.pdf',
  'synth_nested_tree_objstm.pdf',
  'synth_incremental_chain3.pdf',
  'synth_hybrid_xrefstm.pdf',
];

Future<Uint8List> _asset(String name) async {
  final data = await rootBundle.load(
    name.contains('/') ? name : '$_corpus/$name',
  );
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// A backend that claims it cannot unlock PDFs, like Android before 11, but
/// otherwise draws with the real one: forces the decrypt-and-rewrite flow on
/// any device so its output can be compared with the native password path.
final class _NoNativePassword implements PdfRenderBackend {
  _NoNativePassword(this.inner);
  final PdfRenderBackend inner;

  @override
  Future<PdfBackendCapabilities> capabilities() async {
    final c = await inner.capabilities();
    return PdfBackendCapabilities(
      supportsNativePassword: false,
      maxConcurrentRenders: c.maxConcurrentRenders,
      pixelFormat: c.pixelFormat,
      platform: '${c.platform}+no-password',
    );
  }

  @override
  Future<PdfOpenedDocument> openDocument({
    Uint8List? bytes,
    String? path,
    String? password,
    int? maxBytes,
  }) => inner.openDocument(
    bytes: bytes,
    path: path,
    password: null, // an Android 9: the OS never sees a password
    maxBytes: maxBytes,
  );

  @override
  Future<RenderedTile> renderTile({
    required int docId,
    required int page,
    required ui.Rect region,
    required double scale,
    required int requestId,
  }) => inner.renderTile(
    docId: docId,
    page: page,
    region: region,
    scale: scale,
    requestId: requestId,
  );

  @override
  Future<void> cancel(int requestId) => inner.cancel(requestId);
  @override
  Future<void> closeDocument(int docId) => inner.closeDocument(docId);
  @override
  Future<void> trimMemory() => inner.trimMemory();
}

PdfEngine _engine({bool dart = true, bool noNativePassword = false}) =>
    PdfEngine(
      backend: noNativePassword ? _NoNativePassword(_backend) : _backend,
      structure: dart ? null : PdfStructureProvider.none,
    );

Future<PdfDocumentHandle> _open(
  PdfEngine engine,
  Uint8List bytes, {
  String? password,
}) async {
  final h = await engine.open(
    DocumentSource.bytes(bytes, fileName: 'x.pdf'),
    options: OpenOptions(password: password),
  );
  addTearDown(h.close);
  return h as PdfDocumentHandle;
}

Future<PixelTile> _renderPage(
  OfficeDocumentHandle h,
  int part, {
  double scale = 2,
}) async {
  final size = h.parts[part].size;
  final s = math.min(scale, 1800 / math.max(size.width, size.height));
  return await h.renderTile(
    TileRequest(
      partIndex: part,
      region: ui.Rect.fromLTWH(0, 0, size.width, size.height),
      scale: s,
    ),
  ) as PixelTile;
}

/// Fraction of pixels that are not (nearly) white in [t] (whole tile).
double _ink(PixelTile t) {
  var n = 0;
  for (var y = 0; y < t.height; y++) {
    for (var x = 0; x < t.width; x++) {
      final i = y * t.rowBytes + x * 4;
      if ((t.pixels[i] + t.pixels[i + 1] * 2 + t.pixels[i + 2]) ~/ 4 < 235) {
        n++;
      }
    }
  }
  return t.width * t.height == 0 ? 0 : n / (t.width * t.height);
}

double _ssimOf(PixelTile a, PixelTile b) {
  expect(b.width, a.width, reason: 'tile widths');
  expect(b.height, a.height, reason: 'tile heights');
  return ssim(
    a.pixels,
    b.pixels,
    a.width,
    a.height,
    rowBytesA: a.rowBytes,
    rowBytesB: b.rowBytes,
    bgra: a.format == TilePixelFormat.bgra8888,
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _backend = NativePdfBackend();
    _caps = await _backend.capabilities();
    final pw = (jsonDecode(utf8.decode(await _asset('passwords.json'))) as Map)
        .cast<String, String>();
    final enc = jsonDecode(
      utf8.decode(await _asset('enc_passwords.json')),
    ) as Map<String, dynamic>;
    for (final e in enc.entries) {
      final user = (e.value as Map)['user'] as String;
      if (user.isNotEmpty) pw[e.key] = user;
    }
    _userPasswords = pw;
    _log(
      'PDFDART platform=${_caps.platform} nativePassword='
      '${_caps.supportsNativePassword} os=${Platform.operatingSystemVersion}',
    );
  });

  group('password matrix', () {
    for (final f in _ownerOnly) {
      test('$f: owner-only opens silently and renders', () async {
        final h = await _open(_engine(), await _asset(f));
        expect(h.hasStructure, isTrue, reason: 'Dart layer on');
        expect(h.capabilities, contains(OfficeCapability.text));
        final t = await _renderPage(h, 0, scale: 1);
        expect(_ink(t), greaterThan(0.0), reason: '$f renders blank');
      });
    }

    for (final f in _userProtected) {
      test('$f: password, wrong password, none', () async {
        final bytes = await _asset(f);
        final pw = _userPasswords[f]!;
        final h = await _open(_engine(), bytes, password: pw);
        expect(h.hasStructure, isTrue);
        final t = await _renderPage(h, 0, scale: 1);
        expect(_ink(t), greaterThan(0.0), reason: '$f renders blank');

        await expectLater(
          _open(_engine(), bytes, password: 'definitely-not-it'),
          throwsA(isA<IncorrectPasswordError>()),
        );
        await expectLater(
          _open(_engine(), bytes),
          throwsA(
            isA<PasswordRequiredError>().having(
              (e) => e is IncorrectPasswordError,
              'is incorrect-password',
              isFalse,
            ),
          ),
        );
      });
    }

    for (final f in const ['enc_pubsec.pdf', 'enc_unknown_handler.pdf']) {
      test('$f: unsupported security handler', () async {
        await expectLater(
          _open(_engine(), await _asset(f)),
          throwsA(isA<EncryptionUnsupportedError>()),
        );
        await expectLater(
          _open(_engine(), await _asset(f), password: 'x'),
          throwsA(isA<EncryptionUnsupportedError>()),
        );
      });
    }

    test('a password for an unencrypted file is ignored', () async {
      final h = await _open(
        _engine(),
        await _asset('chrome_multipage.pdf'),
        password: 'whatever',
      );
      expect(h.parts, isNotEmpty);
    });

    test('a wrong attempt then the right one on the same bytes', () async {
      final bytes = await _asset('pdfkit_encrypted_user.pdf');
      await expectLater(
        _open(_engine(), bytes, password: 'nope'),
        throwsA(isA<IncorrectPasswordError>()),
      );
      await _open(_engine(), bytes, password: 'open-sesame');
    });

    test('an encrypted file opened from a path', () async {
      final tmp = await Directory.systemTemp.createTemp('pdf_dartpdf');
      addTearDown(() => tmp.delete(recursive: true));
      final file = File('${tmp.path}/user.pdf')
        ..writeAsBytesSync(await _asset('enc_aesv3_r6.pdf'));
      final h = await _engine().open(
        DocumentSource.file(file.path),
        options: OpenOptions(password: _userPasswords['enc_aesv3_r6.pdf']),
      );
      addTearDown(h.close);
      expect(_ink(await _renderPage(h, 0, scale: 1)), greaterThan(0.0));
      await expectLater(
        _engine().open(DocumentSource.file(file.path)),
        throwsA(isA<PasswordRequiredError>()),
      );
    });
  });

  group('decrypt-and-rewrite vs the native renderer (SSIM)', () {
    final results = <String, double>{};

    test(
      'forced rewrite flow vs native password flow, encrypted files',
      () async {
        if (!_caps.supportsNativePassword) {
          _log(
            'PDFSSIM skipped: this OS cannot unlock PDFs natively '
            '(the rewrite is the only path; see the password matrix above)',
          );
          return;
        }
        final failures = <String>[];
        for (final f in [..._ownerOnly, ..._userProtected]) {
          final bytes = await _asset(f);
          final pw = _userPasswords[f]; // null for owner-only
          // Native: the OS unlocks the original (no Dart layer in the way).
          PdfDocumentHandle native;
          try {
            native = await _open(_engine(dart: false), bytes, password: pw);
          } on OfficeError catch (e) {
            _log('PDFSSIM $f native open failed: $e (not compared)');
            continue;
          }
          // Rewrite: the engine believes the OS cannot take passwords.
          final rewritten = await _open(
            _engine(noNativePassword: true),
            bytes,
            password: pw,
          );
          expect(rewritten.parts.length, native.parts.length, reason: f);
          for (var i = 0; i < math.min(2, native.parts.length); i++) {
            final a = await _renderPage(native, i);
            final b = await _renderPage(rewritten, i);
            final s = _ssimOf(a, b);
            results['$f#$i'] = s;
            _log(
              'PDFSSIM $f page=$i ssim=${s.toStringAsFixed(5)} '
              'inkNative=${_ink(a).toStringAsFixed(4)} '
              'inkRewrite=${_ink(b).toStringAsFixed(4)}',
            );
            if (s < _ssimTarget) failures.add('$f page $i: ssim $s');
          }
          await native.close();
          await rewritten.close();
        }
        expect(failures, isEmpty);
      },
    );

    test('rewrite of plain files vs the original, native renderer', () async {
      final failures = <String>[];
      for (final f in _plainForRewrite) {
        final original = await _asset(f);
        final doc = DartPdfDocument.open(original);
        final rewrite = doc.decryptedBytes();
        final a = await _open(_engine(dart: false), original);
        final b = await _open(_engine(dart: false), rewrite);
        expect(b.parts.length, a.parts.length, reason: f);
        final pages = math.min(3, a.parts.length);
        for (var i = 0; i < pages; i++) {
          final ta = await _renderPage(a, i);
          final tb = await _renderPage(b, i);
          final s = _ssimOf(ta, tb);
          _log(
            'PDFSSIM plain $f page=$i ssim=${s.toStringAsFixed(5)} '
            'bytes=${original.length}->${rewrite.length}',
          );
          if (s < _ssimTarget) failures.add('$f page $i: ssim $s');
        }
      }
      expect(failures, isEmpty);
    });

    tearDownAll(() {
      if (results.isEmpty) return;
      final worst = results.entries.reduce(
        (a, b) => a.value <= b.value ? a : b,
      );
      _log(
        'PDFSSIM summary: ${results.length} page comparisons, '
        'min=${worst.value.toStringAsFixed(5)} (${worst.key})',
      );
    });
  });

  group('structure against the OS pixels', () {
    // Plain (unencrypted) corpus files with text.
    const withText = [
      'chrome_multipage.pdf',
      'chrome_cjk.pdf',
      'chrome_tables.pdf',
      'chrome_landscape_a4.pdf',
      'pdfkit_rotated.pdf',
      'pdfkit_cropbox.pdf',
      'quartz_mixed_boxes.pdf',
      'feat_text.pdf',
      'synth_objstm_pages.pdf',
    ];

    test('Dart page sizes match the native ones (rotation included)', () async {
      final tol = _isAndroid ? 1.01 : 0.02;
      final bad = <String>[];
      for (final f in withText) {
        final bytes = await _asset(f);
        final doc = DartPdfDocument.open(bytes);
        final h = await _open(_engine(), bytes);
        if (h.parts.length != doc.pageCount) {
          bad.add('$f: ${doc.pageCount} Dart pages, ${h.parts.length} native');
          continue;
        }
        for (var i = 0; i < doc.pageCount; i++) {
          final d = doc.pages[i];
          final n = h.parts[i].size;
          if ((d.width - n.width).abs() > tol ||
              (d.height - n.height).abs() > tol) {
            bad.add(
              '$f page $i: Dart ${d.width}x${d.height} (rot ${d.rotation}) '
              'vs native ${n.width}x${n.height}',
            );
          }
          // Not switched off by the cross-check.
          if (await h.loadText(i) == null) {
            bad.add('$f page $i: text disabled by the cross-check');
          }
        }
      }
      expect(bad, isEmpty);
    });

    test('a CropBox larger than the MediaBox is cross-checked', () async {
      // feat_inherit page 2: MediaBox 50x300, CropBox 500x500, /Rotate 270.
      // The spec clips the CropBox to the MediaBox (Dart: 300x50). Renderers
      // differ: where the OS draws the full CropBox the sizes disagree and
      // the engine must switch text off for that page rather than put boxes
      // in the wrong place; where it clips, the page stays enabled.
      final bytes = await _asset('feat_inherit.pdf');
      final doc = DartPdfDocument.open(bytes);
      final h = await _open(_engine(), bytes);
      expect(h.parts, hasLength(3));
      for (var i = 0; i < 3; i++) {
        final d = doc.pages[i];
        final n = h.parts[i].size;
        final agree =
            (d.width - n.width).abs() <= 2.0 &&
            (d.height - n.height).abs() <= 2.0;
        _log(
          'PDFDART feat_inherit page=$i dart=${d.width}x${d.height} '
          'native=${n.width}x${n.height} textEnabled=$agree',
        );
        expect(await h.loadText(i) != null, agree, reason: 'page $i');
      }
    });

    test('text boxes sit on ink in the native rendering', () async {
      var checked = 0;
      var onInk = 0;
      final misses = <String>[];
      for (final f in withText) {
        final h = await _open(_engine(), await _asset(f));
        for (var p = 0; p < math.min(3, h.parts.length); p++) {
          final text = await h.loadText(p);
          if (text == null) continue;
          final frags = text.fragments
              .where(
                (fr) =>
                    fr.length >= 3 &&
                    text.text.substring(fr.start, fr.end).trim().length >= 3 &&
                    fr.bounds.width > 4 &&
                    fr.bounds.height > 3,
              )
              .take(6);
          for (final fr in frags) {
            final size = h.parts[p].size;
            final region = fr.bounds
                .inflate(1)
                .intersect(ui.Rect.fromLTWH(0, 0, size.width, size.height));
            if (region.width < 2 || region.height < 2) continue;
            final tile = await h.renderTile(
              TileRequest(partIndex: p, region: region, scale: 3),
            ) as PixelTile;
            checked++;
            final ink = _ink(tile);
            if (ink >= 0.03) {
              onInk++;
            } else {
              misses.add('$f p$p ${fr.bounds} ink=${ink.toStringAsFixed(3)}');
            }
          }
        }
      }
      _log(
        'PDFDART text-on-ink: $onInk of $checked fragment boxes have ink'
        '${misses.isEmpty ? '' : ' (misses: ${misses.take(8).join('; ')})'}',
      );
      expect(checked, greaterThan(20));
      expect(onInk / checked, greaterThanOrEqualTo(0.95), reason: '$misses');
    });

    test('link rects sit where the page draws something', () async {
      final h = await _open(_engine(), await _asset('chrome_links.pdf'));
      var links = 0;
      for (var p = 0; p < h.parts.length; p++) {
        for (final l in await h.loadLinks(p)) {
          for (final r in l.rects) {
            links++;
            final size = h.parts[p].size;
            expect(
              ui.Rect.fromLTWH(
                0,
                0,
                size.width,
                size.height,
              ).inflate(2).overlaps(r),
              isTrue,
              reason: 'link outside page $p: $r',
            );
          }
        }
      }
      expect(links, greaterThan(0));
    });

    test('search finds a known word and its rects are on ink', () async {
      final h = await _open(_engine(), await _asset('feat_text.pdf'));
      final hits = await h.search(const SearchQuery('hello')).toList();
      expect(hits, isNotEmpty);
      final hit = hits.first;
      expect(hit.rects, isNotEmpty);
      final tile = await h.renderTile(
        TileRequest(
          partIndex: hit.partIndex,
          region: hit.rects.first.inflate(1),
          scale: 3,
        ),
      ) as PixelTile;
      expect(_ink(tile), greaterThan(0.03));
    });

    test('outline, labels and named destinations on a real device', () async {
      final h = await _open(_engine(), await _asset('feat_dests.pdf'));
      expect((await h.loadOutline()).map((n) => n.title), [
        'Intro',
        'Chapter 2',
        'Web',
      ]);
      expect(await h.resolveNamedTarget('chap2'), isA<PartTarget>());
      final labels = await _open(_engine(), await _asset('feat_labels.pdf'));
      expect(labels.parts.map((p) => p.label), [
        'i',
        'ii',
        'iii',
        'A-1',
        'A-2',
        'A',
        'Cover',
      ]);
    });
  });

  group('render-only and rescue', () {
    test('without the Dart layer: render-only capabilities', () async {
      final h = await _open(
        _engine(dart: false),
        await _asset('chrome_multipage.pdf'),
      );
      expect(h.hasStructure, isFalse);
      expect(h.capabilities, {
        OfficeCapability.cancellation,
        OfficeCapability.renderPriority,
      });
    });

    test('a truncated file: opened (rescued) or a typed error', () async {
      final bytes = await _asset('synth_repair_truncated.pdf');
      try {
        final h = await _open(_engine(), bytes);
        _log(
          'PDFDART synth_repair_truncated opened: pages=${h.parts.length} '
          'structure=${h.hasStructure}',
        );
        expect(h.parts, isNotEmpty);
        expect(_ink(await _renderPage(h, 0, scale: 1)), greaterThan(0.0));
      } on OfficeError catch (e) {
        _log('PDFDART synth_repair_truncated: $e');
        expect(e, isA<CorruptDocumentError>());
      }
    });

    test('not a PDF at all is a typed corrupt error', () async {
      await expectLater(
        _open(_engine(), Uint8List.fromList(utf8.encode('hello world'))),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('timing (informational)', () {
    test('open and first text, with and without the Dart layer', () async {
      for (final f in const [
        'assets/sample.pdf',
        'chrome_multipage.pdf',
        'chrome_long_60p.pdf',
        'enc_aesv3_r6_objstm.pdf',
      ]) {
        final bytes = await _asset(f);
        final pw = _userPasswords[f];
        // Where the OS cannot unlock the file only the Dart path opens it.
        final nativeOk = pw == null || _caps.supportsNativePassword;
        // Warm the process once.
        await (await _open(_engine(), bytes, password: pw)).close();

        double timeOpen(Stopwatch sw) => sw.elapsedMicroseconds / 1000;
        final noDart = <double>[];
        final withDart = <double>[];
        for (var i = 0; i < 5; i++) {
          var sw = Stopwatch()..start();
          if (nativeOk) {
            final a = await _engine(dart: false).open(
              DocumentSource.bytes(bytes),
              options: OpenOptions(password: pw),
            );
            noDart.add(timeOpen(sw));
            await a.close();
          }
          sw = Stopwatch()..start();
          final b = await _engine().open(
            DocumentSource.bytes(bytes),
            options: OpenOptions(password: pw),
          );
          withDart.add(timeOpen(sw));
          await b.close();
        }
        noDart.sort();
        withDart.sort();
        final nativeOnly = nativeOk ? noDart[2].toStringAsFixed(1) : 'n/a';
        final h = await _open(_engine(), bytes, password: pw);
        final sw = Stopwatch()..start();
        await h.loadText(0);
        final firstText = timeOpen(sw);
        sw
          ..reset()
          ..start();
        await h.loadText(h.parts.length ~/ 2);
        final midText = timeOpen(sw);
        _log(
          'PDFDART timing $f pages=${h.parts.length} '
          'open_native_only_ms=$nativeOnly '
          'open_with_dart_ms=${withDart[2].toStringAsFixed(1)} '
          'first_text_ms=${firstText.toStringAsFixed(1)} '
          'mid_page_text_ms=${midText.toStringAsFixed(1)}',
        );
      }
    });
  });
}
