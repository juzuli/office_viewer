// PdfEngine over a fake render backend and the real Dart PDF layer (worker
// isolate) on the PDF corpus: the password matrix, owner-only files, render-only
// fallback, page-count mismatch and the structure the handle exposes.
// The device side is example_app/integration_test/pdf_dartpdf_test.dart.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/backend/pdf_backend.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';
import 'package:office_viewer/src/engines/pdf/pdf_handle.dart';
import 'package:office_viewer/src/engines/pdf/worker/pdf_worker.dart';

import 'dartpdf/support/corpus.dart';
import 'fake_pdf_backend.dart';

/// User passwords by file ('' for owner-only files).
Map<String, String> _userPasswords() {
  final pw = loadPasswords();
  for (final f in const [
    'enc_aesv2_owner_only.pdf',
    'enc_aesv3_r6_owner_only.pdf',
    'pdfkit_encrypted_owner_only.pdf',
  ]) {
    pw[f] = '';
  }
  return pw;
}

/// A backend that behaves like the OS renderer for [file]: the file's
/// encryption is checked against its real user password (as CoreGraphics or
/// Android 15 would), or, without [nativePassword], always reported as
/// "needs a password".
FakePdfBackend _osBackend(
  String file, {
  required bool nativePassword,
  List<Size>? sizes,
  Map<String, String>? passwords,
}) {
  final user = (passwords ?? _userPasswords())[file];
  final doc = DartPdfDocument.open(readCorpus(file), password: user);
  final backend = FakePdfBackend(
    supportsNativePassword: nativePassword,
    pageSizes: sizes ?? doc.pageSizes,
  );
  backend.openFilter = (bytes, path, password) {
    final data = bytes ?? File(path!).readAsBytesSync();
    if (!pdfMentionsEncrypt(data)) return null;
    if (nativePassword && (password ?? '') == user) return null;
    if (nativePassword && password != null) {
      return const PdfBackendException(
        PdfBackendErrorCode.incorrectPassword,
        'wrong',
      );
    }
    return const PdfBackendException(
      PdfBackendErrorCode.passwordRequired,
      'needs a password',
    );
  };
  return backend;
}

Future<PdfDocumentHandle> _open(
  FakePdfBackend backend,
  String file, {
  String? password,
  bool asFile = false,
}) async {
  final engine = PdfEngine(backend: backend);
  final h = await engine.open(
    asFile
        ? DocumentSource.file('$corpusDir/$file')
        : DocumentSource.bytes(readCorpus(file), fileName: file),
    options: OpenOptions(password: password),
  );
  addTearDown(h.close);
  return h as PdfDocumentHandle;
}

void main() {
  final passwords = _userPasswords();
  const owner = [
    'enc_aesv2_owner_only.pdf',
    'enc_aesv3_r6_owner_only.pdf',
    'pdfkit_encrypted_owner_only.pdf',
  ];
  const userProtected = [
    'enc_aesv2_user.pdf',
    'enc_aesv2_objstm.pdf',
    'enc_aesv3_r5.pdf',
    'enc_aesv3_r6.pdf',
    'enc_aesv3_r6_objstm.pdf',
    'enc_aesv3_r6_unicode.pdf',
    'enc_rc4_r2_40.pdf',
    'enc_rc4_r3_128.pdf',
    'enc_rc4_r4_v2.pdf',
    'quartz_encrypted_rc4_40.pdf',
    'quartz_encrypted_rc4_128.pdf',
    'pdfkit_encrypted_user.pdf',
    'pdfkit_encrypted_cjk.pdf',
  ];

  for (final nativePassword in [true, false]) {
    group(
      nativePassword
          ? 'passwords, OS takes passwords (Apple, Android 15+)'
          : 'passwords, no OS support (Android < 11)',
      () {
        for (final f in owner) {
          test('$f: owner-only opens silently', () async {
            final backend = _osBackend(f, nativePassword: nativePassword);
            final h = await _open(backend, f);
            expect(h.hasStructure, isTrue);
            expect(h.capabilities, contains(OfficeCapability.text));
            final tile = await h.renderTile(
              const TileRequest(
                partIndex: 0,
                region: Rect.fromLTWH(0, 0, 40, 40),
                scale: 1,
              ),
            );
            expect(tile.width, 40);
            if (!nativePassword) {
              // Opened from the rewrite, which carries no /Encrypt.
              expect(backend.opens, hasLength(1));
              expect(backend.opens.single.path, isNull);
            }
          });
        }

        for (final f in userProtected) {
          test(
            '$f: correct password opens, wrong and none are typed',
            () async {
              final pw = passwords[f];
              final backend = _osBackend(f, nativePassword: nativePassword);
              final h = await _open(backend, f, password: pw);
              expect(h.parts, isNotEmpty);
              expect(h.hasStructure, isTrue);
              expect(backend.openDocs, hasLength(1));
              if (nativePassword) {
                expect(backend.opens.single.password, pw);
              } else {
                expect(backend.opens.single.password, isNull);
              }

              // Nothing reaches the native side for a password the Dart
              // verifier refuses.
              final wrong = _osBackend(f, nativePassword: nativePassword);
              await expectLater(
                PdfEngine(backend: wrong).open(
                  DocumentSource.bytes(readCorpus(f)),
                  options: const OpenOptions(password: 'definitely-not'),
                ),
                throwsA(isA<IncorrectPasswordError>()),
              );
              expect(wrong.opens, isEmpty, reason: 'wrong password: $f');

              final none = _osBackend(f, nativePassword: nativePassword);
              await expectLater(
                PdfEngine(backend: none)
                    .open(DocumentSource.bytes(readCorpus(f))),
                throwsA(
                  isA<PasswordRequiredError>().having(
                    (e) => e is IncorrectPasswordError,
                    'incorrect',
                    isFalse,
                  ),
                ),
              );
              expect(none.opens, isEmpty, reason: 'no password: $f');
            },
          );
        }

        for (final f in const ['enc_pubsec.pdf', 'enc_unknown_handler.pdf']) {
          test('$f: unsupported security handler', () async {
            final backend = FakePdfBackend(
              supportsNativePassword: nativePassword,
              pageSizes: const [Size(612, 792)],
            );
            await expectLater(
              PdfEngine(backend: backend).open(
                DocumentSource.bytes(readCorpus(f)),
                options: const OpenOptions(password: 'x'),
              ),
              throwsA(isA<EncryptionUnsupportedError>()),
            );
            expect(backend.opens, isEmpty);
            expect(backend.openDocs, isEmpty);
          });
        }
      },
    );
  }

  group('a file path', () {
    test('is parsed by the worker itself and opens natively by path', () async {
      final backend = _osBackend(
        'feat_labels.pdf',
        nativePassword: true,
        passwords: const {},
      );
      final h = await _open(backend, 'feat_labels.pdf', asFile: true);
      expect(backend.opens.single.path, '$corpusDir/feat_labels.pdf');
      expect(h.parts.map((p) => p.label), [
        'i',
        'ii',
        'iii',
        'A-1',
        'A-2',
        'A',
        'Cover',
      ]);
    });

    test('an encrypted file opened by path is rewritten from bytes', () async {
      const f = 'enc_aesv3_r6.pdf';
      final backend = _osBackend(f, nativePassword: false);
      final h = await _open(backend, f, asFile: true, password: passwords[f]);
      expect(h.hasStructure, isTrue);
      expect(backend.opens.single.bytes, isNotNull);
      expect(backend.opens.single.path, isNull);
    });
  });

  group('render-only fallback', () {
    final noPages = Uint8List.fromList(
      '%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n'
          .codeUnits,
    );

    test('a file the Dart layer cannot parse still opens', () async {
      final backend = FakePdfBackend(pageSizes: const [Size(612, 792)]);
      final h = await PdfEngine(backend: backend)
          .open(DocumentSource.bytes(noPages));
      addTearDown(h.close);
      expect(h.capabilities, {
        OfficeCapability.cancellation,
        OfficeCapability.renderPriority,
      });
      expect((h as PdfDocumentHandle).hasStructure, isFalse);
      expect(h.parts.single.label, isNull);
      expect(await h.loadText(0), isNull);
      expect(await h.loadLinks(0), isEmpty);
      expect(await h.loadOutline(), isEmpty);
      expect(
        (await h.renderTile(
          const TileRequest(
            partIndex: 0,
            region: Rect.fromLTWH(0, 0, 8, 8),
            scale: 1,
          ),
        )).width,
        8,
      );
    });

    test(
      'the native renderer still has the last word on corrupt files',
      () async {
        final backend = FakePdfBackend()
          ..openError = const PdfBackendException(
            PdfBackendErrorCode.corrupt,
            'not a pdf',
          );
        await expectLater(
          PdfEngine(backend: backend).open(DocumentSource.bytes(noPages)),
          throwsA(isA<CorruptDocumentError>()),
        );
      },
    );

    test('garbage that is not a PDF: native decides', () async {
      final backend = FakePdfBackend()
        ..openError = const PdfBackendException(
          PdfBackendErrorCode.corrupt,
          'not a pdf',
        );
      await expectLater(
        PdfEngine(backend: backend).open(
          DocumentSource.bytes(Uint8List.fromList('hello world'.codeUnits)),
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('a damaged file the OS cannot open', () {
    for (final nativePassword in [true, false]) {
      for (final f in const [
        'synth_repair_truncated.pdf',
        'synth_repair_bad_startxref.pdf',
      ]) {
        final renderer = nativePassword ? 'modern renderer' : 'old renderer';
        test('$f: opened from the Dart rewrite ($renderer)', () async {
          final doc = DartPdfDocument.open(readCorpus(f));
          expect(doc.wasRepaired, isTrue);
          final backend = FakePdfBackend(
            supportsNativePassword: nativePassword,
            pageSizes: doc.pageSizes,
          );
          // The OS accepts only a file with a sane tail: the rewrite.
          backend.openFilter = (bytes, path, password) =>
              path != null ||
                  (bytes != null && bytes.length == readCorpus(f).length)
              ? const PdfBackendException(PdfBackendErrorCode.corrupt, 'xref')
              : null;
          final h = await _open(backend, f);
          // A modern renderer is tried first and rescued; an old one, where
          // a failed open corrupts PDFium, never sees the original.
          expect(backend.opens, hasLength(nativePassword ? 2 : 1));
          expect(h.parts, hasLength(doc.pageCount));
          expect(h.hasStructure, isTrue);
        });
      }
    }
  });

  group('page count cross-check', () {
    const f = 'chrome_multipage.pdf';
    late DartPdfDocument doc;
    setUpAll(() => doc = DartPdfDocument.open(readCorpus(f)));

    test('the renderer has fewer pages: the native count rules', () async {
      final sizes = doc.pageSizes.take(doc.pageCount - 1).toList();
      final h = await _open(FakePdfBackend(pageSizes: sizes), f);
      expect(h.parts, hasLength(doc.pageCount - 1));
      expect(h.capabilities, contains(OfficeCapability.text));
      expect(await h.loadText(0), isNotNull);
      // Outline and link targets never point past the renderer's pages.
      for (final n in (await h.loadOutline()).expand((n) => n.flatten())) {
        final t = n.target;
        if (t is PartTarget) expect(t.part, lessThan(h.parts.length));
      }
    });

    test(
      'the renderer has more pages: text is off for the extra ones',
      () async {
        final sizes = [...doc.pageSizes, const Size(612, 792)];
        final h = await _open(FakePdfBackend(pageSizes: sizes), f);
        expect(h.parts, hasLength(doc.pageCount + 1));
        expect(await h.loadText(doc.pageCount), isNull);
        expect(await h.loadLinks(doc.pageCount), isEmpty);
        expect(await h.loadText(0), isNotNull);
        expect(h.parts.last.label, isNull);
      },
    );

    test('a page of another size is switched off', () async {
      final sizes = [...doc.pageSizes];
      sizes[1] = Size(sizes[1].width + 50, sizes[1].height);
      final h = await _open(FakePdfBackend(pageSizes: sizes), f);
      expect(await h.loadText(0), isNotNull);
      expect(await h.loadText(1), isNull);
      expect(h.parts[1].label, isNull);
      expect(h.parts[0].label, isNotNull);
    });

    test('Android-style whole-point sizes still match', () async {
      final sizes = [
        for (final s in doc.pageSizes)
          Size(s.width.roundToDouble(), s.height.roundToDouble()),
      ];
      final h = await _open(FakePdfBackend(pageSizes: sizes), f);
      for (var i = 0; i < h.parts.length; i++) {
        expect(await h.loadText(i), isNotNull, reason: 'page $i');
      }
    });
  });

  group('what the handle exposes', () {
    test(
      'labels become PartInfo.label; plain files get page numbers',
      () async {
        final h = await _open(
          _osBackend(
            'feat_labels.pdf',
            nativePassword: true,
            passwords: const {},
          ),
          'feat_labels.pdf',
        );
        expect(h.parts.map((p) => p.label), [
          'i',
          'ii',
          'iii',
          'A-1',
          'A-2',
          'A',
          'Cover',
        ]);
        final plain = await _open(
          _osBackend(
            'chrome_multipage.pdf',
            nativePassword: true,
            passwords: const {},
          ),
          'chrome_multipage.pdf',
        );
        expect(plain.parts.map((p) => p.label), [
          for (var i = 1; i <= plain.parts.length; i++) '$i',
        ]);
      },
    );

    test('capabilities with the Dart layer', () async {
      final h = await _open(
        _osBackend(
          'chrome_multipage.pdf',
          nativePassword: true,
          passwords: const {},
        ),
        'chrome_multipage.pdf',
      );
      expect(h.capabilities, {
        OfficeCapability.text,
        OfficeCapability.links,
        OfficeCapability.outline,
        OfficeCapability.cancellation,
        OfficeCapability.renderPriority,
      });
    });

    test('outline, links and named destinations', () async {
      final h = await _open(
        _osBackend('feat_dests.pdf', nativePassword: true, passwords: const {}),
        'feat_dests.pdf',
      );
      final outline = await h.loadOutline();
      expect(outline.map((n) => n.title), ['Intro', 'Chapter 2', 'Web']);
      expect((outline[0].target as PartTarget).part, 1);
      expect(outline[2].target, isA<UriTarget>());

      final links = await h.loadLinks(0);
      expect(links, hasLength(5));
      expect(links.first.target, isA<UriTarget>());
      expect(links.first.rects.single, isNot(Rect.zero));
      expect(links.every((l) => l.partIndex == 0), isTrue);
      expect(links.any((l) => l.target is PartTarget), isTrue);
      expect(await h.loadLinks(1), isEmpty);

      final named = await h.resolveNamedTarget('chap2') as PartTarget;
      expect(named.part, 2);
      expect(await h.resolveNamedTarget('no-such-destination'), isNull);
    });

    test('text: lines with boxes inside the page, in part points', () async {
      final h = await _open(
        _osBackend('feat_text.pdf', nativePassword: true, passwords: const {}),
        'feat_text.pdf',
      );
      final t = (await h.loadText(0))!;
      expect(t.partIndex, 0);
      expect(t.text, contains('Hello, World!'));
      final page = Offset.zero & h.parts[0].size;
      for (final f in t.fragments) {
        // Text that is meant to be invisible or off-page may sit outside.
        if (!page.inflate(2).overlaps(f.bounds)) continue;
        expect(f.charBoxes, isNotNull);
      }
      final hello = t.text.indexOf('Hello');
      final rects = t.rectsForRange(hello, hello + 5);
      expect(rects, isNotEmpty);
      expect(page.inflate(2).contains(rects.first.center), isTrue);
    });

    test('every corpus page keeps its text inside the page', () async {
      final expected = loadExpected();
      for (final f in expectedFiles(expected)) {
        if (pdfMentionsEncrypt(readCorpus(f))) continue;
        final doc = DartPdfDocument.open(readCorpus(f));
        final h = await _open(FakePdfBackend(pageSizes: doc.pageSizes), f);
        var total = 0;
        var outside = 0;
        for (var i = 0; i < h.parts.length; i++) {
          final t = await h.loadText(i);
          if (t == null) continue;
          final page = (Offset.zero & h.parts[i].size).inflate(3);
          for (final fr in t.fragments) {
            total++;
            if (!page.overlaps(fr.bounds)) outside++;
          }
        }
        expect(outside, lessThanOrEqualTo((total * 0.05).ceil()), reason: f);
      }
    });

    test('canCopyText follows the permissions', () async {
      var restricted = 0;
      for (final f in [...owner, ...userProtected]) {
        final doc = DartPdfDocument.open(readCorpus(f), password: passwords[f]);
        final h = await _open(
          _osBackend(f, nativePassword: true),
          f,
          password: owner.contains(f) ? null : passwords[f],
        );
        expect(h.canCopyText, doc.canCopyText, reason: f);
        if (!doc.canCopyText) restricted++;
      }
      // No fixture forbids copying (the permission bits are part of the key);
      // the handle simply follows the document.
      expect(restricted, 0);
      final open = await _open(
        FakePdfBackend(
          pageSizes: DartPdfDocument.open(readCorpus('chrome_multipage.pdf'))
              .pageSizes,
        ),
        'chrome_multipage.pdf',
      );
      expect(open.canCopyText, isTrue);
    });

    test('search finds known words, with rects inside the page', () async {
      final h = await _open(
        _osBackend('feat_text.pdf', nativePassword: true, passwords: const {}),
        'feat_text.pdf',
      );
      final page = (Offset.zero & h.parts[0].size).inflate(2);
      for (final (query, expectInText) in const [
        ('hello', 'Hello'),
        ('second line', 'second line'),
        ('FOURTH', 'fourth'),
      ]) {
        final hits = await h.search(SearchQuery(query)).toList();
        expect(hits, isNotEmpty, reason: query);
        expect(hits.first.partIndex, 0);
        expect(
          hits.first.context!.toLowerCase(),
          contains(expectInText.toLowerCase()),
        );
        expect(hits.first.rects, isNotEmpty);
        for (final r in hits.first.rects) {
          expect(page.contains(r.center), isTrue, reason: '$query $r');
        }
      }
      expect(await h.search(const SearchQuery('zzzqqq')).toList(), isEmpty);
    });

    test('search wraps over pages and can be cancelled', () async {
      final doc = DartPdfDocument.open(readCorpus('chrome_long_60p.pdf'));
      final h = await _open(
        FakePdfBackend(pageSizes: doc.pageSizes),
        'chrome_long_60p.pdf',
      );
      // A word taken from the document itself.
      final word = RegExp(r'[A-Za-z]{6,}')
          .firstMatch(doc.text(30).text)!
          .group(0)!;
      final hits = await h.search(SearchQuery(word), startPart: 30).toList();
      expect(hits, isNotEmpty);
      expect(hits.first.partIndex, 30);

      final source = CancellationSource();
      final seen = <SearchHit>[];
      await for (final hit in h.search(
        SearchQuery(word),
        cancel: source.token,
      )) {
        seen.add(hit);
        source.cancel();
      }
      expect(seen, hasLength(1));
    });

    test(
      'closing the handle stops the worker and later calls are benign',
      () async {
        final h = await _open(
          _osBackend(
            'feat_text.pdf',
            nativePassword: true,
            passwords: const {},
          ),
          'feat_text.pdf',
        );
        await h.close();
        expect(await h.loadText(0), isNull);
        expect(await h.loadLinks(0), isEmpty);
        expect(await h.loadOutline(), isEmpty);
        expect(await h.resolveNamedTarget('x'), isNull);
      },
    );

    test('text cancelled by its token throws', () async {
      final h = await _open(
        _osBackend('feat_text.pdf', nativePassword: true, passwords: const {}),
        'feat_text.pdf',
      );
      final s = CancellationSource()..cancel();
      await expectLater(
        h.loadText(0, cancel: s.token),
        throwsA(isA<OperationCancelledException>()),
      );
    });
  });

  group('open cancellation', () {
    test('cancelling an encrypted open leaves nothing behind', () async {
      const f = 'enc_aesv3_r6.pdf';
      final backend = _osBackend(f, nativePassword: false);
      final source = CancellationSource()..cancel();
      await expectLater(
        PdfEngine(backend: backend).open(
          DocumentSource.bytes(readCorpus(f)),
          options: OpenOptions(password: passwords[f], cancel: source.token),
        ),
        throwsA(isA<OperationCancelledException>()),
      );
      expect(backend.openDocs, isEmpty);
    });
  });
}
