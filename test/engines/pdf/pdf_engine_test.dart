// Host tests for the PDF engine over a fake render backend: lifecycle,
// cancellation, priority ordering, error mapping and the password flows. The
// real backends are covered by example_app/integration_test/pdf_backend_test.dart.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/backend/pdf_backend.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';
import 'package:office_viewer/src/engines/pdf/pdf_handle.dart';
import 'package:office_viewer/src/engines/pdf/pdf_structure.dart';
import 'package:office_viewer/src/engines/pdf/render_scheduler.dart';

import 'fake_pdf_backend.dart';
import 'fake_pdf_structure.dart';

const _plain = 'test/fixtures/pdf/quartz_single_a4.pdf';
const _file = DocumentSource.file(_plain);

TileRequest _req({
  int part = 0,
  Rect region = const Rect.fromLTWH(0, 0, 256, 256),
  double scale = 1,
  TilePriority priority = TilePriority.visible,
  bool background = false,
}) => TileRequest(
  partIndex: part,
  region: region,
  scale: scale,
  priority: priority,
  background: background,
);

bool _isTransparent(RenderedTile t) =>
    t is PixelTile && t.width == 1 && t.height == 1;

/// Waits (real time) until [condition] holds.
Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue);
}

/// Lets queued microtasks and zero-duration timers run.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  late FakePdfBackend backend;
  late PdfEngine engine;

  setUp(() {
    backend = FakePdfBackend(
      pageSizes: const [Size(612, 792), Size(792, 612), Size(100, 200)],
    );
    engine = PdfEngine(backend: backend, structure: PdfStructureProvider.none);
  });

  group('engine', () {
    test('only claims PDF and is available with a backend', () {
      expect(engine, isA<OfficeEngine>());
      expect(engine.id, 'pdf');
      expect(engine.formats, {OfficeFormat.pdf});
      expect(engine.supports(OfficeFormat.pdf), isTrue);
      expect(engine.supports(OfficeFormat.docx), isFalse);
      expect(engine.isAvailable, isTrue);
    });
  });

  group('open and lifecycle', () {
    test('parts come from the native page sizes (rotated, points)', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      expect(h.format, OfficeFormat.pdf);
      expect(h.parts, hasLength(3));
      expect(h.parts[1].size, const Size(792, 612));
      expect(h.parts[1].kind, PartKind.page);
      expect(h.partsFinal, isTrue);
      expect(h.maxConcurrentRenders, 2);
      expect(backend.opens.single.path, _plain);
      expect(backend.opens.single.bytes, isNull);
    });

    test('bytes are passed through and maxBytes is enforced', () async {
      final bytes = await File(_plain).readAsBytes();
      final h = await engine.open(DocumentSource.bytes(bytes));
      addTearDown(h.close);
      expect(backend.opens.single.bytes, bytes.length);
      await expectLater(
        engine.open(
          DocumentSource.bytes(bytes),
          options: const OpenOptions(maxBytes: 10),
        ),
        throwsA(
          isA<ResourceLimitError>().having((e) => e.limit, 'limit', 'maxBytes'),
        ),
      );
    });

    test('maxConcurrentRenders follows the backend (Apple: 3)', () async {
      backend.maxConcurrentRenders = 3;
      final h = await engine.open(_file);
      addTearDown(h.close);
      expect(h.maxConcurrentRenders, 3);
    });

    test('capabilities are render-only without a structure layer', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      expect(h.capabilities, {
        OfficeCapability.cancellation,
        OfficeCapability.renderPriority,
      });
      expect(await h.loadText(0), isNull);
      expect(await h.loadLinks(0), isEmpty);
      expect(await h.loadOutline(), isEmpty);
    });

    test('close releases the native document and is idempotent', () async {
      final h = await engine.open(_file);
      expect(h.isClosed, isFalse);
      await Future.wait([h.close(), h.close()]);
      await h.close();
      expect(h.isClosed, isTrue);
      expect(backend.closedDocs, hasLength(1));
      expect(backend.openDocs, isEmpty);
    });

    test('an already cancelled open throws and opens nothing', () async {
      final source = CancellationSource()..cancel();
      await expectLater(
        engine.open(_file, options: OpenOptions(cancel: source.token)),
        throwsA(isA<OperationCancelledException>()),
      );
      expect(backend.opens, isEmpty);
    });

    test('an open cancelled while the backend works closes the doc', () async {
      final source = CancellationSource();
      final slow = _SlowOpenBackend(backend, source);
      final e = PdfEngine(backend: slow, structure: PdfStructureProvider.none);
      await expectLater(
        e.open(_file, options: OpenOptions(cancel: source.token)),
        throwsA(isA<OperationCancelledException>()),
      );
      expect(backend.openDocs, isEmpty);
    });

    test('a missing file is a typed corrupt error', () async {
      await expectLater(
        engine.open(const DocumentSource.file('test/fixtures/pdf/nope.pdf')),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('an empty document is corrupt', () async {
      await expectLater(
        engine.open(DocumentSource.bytes(Uint8List(0))),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('error mapping', () {
    Future<Object?> openError(PdfBackendErrorCode code) async {
      backend.openError = PdfBackendException(code, 'boom');
      try {
        await engine.open(_file);
      } catch (e) {
        return e;
      }
      return null;
    }

    test('backend failures become typed errors', () async {
      expect(
        await openError(PdfBackendErrorCode.corrupt),
        isA<CorruptDocumentError>(),
      );
      expect(
        await openError(PdfBackendErrorCode.notFound),
        isA<CorruptDocumentError>(),
      );
      expect(
        await openError(PdfBackendErrorCode.limit),
        isA<ResourceLimitError>(),
      );
      expect(
        await openError(PdfBackendErrorCode.unsupported),
        isA<UnsupportedFormatError>(),
      );
      expect(
        await openError(PdfBackendErrorCode.unavailable),
        isA<EngineUnavailableError>(),
      );
      expect(
        await openError(PdfBackendErrorCode.unknown),
        isA<CorruptDocumentError>(),
      );
    });

    test('the cause of a mapped error is kept', () async {
      final e = await openError(PdfBackendErrorCode.corrupt);
      expect((e as OfficeError).cause, isA<PdfBackendException>());
    });

    test('a render failure is a corrupt error with its cause', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      backend.renderErrors.add(
        const PdfBackendException(PdfBackendErrorCode.unknown, 'bad page'),
      );
      await expectLater(
        h.renderTile(_req()),
        throwsA(
          isA<CorruptDocumentError>().having(
            (e) => e.cause,
            'cause',
            isA<PdfBackendException>(),
          ),
        ),
      );
    });

    test('a bad page index is corrupt', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      for (final i in [-1, 3]) {
        await expectLater(
          h.renderTile(_req(part: i)),
          throwsA(isA<CorruptDocumentError>()),
        );
      }
    });
  });

  group('passwords (native)', () {
    setUp(() => backend.userPassword = 'open-sesame');

    test('no password -> PasswordRequiredError (not "incorrect")', () async {
      await expectLater(
        engine.open(_file),
        throwsA(
          isA<PasswordRequiredError>().having(
            (e) => e is IncorrectPasswordError,
            'incorrect',
            isFalse,
          ),
        ),
      );
    });

    test('wrong password -> IncorrectPasswordError', () async {
      await expectLater(
        engine.open(_file, options: const OpenOptions(password: 'nope')),
        throwsA(isA<IncorrectPasswordError>()),
      );
    });

    test('correct password opens and renders', () async {
      final h = await engine.open(
        _file,
        options: const OpenOptions(password: 'open-sesame'),
      );
      addTearDown(h.close);
      expect(backend.opens.single.password, 'open-sesame');
      final tile = await h.renderTile(_req());
      expect(tile.width, 256);
    });

    test('a failed attempt leaves no document open', () async {
      await engine
          .open(_file, options: const OpenOptions(password: 'x'))
          .then<void>((_) {}, onError: (Object _) {});
      expect(backend.openDocs, isEmpty);
    });
  });

  group('passwords (no native support, no Dart layer)', () {
    setUp(() {
      backend
        ..supportsNativePassword = false
        ..userPassword = 'open-sesame';
    });

    test('no password -> PasswordRequiredError', () async {
      await expectLater(
        engine.open(_file),
        throwsA(
          isA<PasswordRequiredError>().having(
            (e) => e is IncorrectPasswordError,
            'incorrect',
            isFalse,
          ),
        ),
      );
    });

    test('a password without a Dart layer is EncryptionUnsupported', () async {
      await expectLater(
        engine.open(_file, options: const OpenOptions(password: 'open-sesame')),
        throwsA(isA<EncryptionUnsupportedError>()),
      );
    });
  });

  group('structure seam: open flow', () {
    PdfEngine engineWith(FakePdfStructureProvider p) =>
        PdfEngine(backend: backend, structure: p);

    test('capabilities, labels, text, links and outline', () async {
      final structure = FakePdfStructure();
      final provider = FakePdfStructureProvider(structure: structure);
      final h = await engineWith(provider).open(_file);
      expect(
        h.capabilities,
        containsAll([
          OfficeCapability.text,
          OfficeCapability.links,
          OfficeCapability.outline,
          OfficeCapability.cancellation,
          OfficeCapability.renderPriority,
        ]),
      );
      expect(h.parts.map((p) => p.label), ['i', 'ii', 'iii']);
      expect((await h.loadText(1))?.text, 'page 1');
      expect(await h.loadLinks(0), hasLength(2));
      expect((await h.loadOutline()).single.title, 'a');
      await h.close();
      expect(structure.disposed, isTrue);
    });

    test('a parse that fails leaves the document render-only', () async {
      final provider = FakePdfStructureProvider(error: StateError('bad'));
      final h = await engineWith(provider).open(_file);
      addTearDown(h.close);
      expect(h.capabilities, {
        OfficeCapability.cancellation,
        OfficeCapability.renderPriority,
      });
      expect(h.parts.every((p) => p.label == null), isTrue);
      expect(await h.loadText(0), isNull);
      expect(provider.session!.discards, 0);
    });

    test('a corrupt Dart parse still opens render-only', () async {
      final provider = FakePdfStructureProvider(
        error: const CorruptDocumentError('no xref'),
      );
      final h = await engineWith(provider).open(_file);
      addTearDown(h.close);
      expect(h.capabilities, isNot(contains(OfficeCapability.text)));
      expect(h.parts, hasLength(3));
    });

    test('native and Dart open at the same time when not encrypted', () async {
      final gate = Completer<void>();
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(),
        gate: gate.future,
      );
      final opening = engineWith(provider).open(_file);
      await _until(() => backend.opens.isNotEmpty);
      expect(backend.opens, hasLength(1)); // native is already open
      gate.complete();
      final h = await opening;
      addTearDown(h.close);
      expect(backend.opens, hasLength(1));
    });

    test('an encrypted-looking file waits for the Dart verdict', () async {
      final gate = Completer<void>();
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(),
        looksEncrypted: true,
        gate: gate.future,
      );
      final opening = engineWith(provider).open(_file);
      // Real file I/O precedes the parse: give it time to get that far.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(backend.opens, isEmpty);
      gate.complete();
      final h = await opening;
      addTearDown(h.close);
      expect(backend.opens, hasLength(1));
    });

    test('the Dart password errors come before any native open', () async {
      for (final error in <Object>[
        const PasswordRequiredError(),
        const IncorrectPasswordError(),
        const EncryptionUnsupportedError('pubsec'),
      ]) {
        backend.opens.clear();
        final provider = FakePdfStructureProvider(
          error: error,
          looksEncrypted: true,
        );
        await expectLater(
          engineWith(provider).open(_file),
          throwsA(isA<OfficeError>().having((e) => e, 'error', same(error))),
        );
        expect(backend.opens, isEmpty);
        expect(provider.session!.discards, 1);
      }
    });

    test('a late Dart password error closes the speculative open', () async {
      // The probe said "plain" but the parse found encryption.
      final provider = FakePdfStructureProvider(
        error: const IncorrectPasswordError(),
      );
      await expectLater(
        engineWith(provider).open(_file),
        throwsA(isA<IncorrectPasswordError>()),
      );
      expect(backend.openDocs, isEmpty);
      expect(backend.closedDocs, hasLength(1));
    });

    test('the password is handed to the Dart layer and the backend', () async {
      backend.userPassword = 'open-sesame';
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(encrypted: true),
        looksEncrypted: true,
      );
      final h = await engineWith(provider)
          .open(_file, options: const OpenOptions(password: 'open-sesame'));
      addTearDown(h.close);
      expect(provider.passwordSeen, 'open-sesame');
      expect(backend.opens.single.password, 'open-sesame');
      expect(provider.structure!.disposed, isFalse);
      expect((provider.structure as FakePdfStructure).rewrites, 0);
    });

    test('canCopyText is exposed on the handle', () async {
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(copyAllowed: false),
      );
      final h = await engineWith(provider).open(_file) as PdfDocumentHandle;
      addTearDown(h.close);
      expect(h.canCopyText, isFalse);
      expect(h.hasStructure, isTrue);
      // Text is still there (search, highlight): only copying is restricted.
      expect(await h.loadText(0), isNotNull);

      final plain = await engine.open(_file) as PdfDocumentHandle;
      addTearDown(plain.close);
      expect(plain.canCopyText, isTrue);
      expect(plain.hasStructure, isFalse);
    });

    test('trimMemory reaches the structure', () async {
      final structure = FakePdfStructure();
      final h = await engineWith(FakePdfStructureProvider(structure: structure))
          .open(_file);
      addTearDown(h.close);
      h.trimMemory();
      expect(structure.trims, 1);
    });

    test('resolveNamedTarget goes through the structure', () async {
      final h = await engineWith(
        FakePdfStructureProvider(structure: FakePdfStructure()),
      ).open(_file);
      addTearDown(h.close);
      expect(await h.resolveNamedTarget('x'), const PartTarget(2));
      expect(await h.resolveNamedTarget('y'), isNull); // page 77 is not there
    });
  });

  group('structure seam: Dart vs native pages', () {
    PdfEngine engineWith(FakePdfStructureProvider p) =>
        PdfEngine(backend: backend, structure: p);

    test('fewer Dart pages: features only for the matched pages', () async {
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(
          sizes: const [Size(612, 792)],
          pageLabels: const ['a'],
        ),
      );
      final h = await engineWith(provider).open(_file);
      addTearDown(h.close);
      expect(h.parts, hasLength(3)); // the renderer's count rules
      expect(h.parts.map((p) => p.label), ['a', null, null]);
      expect(h.capabilities, contains(OfficeCapability.text));
      expect(await h.loadText(0), isNotNull);
      expect(await h.loadText(1), isNull);
      expect(await h.loadLinks(2), isEmpty);
      expect(await h.loadLinks(0), isNotEmpty);
    });

    test('more Dart pages: the extra ones are ignored', () async {
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(
          sizes: const [
            Size(612, 792),
            Size(792, 612),
            Size(100, 200),
            Size(10, 10),
          ],
          pageLabels: const ['a', 'b', 'c', 'd'],
        ),
      );
      final h = await engineWith(provider).open(_file);
      addTearDown(h.close);
      expect(h.parts, hasLength(3));
      expect(h.parts.map((p) => p.label), ['a', 'b', 'c']);
      expect(await h.loadText(2), isNotNull);
    });

    test('a page of a different size is switched off', () async {
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(
          sizes: const [Size(612, 792), Size(612, 792), Size(100.4, 199.6)],
        ),
      );
      final h = await engineWith(provider).open(_file);
      addTearDown(h.close);
      expect(h.parts.map((p) => p.label), ['i', null, 'iii']);
      expect(await h.loadText(1), isNull);
      // Android reports whole points: a rounding step is not a mismatch.
      expect(await h.loadText(2), isNotNull);
    });

    test('native sizes stay authoritative for the parts', () async {
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(
          sizes: const [Size(612.2, 791.8), Size(792, 612), Size(100, 200)],
        ),
      );
      final h = await engineWith(provider).open(_file);
      addTearDown(h.close);
      expect(h.parts.first.size, const Size(612, 792));
    });

    test('targets beyond the renderer pages are dropped', () async {
      final provider = FakePdfStructureProvider(structure: FakePdfStructure());
      final h = await engineWith(provider).open(_file);
      addTearDown(h.close);
      // Page 1's link points at page 99: gone; the URI link stays.
      final links = await h.loadLinks(1);
      expect(links, hasLength(1));
      expect(links.single.target, isA<UriTarget>());
      final outline = await h.loadOutline();
      expect(outline.single.target, const PartTarget(0));
      expect(outline.single.children.single.target, isNull);
    });
  });

  group('structure seam: decrypt and rewrite', () {
    setUp(() {
      backend
        ..supportsNativePassword = false
        ..userPassword = 'open-sesame';
    });

    PdfEngine engineWith(FakePdfStructureProvider p) =>
        PdfEngine(backend: backend, structure: p);
    FakePdfStructureProvider provider(FakePdfStructure s) =>
        FakePdfStructureProvider(structure: s);

    test('an encrypted file is opened from the rewrite', () async {
      final structure = FakePdfStructure(encrypted: true);
      final provider = FakePdfStructureProvider(
        structure: structure,
        looksEncrypted: true,
      );
      final h = await engineWith(provider)
          .open(_file, options: const OpenOptions(password: 'open-sesame'));
      addTearDown(h.close);
      expect(structure.rewrites, 1);
      expect(backend.opens, hasLength(1)); // never tried natively
      expect(backend.opens.single.bytes, '%PDF-1.7 plain'.length);
      expect(backend.opens.single.password, isNull);
      expect((await h.renderTile(_req())).width, 256);
    });

    test('owner-only: no password and no prompt', () async {
      final structure = FakePdfStructure(encrypted: true);
      final h = await engineWith(
        FakePdfStructureProvider(structure: structure, looksEncrypted: true),
      ).open(_file);
      addTearDown(h.close);
      expect(structure.rewrites, 1);
      expect(h.parts, hasLength(3));
    });

    test('a failed rewrite says the PDF cannot be unlocked here', () async {
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(
          encrypted: true,
          rewriteError: const CorruptDocumentError('odd encryption dict'),
        ),
        looksEncrypted: true,
      );
      await expectLater(
        engineWith(provider)
            .open(_file, options: const OpenOptions(password: 'open-sesame')),
        throwsA(
          isA<PasswordRequiredError>()
              .having((e) => e is IncorrectPasswordError, 'incorrect', isFalse)
              .having(
                (e) => e.message,
                'message',
                contains("can't be unlocked on this Android version"),
              ),
        ),
      );
      expect(backend.openDocs, isEmpty);
    });

    test('a not-encrypted file opens as is, with no rewrite', () async {
      backend.userPassword = null;
      final structure = FakePdfStructure();
      final h = await engineWith(FakePdfStructureProvider(structure: structure))
          .open(_file);
      addTearDown(h.close);
      expect(structure.rewrites, 0);
      expect(backend.opens.single.path, _plain);
    });

    test('no native open before the Dart verdict on an old renderer', () async {
      // A constructor that fails on a damaged file corrupts PDFium on these
      // devices, so even a plain-looking file waits for the parse.
      backend.userPassword = null;
      final gate = Completer<void>();
      final provider = FakePdfStructureProvider(
        structure: FakePdfStructure(),
        gate: gate.future,
      );
      final opening = engineWith(provider).open(_file);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(backend.opens, isEmpty);
      gate.complete();
      final h = await opening;
      addTearDown(h.close);
      expect(backend.opens, hasLength(1));
      expect(backend.opens.single.path, _plain);
    });

    test('the probe said plain but it is encrypted: rewrite', () async {
      final structure = FakePdfStructure(encrypted: true);
      final h = await engineWith(provider(structure))
          .open(_file, options: const OpenOptions(password: 'open-sesame'));
      addTearDown(h.close);
      expect(structure.rewrites, 1);
      expect(backend.opens, hasLength(1));
      expect(backend.openDocs, hasLength(1));
    });

    test('a repaired file goes to the rewrite first', () async {
      backend.userPassword = null;
      final structure = FakePdfStructure(repaired: true);
      final h = await engineWith(provider(structure)).open(_file);
      addTearDown(h.close);
      expect(structure.rewrites, 1);
      expect(backend.opens, hasLength(1));
      expect(backend.opens.single.path, isNull); // never the original
    });

    test('no rescue after a failed native open', () async {
      backend.userPassword = null;
      backend.openError = const PdfBackendException(
        PdfBackendErrorCode.corrupt,
        'bad',
      );
      final structure = FakePdfStructure();
      await expectLater(
        engineWith(provider(structure)).open(_file),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(structure.rewrites, 0);
      expect(backend.opens, hasLength(1));
    });

    test('an unpacked file the OS accepts is not rewritten', () async {
      backend.userPassword = null;
      final structure = FakePdfStructure();
      final h = await engineWith(provider(structure)).open(_file);
      addTearDown(h.close);
      expect(structure.rewrites, 0);
    });
  });

  group('structure seam: native passwords and rescue', () {
    PdfEngine engineWith(FakePdfStructureProvider p) =>
        PdfEngine(backend: backend, structure: p);

    test('the OS rejects a password the Dart layer accepted', () async {
      backend.userPassword = 'other'; // the fake's native check differs
      final structure = FakePdfStructure(encrypted: true);
      final h = await engineWith(
        FakePdfStructureProvider(structure: structure, looksEncrypted: true),
      ).open(_file, options: const OpenOptions(password: 'open-sesame'));
      addTearDown(h.close);
      expect(structure.rewrites, 1);
      expect(backend.opens, hasLength(2));
      expect(backend.opens.first.password, 'open-sesame');
      expect(backend.opens.last.bytes, isNotNull);
    });

    test('a file the OS calls corrupt is opened from a rewrite', () async {
      backend.openFilter = (bytes, path, password) => path == null
          ? null
          : const PdfBackendException(PdfBackendErrorCode.corrupt, 'xref');
      final structure = FakePdfStructure();
      final h = await engineWith(FakePdfStructureProvider(structure: structure))
          .open(_file);
      addTearDown(h.close);
      expect(structure.rewrites, 1);
      expect(h.parts, hasLength(3));
    });

    test('a failed rescue reports the original native error', () async {
      backend.openError = const PdfBackendException(
        PdfBackendErrorCode.corrupt,
        'xref',
      );
      final structure = FakePdfStructure(
        rewriteError: const CorruptDocumentError('no'),
      );
      await expectLater(
        engineWith(FakePdfStructureProvider(structure: structure)).open(_file),
        throwsA(
          isA<CorruptDocumentError>().having(
            (e) => e.cause,
            'cause',
            isA<PdfBackendException>(),
          ),
        ),
      );
    });

    test('other native failures are not rescued', () async {
      backend.openError = const PdfBackendException(
        PdfBackendErrorCode.limit,
        'big',
      );
      final structure = FakePdfStructure();
      await expectLater(
        engineWith(FakePdfStructureProvider(structure: structure)).open(_file),
        throwsA(isA<ResourceLimitError>()),
      );
      expect(structure.rewrites, 0);
    });

    test('a cancelled open discards the session and the document', () async {
      final source = CancellationSource();
      final provider = FakePdfStructureProvider(structure: FakePdfStructure());
      final e = PdfEngine(
        backend: _SlowOpenBackend(backend, source),
        structure: provider,
      );
      await expectLater(
        e.open(_file, options: OpenOptions(cancel: source.token)),
        throwsA(isA<OperationCancelledException>()),
      );
      expect(backend.openDocs, isEmpty);
      expect(provider.session!.discards, greaterThanOrEqualTo(1));
    });

    test('a failed open discards the session', () async {
      backend.openError = const PdfBackendException(
        PdfBackendErrorCode.limit,
        'big',
      );
      final provider = FakePdfStructureProvider(structure: FakePdfStructure());
      await expectLater(
        engineWith(provider).open(_file),
        throwsA(isA<ResourceLimitError>()),
      );
      expect(provider.session!.discards, 1);
    });
  });

  group('render', () {
    test('passes region, scale and a unique request id', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      final t1 = await h.renderTile(
        _req(region: const Rect.fromLTWH(10, 20, 100, 50), scale: 2),
      );
      await h.renderTile(_req());
      expect(t1.width, 200);
      expect(t1.height, 100);
      expect(backend.renders[0].region, const Rect.fromLTWH(10, 20, 100, 50));
      expect(backend.renders[0].scale, 2);
      expect(backend.renders[0].requestId, isNot(backend.renders[1].requestId));
    });

    test('the region is clipped to the part', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      final tile = await h.renderTile(
        _req(part: 2, region: const Rect.fromLTWH(50, 100, 256, 256)),
      );
      expect(
        backend.renders.single.region,
        const Rect.fromLTWH(50, 100, 50, 100),
      );
      expect(tile.width, 50);
      expect(tile.height, 100);
    });

    test('a region outside the part is a transparent tile', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      final tile = await h.renderTile(
        _req(region: const Rect.fromLTWH(5000, 5000, 10, 10)),
      );
      expect(_isTransparent(tile), isTrue);
      expect(backend.renders, isEmpty);
    });

    test('huge requests are scaled down to the tile pixel cap', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      final tile = await h.renderTile(
        _req(region: const Rect.fromLTWH(0, 0, 600, 600), scale: 8),
      );
      expect(tile.width, lessThanOrEqualTo(2048));
      expect(tile.height, lessThanOrEqualTo(2048));
    });

    test('out-of-memory retries at lower scale then gives up', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      const oom = PdfBackendException(PdfBackendErrorCode.outOfMemory, 'oom');
      backend.renderErrors.add(oom);
      final tile = await h.renderTile(_req(scale: 4));
      expect(tile.width, 512);
      expect(backend.renders.map((r) => r.scale), [4, 2]);
      expect(backend.trimCount, 1);

      backend.renderErrors.addAll([oom, oom, oom]);
      await expectLater(
        h.renderTile(_req(scale: 4)),
        throwsA(isA<ResourceLimitError>()),
      );
    });
  });

  group('render after close', () {
    test('renderTile after close is a benign transparent tile', () async {
      final h = await engine.open(_file);
      await h.close();
      expect(_isTransparent(await h.renderTile(_req())), isTrue);
    });

    test('a render in flight while closing is benign', () async {
      backend.autoComplete = false;
      final h = await engine.open(_file);
      final pending = h.renderTile(_req());
      await _settle();
      expect(backend.pendingRenders, hasLength(1));
      final closing = h.close();
      final tile = await pending; // must not throw
      await closing;
      expect(_isTransparent(tile), isTrue);
    });

    test('queued renders are answered benignly on close', () async {
      backend
        ..autoComplete = false
        ..maxConcurrentRenders = 1;
      final h = await engine.open(_file);
      final first = h.renderTile(_req());
      final second = h.renderTile(
        _req(region: const Rect.fromLTWH(1, 1, 8, 8)),
      );
      await _settle();
      expect(backend.renders, hasLength(1)); // the second waits in Dart
      await h.close();
      expect(_isTransparent(await first), isTrue);
      expect(_isTransparent(await second), isTrue);
      expect(backend.renders, hasLength(1));
    });

    test('the native error "closed" is benign even before close()', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      backend.renderErrors.add(
        const PdfBackendException(PdfBackendErrorCode.closed, 'closed'),
      );
      expect(_isTransparent(await h.renderTile(_req())), isTrue);
    });
  });

  group('cancellation', () {
    test('a token cancelled before the render throws without a call', () async {
      final h = await engine.open(_file);
      addTearDown(h.close);
      final source = CancellationSource()..cancel();
      await expectLater(
        h.renderTile(_req(), cancel: source.token),
        throwsA(isA<OperationCancelledException>()),
      );
      expect(backend.renders, isEmpty);
    });

    test('a queued request is dropped without reaching the backend', () async {
      backend
        ..autoComplete = false
        ..maxConcurrentRenders = 1;
      final h = await engine.open(_file);
      addTearDown(h.close);
      final running = h.renderTile(_req());
      final source = CancellationSource();
      final queued = h.renderTile(
        _req(region: const Rect.fromLTWH(0, 0, 8, 8)),
        cancel: source.token,
      );
      await _settle();
      source.cancel();
      await expectLater(queued, throwsA(isA<OperationCancelledException>()));
      expect(backend.cancelled, isEmpty);
      backend.completeNext();
      await running;
      await _settle();
      expect(backend.renders, hasLength(1));
    });

    test('a running request is cancelled natively and fails fast', () async {
      backend.autoComplete = false;
      final h = await engine.open(_file);
      addTearDown(h.close);
      final source = CancellationSource();
      final f = h.renderTile(_req(), cancel: source.token);
      final expectation = expectLater(
        f,
        throwsA(isA<OperationCancelledException>()),
      );
      await _settle();
      final id = backend.renders.single.requestId;
      source.cancel();
      await expectation;
      await _settle();
      expect(backend.cancelled, [id]);
    });

    test(
      'a native cancelled reply without our token is cancellation',
      () async {
        final h = await engine.open(_file);
        addTearDown(h.close);
        backend.renderErrors.add(
          const PdfBackendException(PdfBackendErrorCode.cancelled, 'c'),
        );
        await expectLater(
          h.renderTile(_req()),
          throwsA(isA<OperationCancelledException>()),
        );
      },
    );
  });

  group('priority ordering', () {
    test('visible tiles run before nearby, prefetch and thumbnail', () async {
      backend
        ..autoComplete = false
        ..maxConcurrentRenders = 1;
      final h = await engine.open(_file);
      addTearDown(h.close);

      Future<RenderedTile> go(TilePriority p, double x) => h.renderTile(
        _req(
          region: Rect.fromLTWH(x, 0, 8, 8),
          priority: p,
          background: p != TilePriority.visible && p != TilePriority.nearby,
        ),
      );

      final blocker = go(TilePriority.visible, 0); // takes the only slot
      final all = [
        go(TilePriority.thumbnail, 1),
        go(TilePriority.prefetch, 2),
        go(TilePriority.nearby, 3),
        go(TilePriority.visible, 4),
        go(TilePriority.visible, 5),
      ];
      await _settle();
      for (var i = 0; i < 6; i++) {
        backend.completeNext();
        await _settle();
      }
      await Future.wait([blocker, ...all]);
      // Started order: the blocker, then visible (FIFO), nearby, prefetch,
      // thumbnail.
      expect(backend.renders.map((r) => r.region.left), [0, 4, 5, 3, 2, 1]);
    });

    test('background never outranks foreground work', () {
      expect(RenderScheduler.rankOf(TilePriority.visible, background: true), 2);
      expect(RenderScheduler.rankOf(TilePriority.visible), 0);
      expect(
        RenderScheduler.rankOf(TilePriority.thumbnail, background: true),
        3,
      );
    });

    test('never more renders in flight than maxConcurrentRenders', () async {
      backend
        ..autoComplete = false
        ..maxConcurrentRenders = 2;
      final h = await engine.open(_file);
      addTearDown(h.close);
      final fs = [
        for (var i = 0; i < 8; i++)
          h.renderTile(_req(region: Rect.fromLTWH(i * 10.0, 0, 8, 8))),
      ];
      await _settle();
      while (backend.pendingRenders.isNotEmpty) {
        backend.completeNext();
        await _settle();
      }
      await Future.wait(fs);
      expect(backend.maxInFlight, 2);
      expect(backend.renders, hasLength(8));
    });
  });

  group('trimMemory', () {
    test('reaches the backend and is ignored after close', () async {
      final h = await engine.open(_file);
      h.trimMemory();
      await _settle();
      expect(backend.trimCount, 1);
      await h.close();
      h.trimMemory(aggressive: true);
      await _settle();
      expect(backend.trimCount, 1);
    });
  });
}

/// Wraps a backend so the open takes a moment, during which the test cancels.
class _SlowOpenBackend implements PdfRenderBackend {
  _SlowOpenBackend(this.inner, this.source);
  final FakePdfBackend inner;
  final CancellationSource source;

  @override
  Future<PdfOpenedDocument> openDocument({
    Uint8List? bytes,
    String? path,
    String? password,
    int? maxBytes,
  }) async {
    final doc = await inner.openDocument(
      bytes: bytes,
      path: path,
      password: password,
      maxBytes: maxBytes,
    );
    source.cancel();
    return doc;
  }

  @override
  Future<PdfBackendCapabilities> capabilities() => inner.capabilities();
  @override
  Future<PixelTile> renderTile({
    required int docId,
    required int page,
    required Rect region,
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
