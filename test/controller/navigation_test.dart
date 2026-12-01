import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/controller/viewport_binding.dart';
import 'package:office_viewer/testing.dart';

const _src = DocumentSource.file('deck.pptx');

Future<OfficeDocumentController> _ready(FakeOfficeEngine engine) async {
  final c = OfficeDocumentController(
    registry: OfficeEngineRegistry(engines: [engine]),
  );
  addTearDown(c.dispose);
  await c.load(_src);
  return c;
}

class _Binding implements OfficeViewportBinding {
  final reveals = <(int, Rect?)>[];
  final goTos = <int>[];
  @override
  void revealRect(int part, Rect? rect) => reveals.add((part, rect));
  @override
  void goToPart(int part) => goTos.add(part);
  @override
  void setZoom(ZoomLevel level, {Offset? focalPoint}) {}
  @override
  Offset? get viewPosition => null;
  @override
  void applyViewState(OfficeViewState state, Duration duration) =>
      applied.add(state);
  final applied = <OfficeViewState>[];
}

void main() {
  group('goToPart / next / previous / first / last', () {
    test(
      'moves, publishes through currentPartListenable and ignores bad indices',
      () async {
        final c = await _ready(FakeOfficeEngine(partCount: 4));
        final seen = <int>[];
        c.currentPartListenable.addListener(
          () => seen.add(c.currentPartListenable.value),
        );
        c.goToPart(2);
        c.goToPart(2); // same: no-op
        c.goToPart(-1);
        c.goToPart(99);
        expect(c.currentPart, 2);
        expect(seen, [2]);
      },
    );

    test('next, previous, first, last and the has* flags', () async {
      final c = await _ready(FakeOfficeEngine(partCount: 3));
      expect(c.hasPrevious, isFalse);
      expect(c.hasNext, isTrue);
      c.nextPart();
      c.nextPart();
      c.nextPart(); // past the end: ignored
      expect(c.currentPart, 2);
      expect(c.hasNext, isFalse);
      expect(c.hasPrevious, isTrue);
      c.previousPart();
      expect(c.currentPart, 1);
      c.firstPart();
      expect(c.currentPart, 0);
      c.previousPart();
      expect(c.currentPart, 0);
      c.lastPart();
      expect(c.currentPart, 2);
    });

    test(
      'a part reported by the view updates the state without scrolling it',
      () async {
        final c = await _ready(FakeOfficeEngine(partCount: 3));
        final binding = _Binding();
        c.attachViewport(binding);
        c.viewportPartChanged(2);
        expect(c.currentPart, 2);
        expect(binding.goTos, isEmpty);
        c.goToPart(1);
        expect(c.currentPart, 1);
        expect(binding.goTos, [1]);
        c.viewportPartChanged(9); // out of range: ignored
        expect(c.currentPart, 1);
      },
    );
  });

  group('queued until it can happen', () {
    test(
      'goToPart before a document is open applies when it is ready',
      () async {
        final c = OfficeDocumentController(
          registry: OfficeEngineRegistry(
            engines: [FakeOfficeEngine(partCount: 5)],
          ),
        );
        addTearDown(c.dispose);
        c.goToPart(3);
        expect(c.currentPart, 0, reason: 'nothing to navigate in yet');
        await c.load(_src);
        expect(c.currentPart, 3);
      },
    );

    test(
      'goToPart beyond a progressive document waits for the parts',
      () async {
        final engine = FakeOfficeEngine(
          partCount: 6,
          progressiveInitialParts: 2,
        );
        final c = await _ready(engine);
        final h = engine.handles.single;
        expect(c.parts, hasLength(2));
        expect(c.partsFinal, isFalse);
        expect(h.capabilities, contains(OfficeCapability.progressiveParts));

        c.goToPart(4); // not paginated yet
        expect(c.currentPart, 0);
        h.appendParts(1);
        await Future<void>.delayed(Duration.zero);
        expect(c.parts, hasLength(3));
        expect(c.currentPart, 0, reason: 'still waiting for part 4');
        h.appendParts(2);
        await Future<void>.delayed(Duration.zero);
        expect(c.parts, hasLength(5));
        expect(c.currentPart, 4, reason: 'resolved on arrival');
      },
    );

    test(
      'a queued part beyond the final count clamps to the last part',
      () async {
        final engine = FakeOfficeEngine(
          partCount: 4,
          progressiveInitialParts: 1,
        );
        final c = await _ready(engine);
        c.goToPart(10);
        engine.handles.single.appendParts(3, isFinal: true);
        await Future<void>.delayed(Duration.zero);
        expect(c.partsFinal, isTrue);
        expect(c.currentPart, 3);
      },
    );

    test(
      'an initialPart beyond a progressive document is queued too',
      () async {
        final engine = FakeOfficeEngine(
          partCount: 5,
          progressiveInitialParts: 2,
        );
        final c = OfficeDocumentController(
          registry: OfficeEngineRegistry(engines: [engine]),
        );
        addTearDown(c.dispose);
        await c.load(_src, initialPart: 4);
        expect(
          c.currentPart,
          1,
          reason: 'shown at the last known part meanwhile',
        );
        engine.handles.single.appendParts(3, isFinal: true);
        await Future<void>.delayed(Duration.zero);
        expect(c.currentPart, 4);
      },
    );

    test('part updates feed partsListenable', () async {
      final engine = FakeOfficeEngine(partCount: 3, progressiveInitialParts: 1);
      final c = await _ready(engine);
      final lengths = <int>[];
      c.partsListenable.addListener(
        () => lengths.add(c.partsListenable.value.length),
      );
      engine.handles.single.appendParts(1);
      engine.handles.single.appendParts(1, isFinal: true);
      await Future<void>.delayed(Duration.zero);
      expect(lengths, [2, 3]);
    });

    test('reveal waits for a viewport and then scrolls it into view', () async {
      final c = await _ready(FakeOfficeEngine(partCount: 3));
      c.reveal(2, const Rect.fromLTWH(10, 20, 30, 40));
      expect(c.currentPart, 2, reason: 'the part switch is immediate');
      final binding = _Binding();
      c.attachViewport(binding);
      expect(binding.reveals, [(2, const Rect.fromLTWH(10, 20, 30, 40))]);

      c.reveal(1);
      expect(binding.reveals.last, (
        1,
        null,
      ), reason: 'attached: forwarded at once');
      c.detachViewport(binding);
      c.reveal(0, const Rect.fromLTWH(0, 0, 1, 1));
      final second = _Binding();
      c.attachViewport(second);
      expect(second.reveals, hasLength(1));
    });

    test('only one view may attach to a controller', () async {
      final c = await _ready(FakeOfficeEngine());
      c.attachViewport(_Binding());
      expect(
        () => c.attachViewport(_Binding()),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('goToTarget', () {
    test(
      'PartTarget navigates, with a position it reveals, with zoom it zooms',
      () async {
        final c = await _ready(FakeOfficeEngine(partCount: 4));
        final binding = _Binding();
        c.attachViewport(binding);
        expect(await c.goToTarget(const PartTarget(2)), isTrue);
        expect(c.currentPart, 2);
        expect(
          await c.goToTarget(const PartTarget(3, position: Offset(5, 6))),
          isTrue,
        );
        expect(binding.reveals.last.$1, 3);
        expect(binding.reveals.last.$2, const Rect.fromLTWH(5, 6, 1, 1));
        expect(
          await c.goToTarget(const PartTarget(1, zoomPercent: 150)),
          isTrue,
        );
        expect(c.zoom.percent, closeTo(150, 1));
      },
    );

    test('out-of-range parts and URIs are not handled here', () async {
      final c = await _ready(FakeOfficeEngine(partCount: 2));
      expect(await c.goToTarget(const PartTarget(9)), isFalse);
      expect(await c.goToTarget(const PartTarget(-1)), isFalse);
      expect(
        await c.goToTarget(UriTarget(Uri.parse('https://example.com'))),
        isFalse,
      );
      expect(c.currentPart, 0);
    });

    test(
      'NamedTarget resolves through the engine, unknown names do nothing',
      () async {
        final engine = _NamedEngine();
        final c = await _ready(engine);
        expect(await c.goToTarget(const NamedTarget('chapter2')), isTrue);
        expect(c.currentPart, 2);
        expect(await c.goToTarget(const NamedTarget('missing')), isFalse);
        c.unload();
        expect(await c.goToTarget(const NamedTarget('chapter2')), isFalse);
      },
    );
  });
}

class _NamedEngine extends FakeOfficeEngine {
  _NamedEngine() : super(partCount: 4);
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    final h = await super.open(source, options: options) as FakeDocumentHandle;
    return _NamedHandle(h);
  }
}

/// Wraps a fake handle with named destinations.
class _NamedHandle extends OfficeDocumentHandle {
  _NamedHandle(this._inner);
  final FakeDocumentHandle _inner;
  @override
  OfficeFormat get format => _inner.format;
  @override
  List<PartInfo> get parts => _inner.parts;
  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) => _inner.renderTile(request, cancel: cancel);
  @override
  Future<PartTarget?> resolveNamedTarget(String name) async =>
      name == 'chapter2' ? const PartTarget(2) : null;
  @override
  bool get isClosed => _inner.isClosed;
  @override
  Future<void> close() => _inner.close();
}
