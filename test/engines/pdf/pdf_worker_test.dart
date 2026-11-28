// The per-document worker of the PDF layer: the isolate implementation (the
// native one) and the inline one (web), over real corpus files. Both must
// answer with plain, sendable data and typed errors.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/worker/pdf_worker.dart';
import 'package:office_viewer/src/engines/pdf/worker/pdf_worker_inline.dart';
import 'package:office_viewer/src/engines/pdf/worker/pdf_worker_io.dart';

import 'dartpdf/support/corpus.dart';

typedef _Make = PdfWorker Function(PdfWorkerInput input);

void main() {
  final feat = jsonDecode(
    File('$corpusDir/feat_expected.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  for (final (name, make) in <(String, _Make)>[
    ('isolate worker', IsolatePdfWorker.new),
    ('inline worker', InlinePdfWorker.new),
  ]) {
    group(name, () {
      PdfWorker open(
        String file, {
        String? password,
        int? maxBytes,
        bool path = false,
      }) {
        final w = make(
          path && name == 'isolate worker'
              ? PdfWorkerInput(
                  path: '$corpusDir/$file',
                  password: password,
                  maxBytes: maxBytes,
                )
              : PdfWorkerInput(
                  bytes: readCorpus(file),
                  password: password,
                  maxBytes: maxBytes,
                ),
        );
        addTearDown(w.close);
        return w;
      }

      test('describes the document with plain data', () async {
        final w = open('feat_labels.pdf');
        final info = await w.opened;
        expect(info.pageCount, feat['feat_labels.pdf']['pages']);
        expect(info.labels, feat['feat_labels.pdf']['labels']);
        expect(info.pageSizes, hasLength(info.pageCount * 2));
        expect(info.isEncrypted, isFalse);
        expect(info.canCopyText, isTrue);
        expect(await w.mayBeEncrypted, isFalse);
      });

      test('a file path is read by the worker itself', () async {
        final w = open('feat_labels.pdf', path: true);
        expect((await w.opened).pageCount, 7);
      });

      test('text, links, outline and named destinations', () async {
        final t = open('feat_text.pdf');
        await t.opened;
        final text = await t.text(0);
        expect(text.partIndex, 0);
        expect(text.text, contains('Hello, World!'));
        expect(text.fragments, isNotEmpty);
        expect(text.fragments.first.charBoxes, isNotNull);

        final d = open('feat_dests.pdf');
        await d.opened;
        final links = await d.links(0);
        expect(links, hasLength(feat['feat_dests.pdf']['linkCount'][0]));
        expect(links.first.target, isA<UriTarget>());
        final outline = await d.outline();
        expect(outline.map((n) => n.title), ['Intro', 'Chapter 2', 'Web']);
        expect(outline.first.children.single.title, 'Detail');
        expect(await d.links(2), isEmpty);
        expect(await d.resolveNamed('chap2'), isA<PartTarget>());
        expect(await d.resolveNamed('nope'), isNull);
      });

      test('the early probe tells encrypted from plain files', () async {
        expect(await open('enc_aesv3_r6.pdf').mayBeEncrypted, isTrue);
        expect(
          await open('quartz_encrypted_rc4_40.pdf').mayBeEncrypted,
          isTrue,
        );
        expect(await open('chrome_multipage.pdf').mayBeEncrypted, isFalse);
        expect(
          await open('synth_xrefstream_basic.pdf').mayBeEncrypted,
          isFalse,
        );
      });

      test('typed open errors', () async {
        await expectLater(
          open('enc_aesv3_r6.pdf').opened,
          throwsA(
            isA<PasswordRequiredError>().having(
              (e) => e is IncorrectPasswordError,
              'incorrect',
              isFalse,
            ),
          ),
        );
        await expectLater(
          open('enc_aesv3_r6.pdf', password: 'nope').opened,
          throwsA(isA<IncorrectPasswordError>()),
        );
        await expectLater(
          open('enc_pubsec.pdf').opened,
          throwsA(isA<EncryptionUnsupportedError>()),
        );
        await expectLater(
          open('enc_unknown_handler.pdf').opened,
          throwsA(isA<EncryptionUnsupportedError>()),
        );
        final junk = make(
          PdfWorkerInput(
            bytes: Uint8List.fromList(utf8.encode('not a pdf at all')),
          ),
        );
        addTearDown(junk.close);
        await expectLater(junk.opened, throwsA(isA<CorruptDocumentError>()));
        expect(await junk.mayBeEncrypted, isFalse); // no /Encrypt in sight
        await expectLater(
          open('chrome_multipage.pdf', maxBytes: 100).opened,
          throwsA(
            isA<ResourceLimitError>().having(
              (e) => e.limit,
              'limit',
              'maxBytes',
            ),
          ),
        );
      });

      test('passwords: user and owner, AES-256 R6 with Unicode', () async {
        final pw = loadPasswords();
        for (final f in [
          'enc_aesv3_r6.pdf',
          'enc_aesv2_user.pdf',
          'enc_rc4_r3_128.pdf',
          'enc_aesv3_r6_unicode.pdf',
        ]) {
          final w = open(f, password: pw[f]);
          expect((await w.opened).isEncrypted, isTrue, reason: f);
        }
        // Owner-only opens with no password.
        final w = open('enc_aesv2_owner_only.pdf');
        expect((await w.opened).isEncrypted, isTrue);
        expect((await w.opened).canCopyText, isA<bool>());
      });

      test('decryptedBytes is a plain PDF with the same pages', () async {
        final pw = loadPasswords();
        final w = open(
          'enc_aesv3_r6_objstm.pdf',
          password: pw['enc_aesv3_r6_objstm.pdf'],
        );
        final info = await w.opened;
        final plain = await w.decryptedBytes();
        final doc = DartPdfDocument.open(plain);
        expect(doc.isEncrypted, isFalse);
        expect(doc.pageCount, info.pageCount);
        expect(pdfMentionsEncrypt(plain), isFalse);
      });

      test('a token cancelled up front throws and does no work', () async {
        final w = open('feat_text.pdf');
        await w.opened;
        final s = CancellationSource()..cancel();
        await expectLater(
          w.text(0, cancel: s.token),
          throwsA(isA<OperationCancelledException>()),
        );
        expect(await w.text(0), isNotNull); // the worker is fine
      });

      test('a cancelled queued request is dropped, the rest answer', () async {
        final w = open('chrome_long_60p.pdf');
        await w.opened;
        final source = CancellationSource();
        final first = w.text(0);
        final queued = w.text(1, cancel: source.token);
        final third = w.text(2);
        source.cancel();
        await expectLater(queued, throwsA(isA<OperationCancelledException>()));
        expect((await first).partIndex, 0);
        expect((await third).partIndex, 2);
      });

      test('close fails what is pending and later requests', () async {
        final w = open('chrome_long_60p.pdf');
        await w.opened;
        final pending = [for (var i = 0; i < 5; i++) w.text(i)];
        for (final p in pending) {
          p.ignore();
        }
        await w.close();
        await w.close(); // idempotent
        await expectLater(
          pending.last,
          throwsA(isA<OperationCancelledException>()),
        );
        await expectLater(
          w.text(0),
          throwsA(isA<OperationCancelledException>()),
        );
        w.trimMemory(); // no-op after close
      });

      test('closing while the open runs ends the open', () async {
        final w = make(
          PdfWorkerInput(bytes: readCorpus('chrome_long_60p.pdf')),
        );
        final opened = expectLater(
          w.opened,
          throwsA(isA<OperationCancelledException>()),
        );
        await w.close();
        await opened;
      });

      test('trimMemory keeps the document usable', () async {
        final w = open('feat_text.pdf');
        await w.opened;
        final before = await w.text(0);
        w.trimMemory();
        final after = await w.text(0);
        expect(after.text, before.text);
      });
    });
  }

  test('the error codec keeps type, message and limits', () {
    for (final e in <Object>[
      const PasswordRequiredError('x'),
      const IncorrectPasswordError('y'),
      const EncryptionUnsupportedError('z'),
      const ResourceLimitError('big', limit: 'maxBytes', actual: 2, max: 1),
      const CorruptDocumentError('bad'),
    ]) {
      final back = decodePdfWorkerError(
        encodePdfWorkerError(e, StackTrace.empty),
      );
      expect(back.runtimeType, e.runtimeType);
      expect((back as OfficeError).message, (e as OfficeError).message);
    }
    final limit = decodePdfWorkerError(
      encodePdfWorkerError(
        const ResourceLimitError('big', limit: 'maxBytes', actual: 2, max: 1),
        StackTrace.empty,
      ),
    ) as ResourceLimitError;
    expect([limit.limit, limit.actual, limit.max], ['maxBytes', 2, 1]);
    expect(
      decodePdfWorkerError(
        encodePdfWorkerError(StateError('s'), StackTrace.empty),
      ),
      isA<UnexpectedEngineError>(),
    );
  });
}
