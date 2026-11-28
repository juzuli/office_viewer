// P1 regression tests for OfficeDocumentController (load serialisation,
// non-blocking close, notify-after-dispose, error typing).

import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

/// Engine whose `open` completes only when the test says so.
class _GatedEngine implements OfficeEngine {
  final List<Completer<OfficeDocumentHandle>> gates = [];
  int inFlight = 0;
  int maxInFlight = 0;
  int opens = 0;

  @override
  String get id => 'gated';

  @override
  bool supports(OfficeFormat format) => true;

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
    try {
      return await gate.future;
    } finally {
      inFlight--;
    }
  }
}

class _Handle implements OfficeDocumentHandle {
  _Handle({this.closeGate});
  final Completer<void>? closeGate;
  int closeCalls = 0;

  @override
  OfficeFormat get format => OfficeFormat.docx;

  @override
  List<PartInfo> get parts => const [
    PartInfo(index: 0, kind: PartKind.page, size: Size(100, 100)),
    PartInfo(index: 1, kind: PartKind.page, size: Size(100, 100)),
  ];

  @override
  Future<RenderedTile> renderTile(TileRequest request) =>
      throw UnimplementedError();

  @override
  Future<List<SearchHit>> search(String query) async => const [];

  @override
  Future<void> close() {
    closeCalls++;
    return closeGate?.future ?? Future<void>.value();
  }
}

class _ThrowingEngine implements OfficeEngine {
  _ThrowingEngine(this.error);
  final Object error;
  @override
  String get id => 'throwing';
  @override
  bool supports(OfficeFormat format) => true;
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) => Future.error(error);
}

final _registry = OfficeEngineRegistry.instance;

OfficeDocumentController _controller(OfficeEngine engine) {
  _registry
    ..clear()
    ..register(engine);
  return OfficeDocumentController(registry: _registry);
}

Future<void> _pump() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  tearDown(_registry.clear);

  group('load serialisation', () {
    test('overlapping loads never run two engine opens at once', () async {
      final engine = _GatedEngine();
      final c = _controller(engine);
      addTearDown(c.dispose);

      final first = c.load(const DocumentSource.file('a.docx'));
      await _pump();
      final second = c.load(const DocumentSource.file('b.docx'));
      await _pump();
      // The first open is still in flight; the second must wait for it.
      expect(engine.maxInFlight, 1);
      expect(engine.opens, 1);

      final h1 = _Handle();
      engine.gates[0].complete(h1);
      await _pump();
      // First result is superseded: its handle is closed, never exposed.
      expect(h1.closeCalls, 1);
      expect(c.handle, isNull);
      expect(engine.opens, 2);

      final h2 = _Handle();
      engine.gates[1].complete(h2);
      await Future.wait([first, second]);
      expect(engine.maxInFlight, 1);
      expect(c.state, OfficeLoadState.ready);
      expect(c.handle, same(h2));
      expect(h2.closeCalls, 0);
    });

    test('a load superseded while waiting never opens', () async {
      final engine = _GatedEngine();
      final c = _controller(engine);
      addTearDown(c.dispose);

      final loads = <Future<void>>[
        c.load(const DocumentSource.file('a.docx')),
        c.load(const DocumentSource.file('b.docx')),
        c.load(const DocumentSource.file('c.docx')),
      ];
      await _pump();
      engine.gates[0].complete(_Handle());
      await _pump();
      // Only the newest queued load opens; the middle one is skipped.
      expect(engine.opens, 2);
      final last = _Handle();
      engine.gates[1].complete(last);
      await Future.wait(loads);
      expect(engine.maxInFlight, 1);
      expect(c.handle, same(last));
    });

    test(
      'dispose mid-load closes the late handle and does not throw',
      () async {
        final engine = _GatedEngine();
        final c = _controller(engine);
        final load = c.load(const DocumentSource.file('a.docx'));
        await _pump();
        c.dispose();
        final h = _Handle();
        engine.gates[0].complete(h);
        await load;
        await _pump();
        expect(h.closeCalls, 1);
      },
    );
  });

  group('previous handle close', () {
    test('a wedged close of the previous handle does not block the next '
        'open', () async {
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
    });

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
    test('zoom and part methods are safe after dispose', () async {
      final engine = _GatedEngine();
      final c = _controller(engine);
      final load = c.load(const DocumentSource.file('a.docx'));
      await _pump();
      engine.gates[0].complete(_Handle());
      await load;
      c.setZoom(2);
      c.previewZoom(3);
      c.dispose();

      expect(() => c.setZoom(1.5), returnsNormally);
      expect(() => c.previewZoom(2.5), returnsNormally);
      expect(c.commitZoomPreview, returnsNormally);
      expect(() => c.previewZoom(3), returnsNormally);
      expect(c.cancelZoomPreview, returnsNormally);
      expect(() => c.goToPart(1), returnsNormally);
      expect(() => c.syncPartFromScroll(1), returnsNormally);
    });
  });

  group('error typing', () {
    test(
      'non-OfficeError keeps EngineUnavailableError but names its type',
      () async {
        final c = _controller(_ThrowingEngine(StateError('boom')));
        addTearDown(c.dispose);
        await c.load(const DocumentSource.file('a.docx'));
        expect(c.state, OfficeLoadState.failed);
        expect(c.error, isA<EngineUnavailableError>());
        expect(c.error!.message, contains('StateError'));
        expect(c.error!.message, contains('boom'));
      },
    );

    test('OfficeError passes through unchanged', () async {
      final c = _controller(_ThrowingEngine(const PasswordRequiredError()));
      addTearDown(c.dispose);
      await c.load(const DocumentSource.file('a.docx'));
      expect(c.error, isA<PasswordRequiredError>());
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
