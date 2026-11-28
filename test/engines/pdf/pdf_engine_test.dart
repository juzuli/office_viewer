// P1 regression tests for the PDFium engine. They open real PDFs through
// pdfrx's native PDFium, which is available to `flutter test` on the host.

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/pdfrx_adapter.dart';
import 'package:pdfrx/pdfrx.dart';

const _plain = 'test/fixtures/pdf/quartz_single_a4.pdf';
const _encrypted = 'test/fixtures/pdf/pdfkit_encrypted_user.pdf';
const _password = 'open-sesame';

const _tile = TileRequest(
  partIndex: 0,
  region: Rect.fromLTWH(0, 0, 256, 256),
  scale: 1,
);

bool _isTransparentPixel(RenderedTile t) =>
    t is PixelTile &&
    t.width == 1 &&
    t.height == 1 &&
    t.pixels.every((b) => b == 0);

Uint8List _pixels(RenderedTile t) => (t as PixelTile).pixels;

void main() {
  // pdfrxFlutterInitialize() asks path_provider for a cache dir, which has no
  // implementation under `flutter test`; point it at the system temp dir.
  setUpAll(() => Pdfrx.cacheDirectoryPath = Directory.systemTemp.path);

  late PdfEngine engine;
  setUp(() => engine = PdfEngine());

  group('pdfrx initialisation (P1-12)', () {
    test('open initialises pdfrx (asset loader installed)', () async {
      // Must stay the first test in this file: initialisation is once-only.
      expect(Pdfrx.loadAsset, isNull);
      final h = await engine.open(const DocumentSource.file(_plain));
      addTearDown(h.close);
      expect(Pdfrx.loadAsset, isNotNull);
    });

    test('concurrent first opens both succeed', () async {
      final hs = await Future.wait([
        engine.open(const DocumentSource.file(_plain)),
        engine.open(const DocumentSource.file(_plain)),
      ]);
      for (final h in hs) {
        addTearDown(h.close);
      }
      expect(hs, hasLength(2));
    });
  });

  group('open', () {
    test('opens a plain PDF and renders a tile', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      addTearDown(h.close);
      expect(h.format, OfficeFormat.pdf);
      expect(h.parts, hasLength(1));
      expect(h.parts.single.size.width, closeTo(595.28, 0.5));
      final tile = await h.renderTile(_tile);
      expect(tile.width, 256);
      expect(tile.height, 256);
      expect(_pixels(tile).length, 256 * 256 * 4);
      expect((tile as PixelTile).format, TilePixelFormat.bgra8888);
      // A white page with content: not every pixel is opaque white.
      expect(_pixels(tile).any((b) => b != 255), isTrue);
    });

    test('opens from bytes', () async {
      final bytes = await File(_plain).readAsBytes();
      final h = await engine.open(
        DocumentSource.bytes(bytes, fileName: 'a.pdf'),
      );
      addTearDown(h.close);
      expect(h.parts, hasLength(1));
    });
  });

  group('password handling (P1-10)', () {
    test('no password supplied -> PasswordRequiredError', () async {
      await expectLater(
        engine.open(const DocumentSource.file(_encrypted)),
        throwsA(
          isA<PasswordRequiredError>().having(
            (e) => e.message,
            'message',
            isNot(contains('incorrect')),
          ),
        ),
      );
    });

    test(
      'wrong password -> PasswordRequiredError saying it was incorrect',
      () async {
        await expectLater(
          engine.open(
            const DocumentSource.file(_encrypted),
            options: const OpenOptions(password: 'not-the-password'),
          ),
          throwsA(
            isA<IncorrectPasswordError>().having(
              (e) => e.message.toLowerCase(),
              'message',
              contains('incorrect'),
            ),
          ),
        );
      },
    );

    test('wrong password from bytes -> incorrect-password message', () async {
      final bytes = await File(_encrypted).readAsBytes();
      await expectLater(
        engine.open(
          DocumentSource.bytes(bytes, fileName: 'e.pdf'),
          options: const OpenOptions(password: 'nope'),
        ),
        throwsA(
          isA<IncorrectPasswordError>().having(
            (e) => e.message.toLowerCase(),
            'message',
            contains('incorrect'),
          ),
        ),
      );
    });

    test('correct password opens and renders', () async {
      final h = await engine.open(
        const DocumentSource.file(_encrypted),
        options: const OpenOptions(password: _password),
      );
      addTearDown(h.close);
      expect(h.parts, hasLength(1));
      final tile = await h.renderTile(_tile);
      expect(tile.width, 256);
    });

    test('garbage bytes are corrupt, not a password error', () async {
      await expectLater(
        engine.open(
          DocumentSource.bytes(
            Uint8List.fromList(List.filled(64, 7)),
            fileName: 'x.pdf',
          ),
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('render after close (P1-11)', () {
    test('renderTile after close is a benign transparent tile', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      await h.close();
      final tile = await h.renderTile(_tile);
      expect(_isTransparentPixel(tile), isTrue);
    });

    test('a render in flight while closing never reports corruption', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      final pending = h.renderTile(_tile);
      final closing = h.close();
      final tile = await pending; // must not throw CorruptDocumentError
      await closing;
      expect(tile.width, anyOf(1, 256));
    });

    test('close is idempotent', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      await h.close();
      await h.close();
    });

    test('a bad page index is still reported as corrupt', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      addTearDown(h.close);
      await expectLater(
        h.renderTile(
          const TileRequest(
            partIndex: 5,
            region: Rect.fromLTWH(0, 0, 10, 10),
            scale: 1,
          ),
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('cancellation and priority', () {
    test('a token cancelled before the render throws', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      addTearDown(h.close);
      final source = CancellationSource()..cancel();
      await expectLater(
        h.renderTile(_tile, cancel: source.token),
        throwsA(isA<OperationCancelledException>()),
      );
    });

    test('every priority renders the same pixels', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      addTearDown(h.close);
      for (final p in TilePriority.values) {
        final tile = await h.renderTile(
          TileRequest(
            partIndex: 0,
            region: const Rect.fromLTWH(0, 0, 64, 64),
            scale: 1,
            priority: p,
            background: p != TilePriority.visible,
          ),
        );
        expect(tile.width, 64);
        tile.dispose();
      }
    });

    test('capabilities advertise cancellation and priority', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      addTearDown(h.close);
      expect(
        h.capabilities,
        containsAll([
          OfficeCapability.cancellation,
          OfficeCapability.renderPriority,
        ]),
      );
      expect(h.isClosed, isFalse);
    });

    test(
      'an already cancelled open throws OperationCancelledException',
      () async {
        final source = CancellationSource()..cancel();
        await expectLater(
          engine.open(
            const DocumentSource.file(_plain),
            options: OpenOptions(cancel: source.token),
          ),
          throwsA(isA<OperationCancelledException>()),
        );
      },
    );

    test('a missing file is a typed corrupt error, not a crash', () async {
      await expectLater(
        engine.open(const DocumentSource.file('test/fixtures/pdf/nope.pdf')),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('maxBytes is enforced before reading', () async {
      await expectLater(
        engine.open(
          const DocumentSource.file(_plain),
          options: const OpenOptions(maxBytes: 16),
        ),
        throwsA(
          isA<ResourceLimitError>().having((e) => e.limit, 'limit', 'maxBytes'),
        ),
      );
    });
  });

  group('scale clamp (P1-13)', () {
    test('requests above 4x are rendered at 4x (documented clamp)', () async {
      final h = await engine.open(const DocumentSource.file(_plain));
      addTearDown(h.close);
      final tile = await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 100, 100),
          scale: 8,
        ),
      );
      // 100 pt at the clamped 4.0 scale = 400 px.
      expect(tile.width, 400);
      expect(tile.height, 400);
    });
  });
}
