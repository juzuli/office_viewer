import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

const _src = DocumentSource.file('a.docx');
const _req = TileRequest(
  partIndex: 0,
  region: Rect.fromLTWH(0, 0, 4, 4),
  scale: 1,
);

void main() {
  group('configuration', () {
    test('part sizes, kinds and names', () async {
      final engine = FakeOfficeEngine(
        partCount: 3,
        kind: PartKind.slide,
        partSize: const Size(100, 50),
        partSizes: const [Size(10, 10)],
        partKinds: const [PartKind.sheet],
      );
      final h = await engine.open(_src);
      expect(h.parts.map((p) => p.size), const [
        Size(10, 10),
        Size(100, 50),
        Size(100, 50),
      ]);
      expect(h.parts.map((p) => p.kind), [
        PartKind.sheet,
        PartKind.slide,
        PartKind.slide,
      ]);
      expect(h.parts.first.name, 'Sheet1');
      expect(h.parts[1].name, isNull);
      expect(h.parts.map((p) => p.index), [0, 1, 2]);
      expect(engine.id, 'fake');
      expect(FakeOfficeEngine(engineId: 'x').id, 'x');
    });

    test('capabilities follow what is configured', () async {
      final plain = await FakeOfficeEngine().open(_src);
      expect(plain.capabilities, {
        OfficeCapability.cancellation,
        OfficeCapability.renderPriority,
      });
      final rich = await FakeOfficeEngine(
        partTexts: const ['a'],
        links: const {0: []},
        outline: const [OutlineNode(title: 't')],
        progressiveInitialParts: 1,
      ).open(_src);
      expect(
        rich.capabilities,
        containsAll([
          OfficeCapability.text,
          OfficeCapability.links,
          OfficeCapability.outline,
          OfficeCapability.progressiveParts,
        ]),
      );
    });

    test('text becomes one fragment per line with geometry', () async {
      final h = await FakeOfficeEngine(partTexts: const ['ab\ncd\n\nef'])
          .open(_src);
      final text = (await h.loadText(0))!;
      expect(text.fragments, hasLength(3));
      expect(text.fragments.first.bounds, const Rect.fromLTWH(36, 36, 12, 14));
      expect(text.fragments[1].bounds.top, 50);
      expect(text.rectsForRange(3, 5).single, text.fragments[1].bounds);
      expect(await h.loadText(5), isA<PartText>());
      expect((await h.loadText(5))!.text, isEmpty);
    });

    test('maxConcurrentRenders and formats are configurable', () async {
      final engine = FakeOfficeEngine(
        maxConcurrentRenders: 7,
        formats: {OfficeFormat.pdf},
      );
      expect(
        (await engine.open(const DocumentSource.file('a.pdf')))
            .maxConcurrentRenders,
        7,
      );
      expect(engine.supports(OfficeFormat.pdf), isTrue);
      expect(engine.supports(OfficeFormat.docx), isFalse);
      // A single-format fake takes whatever it is routed.
      expect((await engine.open(_src)).format, OfficeFormat.pdf);
    });

    test('unknown names are unsupported, MIME types are a fallback', () async {
      final engine = FakeOfficeEngine();
      await expectLater(
        engine.open(const DocumentSource.file('mystery.bin')),
        throwsA(isA<UnsupportedFormatError>()),
      );
      final h = await engine.open(
        const DocumentSource.file('mystery', mimeType: 'application/pdf'),
      );
      expect(h.format, OfficeFormat.pdf);
    });
  });

  group('behaviour', () {
    test('request log records every render and can be cleared', () async {
      final engine = FakeOfficeEngine();
      final h = await engine.open(_src);
      (await h.renderTile(_req)).dispose();
      expect(engine.requestLog, [_req]);
      engine.clearRequestLog();
      expect(engine.requestLog, isEmpty);
      expect(() => engine.requestLog.add(_req), throwsUnsupportedError);
    });

    test('openDelay is cancellable', () async {
      final engine = FakeOfficeEngine(openDelay: const Duration(seconds: 5));
      final source = CancellationSource();
      final future = engine.open(
        _src,
        options: OpenOptions(cancel: source.token),
      );
      Timer(const Duration(milliseconds: 5), source.cancel);
      await expectLater(future, throwsA(isA<OperationCancelledException>()));
      expect(engine.openCount, 1);
      expect(engine.handles, isEmpty);
    });

    test('password requirement and attempts log', () async {
      final engine = FakeOfficeEngine(requiredPassword: 'pw');
      await expectLater(
        engine.open(_src),
        throwsA(isA<PasswordRequiredError>()),
      );
      await expectLater(
        engine.open(_src, options: const OpenOptions(password: 'bad')),
        throwsA(isA<IncorrectPasswordError>()),
      );
      await engine.open(_src, options: const OpenOptions(password: 'pw'));
      expect(engine.passwordAttempts, [null, 'bad', 'pw']);
      expect(engine.handles, hasLength(1));
    });

    test('failure injection for open and tiles', () async {
      await expectLater(
        FakeOfficeEngine(openError: const CorruptDocumentError('x')).open(_src),
        throwsA(isA<CorruptDocumentError>()),
      );
      final h = await FakeOfficeEngine(tileError: StateError('t')).open(_src);
      await expectLater(h.renderTile(_req), throwsStateError);

      final flaky = FakeOfficeEngine(tileFailuresPerRequest: 2);
      final fh = await flaky.open(_src);
      await expectLater(fh.renderTile(_req), throwsStateError);
      await expectLater(fh.renderTile(_req), throwsStateError);
      expect((await fh.renderTile(_req)).width, 4);
      // A different request has its own failure budget.
      await expectLater(
        fh.renderTile(
          const TileRequest(
            partIndex: 1,
            region: Rect.fromLTWH(0, 0, 4, 4),
            scale: 1,
          ),
        ),
        throwsStateError,
      );
    });

    test('tileDelay is cancellable and tiles are RGBA PixelTiles', () async {
      final engine = FakeOfficeEngine(tileDelay: const Duration(seconds: 5));
      final h = await engine.open(_src);
      final source = CancellationSource();
      final future = h.renderTile(_req, cancel: source.token);
      Timer(const Duration(milliseconds: 5), source.cancel);
      await expectLater(future, throwsA(isA<OperationCancelledException>()));

      final quick = await FakeOfficeEngine().open(_src);
      final tile = await quick.renderTile(
        const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 10, 20),
          scale: 2,
        ),
      );
      expect((tile.width, tile.height), (20, 40));
      expect((tile as PixelTile).format, TilePixelFormat.rgba8888);
      expect(tile.pixels[0], 160, reason: 'top-left edge pixel is grey');
      expect(tile.pixels[(5 * 20 + 5) * 4], 255);
    });

    test('tile size is clamped to 4096 px per side', () async {
      final h = await FakeOfficeEngine().open(_src);
      final tile = await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 5000, 1),
          scale: 1,
        ),
      );
      expect(tile.width, 4096);
    });

    test('progressive parts publish updates; close ends the stream', () async {
      final engine = FakeOfficeEngine(partCount: 4, progressiveInitialParts: 1);
      final h = await engine.open(_src) as FakeDocumentHandle;
      expect(h.partsFinal, isFalse);
      expect(h.estimatedPartCount, 4);
      final updates = <PartsUpdate>[];
      final sub = h.partsUpdates.listen(updates.add);
      h.appendParts(2);
      h.appendParts(10, isFinal: true);
      await Future<void>.delayed(Duration.zero);
      expect(updates.map((u) => u.parts.length), [3, 4]);
      expect(updates.first.changed, {1, 2});
      expect(updates.last.isFinal, isTrue);
      expect(h.partsFinal, isTrue);
      expect(h.estimatedPartCount, isNull);
      await h.close();
      await sub.cancel();
      h.appendParts(1); // after close: harmless
    });

    test('close is idempotent and counted', () async {
      final h = await FakeOfficeEngine().open(_src) as FakeDocumentHandle;
      expect(h.isClosed, isFalse);
      await h.close();
      await h.close();
      expect(h.isClosed, isTrue);
      expect(h.closeCalls, 2);
    });
  });

  group('OfficeDocumentHandle defaults', () {
    test('a minimal subclass gets sensible defaults', () async {
      final h = _MinimalHandle();
      expect(h.capabilities, isEmpty);
      expect(h.partsFinal, isTrue);
      expect(h.estimatedPartCount, isNull);
      expect(h.maxConcurrentRenders, 2);
      expect(await h.partsUpdates.toList(), isEmpty);
      expect(await h.loadText(0), isNull);
      expect(await h.loadLinks(0), isEmpty);
      expect(await h.loadOutline(), isEmpty);
      expect(await h.resolveNamedTarget('x'), isNull);
      expect(await h.search(const SearchQuery('x')).toList(), isEmpty);
      h.trimMemory(aggressive: true);
    });

    test('a minimal engine gets isAvailable, supports and warmUp', () async {
      final e = _MinimalEngine();
      expect(e.isAvailable, isTrue);
      expect(e.supports(OfficeFormat.pdf), isTrue);
      expect(e.supports(OfficeFormat.docx), isFalse);
      await e.warmUp();
    });
  });
}

class _MinimalHandle extends OfficeDocumentHandle {
  @override
  OfficeFormat get format => OfficeFormat.pdf;
  @override
  List<PartInfo> get parts => const [];
  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) => throw UnimplementedError();
  @override
  bool get isClosed => false;
  @override
  Future<void> close() async {}
}

class _MinimalEngine extends OfficeEngine {
  @override
  String get id => 'min';
  @override
  Set<OfficeFormat> get formats => {OfficeFormat.pdf};
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async => _MinimalHandle();
}
