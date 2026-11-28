// P1 regression tests for OfficeDocumentController, ported to the 0.1 API:
// superseded loads are now *cancelled* (not serialised), the previous handle
// still closes without blocking, notifications are dispose-guarded and
// foreign exceptions keep their type.

import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

/// Engine whose `open` completes only when the test says so.
class _GatedEngine extends OfficeEngine {
  _GatedEngine({this.respectCancel = false});

  /// When true `open` throws OperationCancelledException as soon as its
  /// token fires, like a well-behaved engine.
  final bool respectCancel;

  final List<Completer<OfficeDocumentHandle>> gates = [];
  final List<CancellationToken> tokens = [];
  int inFlight = 0;
  int maxInFlight = 0;
  int opens = 0;

  @override
  String get id => 'gated';

  @override
  Set<OfficeFormat> get formats => {for (final f in OfficeFormat.values) f};

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    opens++;
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    final gate = Completer<OfficeDocumentHandle>();
    gates.add(gate);
    tokens.add(options.cancel);
    try {
      if (respectCancel) {
        final result = await Future.any([
          gate.future,
          options.cancel.whenCancelled.then<OfficeDocumentHandle>(
            (_) => throw const OperationCancelledException(),
          ),
        ]);
        return result;
      }
      return await gate.future;
    } finally {
      inFlight--;
    }
  }
}

class _Handle extends OfficeDocumentHandle {
  _Handle({this.closeGate});
  final Completer<void>? closeGate;
  int closeCalls = 0;
  bool _closed = false;

  @override
  OfficeFormat get format => OfficeFormat.docx;

  @override
  List<PartInfo> get parts => const [
    PartInfo(index: 0, kind: PartKind.page, size: Size(100, 100)),
    PartInfo(index: 1, kind: PartKind.page, size: Size(100, 100)),
  ];

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) => throw UnimplementedError();

  @override
  bool get isClosed => _closed;

  @override
  Future<void> close() {
    closeCalls++;
    _closed = true;
    return closeGate?.future ?? Future<void>.value();
  }
}

class _ThrowingEngine extends OfficeEngine {
  _ThrowingEngine(this.error);
  final Object error;
  @override
  String get id => 'throwing';
  @override
  Set<OfficeFormat> get formats => {for (final f in OfficeFormat.values) f};
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) => Future.error(error);
}

OfficeDocumentController _controller(OfficeEngine engine) =>
    OfficeDocumentController(registry: OfficeEngineRegistry(engines: [engine]));

Future<void> _pump() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('superseded loads are cancelled', () {
    test(
      'a newer load cancels the older open and its late handle is closed',
      () async {
        final engine = _GatedEngine();
        final c = _controller(engine);
        addTearDown(c.dispose);

        final first = c.load(const DocumentSource.file('a.docx'));
        await _pump();
        expect(engine.tokens[0].isCancelled, isFalse);
        final second = c.load(const DocumentSource.file('b.docx'));
        await _pump();
        // The superseded open was told to stop; the new one runs alongside it.
        expect(engine.tokens[0].isCancelled, isTrue);
        expect(engine.tokens[1].isCancelled, isFalse);
        expect(engine.opens, 2);

        final h1 = _Handle();
        engine.gates[0].complete(h1);
        await _pump();
        // First result is superseded: its handle is closed, never exposed.
        expect(h1.closeCalls, 1);
        expect(c.handle, isNull);

        final h2 = _Handle();
        engine.gates[1].complete(h2);
        await Future.wait([first, second]);
        expect(c.state, OfficeLoadState.ready);
        expect(c.handle, same(h2));
        expect(h2.closeCalls, 0);
      },
    );

    test('three rapid loads: superseded ones never reach the engine', () async {
      final engine = _GatedEngine();
      final c = _controller(engine);
      addTearDown(c.dispose);

      final loads = <Future<void>>[
        c.load(const DocumentSource.file('a.docx')),
        c.load(const DocumentSource.file('b.docx')),
        c.load(const DocumentSource.file('c.docx')),
      ];
      await _pump();
      // Cancelled before dispatch: only the newest load opens at all.
      expect(engine.opens, 1);
      expect(engine.tokens.single.isCancelled, isFalse);
      final last = _Handle();
      engine.gates.single.complete(last);
      await Future.wait(loads);
      expect(c.handle, same(last));
      expect(last.closeCalls, 0);
    });

    test(
      'a cancelled open that throws OperationCancelledException is silent',
      () async {
        final engine = _GatedEngine(respectCancel: true);
        final c = _controller(engine);
        addTearDown(c.dispose);

        final first = c.load(const DocumentSource.file('a.docx'));
        await _pump();
        final second = c.load(const DocumentSource.file('b.docx'));
        await first; // completes without touching the state
        await _pump();
        expect(c.state, OfficeLoadState.loading);
        final h = _Handle();
        engine.gates[1].complete(h);
        await second;
        expect(c.state, OfficeLoadState.ready);
        expect(c.handle, same(h));
      },
    );

    test(
      'dispose mid-load cancels the open, closes the late handle, no throw',
      () async {
        final engine = _GatedEngine();
        final c = _controller(engine);
        final load = c.load(const DocumentSource.file('a.docx'));
        await _pump();
        c.dispose();
        expect(engine.tokens.single.isCancelled, isTrue);
        final h = _Handle();
        engine.gates[0].complete(h);
        await load;
        await _pump();
        expect(h.closeCalls, 1);
      },
    );
  });

  group('previous handle close', () {
    test(
      'a wedged close of the previous handle does not block the next open',
      () async {
        final engine = _GatedEngine();
        final c = _controller(engine);
        addTearDown(c.dispose);

        final wedged = _Handle(closeGate: Completer<void>()); // never completes
        final first = c.load(const DocumentSource.file('a.docx'));
        await _pump();
        engine.gates[0].complete(wedged);
        await first;
        expect(c.handle, same(wedged));

        final second = c.load(const DocumentSource.file('b.docx'));
        await _pump();
        // The new open starts even though wedged.close() has not completed.
        expect(engine.opens, 2);
        expect(wedged.closeCalls, 1);
        expect(c.handle, isNull);
        final h2 = _Handle();
        engine.gates[1].complete(h2);
        await second.timeout(const Duration(seconds: 2));
        expect(c.handle, same(h2));
      },
    );

    test('a throwing close is swallowed', () async {
      final engine = _GatedEngine();
      final c = _controller(engine);
      addTearDown(c.dispose);
      final first = c.load(const DocumentSource.file('a.docx'));
      await _pump();
      engine.gates[0].complete(_ThrowingCloseHandle());
      await first;
      final second = c.load(const DocumentSource.file('b.docx'));
      await _pump();
      engine.gates[1].complete(_Handle());
      await second;
      expect(c.state, OfficeLoadState.ready);
    });
  });

  group('notify after dispose', () {
    test('zoom, part and view methods are safe after dispose', () async {
      final engine = _GatedEngine();
      final c = _controller(engine);
      final load = c.load(const DocumentSource.file('a.docx'));
      await _pump();
      engine.gates[0].complete(_Handle());
      await load;
      c.setTileZoom(2);
      c.previewTileZoom(3);
      c.dispose();

      expect(() => c.setTileZoom(1.5), returnsNormally);
      expect(() => c.previewTileZoom(2.5), returnsNormally);
      expect(c.commitZoomPreview, returnsNormally);
      expect(() => c.previewTileZoom(3), returnsNormally);
      expect(c.cancelZoomPreview, returnsNormally);
      expect(() => c.goToPart(1), returnsNormally);
      expect(() => c.syncPartFromScroll(1), returnsNormally);
      expect(() => c.setZoom(ZoomLevel.fitPage), returnsNormally);
      expect(c.zoomIn, returnsNormally);
      expect(c.zoomOut, returnsNormally);
      expect(() => c.reveal(1), returnsNormally);
      expect(c.clearSelection, returnsNormally);
      expect(c.unload, returnsNormally);
      expect(
        () => c.setViewOptions(const OfficeViewOptions(minZoom: 2)),
        returnsNormally,
      );
      await expectLater(c.reload(), completes);
      await expectLater(c.load(const DocumentSource.file('x.docx')), completes);
      c.dispose(); // idempotent
    });
  });

  group('error typing', () {
    test('a foreign exception becomes UnexpectedEngineError keeping cause and stack', () async {
      final c = _controller(_ThrowingEngine(StateError('boom')));
      addTearDown(c.dispose);
      await c.load(const DocumentSource.file('a.docx'));
      expect(c.state, OfficeLoadState.failed);
      final error = c.error;
      expect(error, isA<UnexpectedEngineError>());
      expect(error!.message, contains('StateError'));
      expect(error.message, contains('boom'));
      expect(error.cause, isA<StateError>());
      expect(error.stackTrace, isNotNull);
    });

    test('OfficeError passes through unchanged', () async {
      final c = _controller(_ThrowingEngine(const PasswordRequiredError()));
      addTearDown(c.dispose);
      await c.load(const DocumentSource.file('a.docx'));
      expect(c.error, isA<PasswordRequiredError>());
      expect(c.state, OfficeLoadState.passwordNeeded);
    });
  });
}

class _ThrowingCloseHandle extends _Handle {
  @override
  Future<void> close() {
    closeCalls++;
    throw StateError('close failed');
  }
}
