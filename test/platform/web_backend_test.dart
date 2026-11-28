// The web PDF backend's own logic, against a fake pdf.js layer (the real one,
// `pdfjs_interop.dart`, needs a browser).
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/api/tiles.dart';
import 'package:office_viewer/src/engines/pdf/backend/pdf_backend.dart';
import 'package:office_viewer/src/engines/pdf/backend/web_backend.dart';

Future<ui.Image> _image(int w, int h) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
      .drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint());
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  picture.dispose();
  return image;
}

class _FakeRender implements PdfJsRender {
  _FakeRender(this.region, this.scale);

  final ui.Rect region;
  final double scale;
  final Completer<ui.Image> completer = Completer<ui.Image>();
  bool cancelled = false;

  /// A render that finishes anyway after `cancel` (cancel came too late).
  bool ignoreCancel = false;

  @override
  Future<ui.Image> get image => completer.future;

  @override
  void cancel() {
    cancelled = true;
    if (!ignoreCancel && !completer.isCompleted) {
      completer.completeError(
        const PdfJsException(PdfJsFailure.cancelled, 'cancelled'),
      );
    }
  }
}

class _FakeDocument implements PdfJsDocument {
  _FakeDocument(this.sizes, {this.rotations});

  final List<ui.Size> sizes;
  final List<int>? rotations;
  final List<_FakeRender> renders = [];
  int pageInfoCalls = 0;
  int maxParallelInfos = 0;
  int _parallel = 0;
  bool destroyed = false;
  int trims = 0;

  @override
  int get pageCount => sizes.length;

  @override
  Future<PdfJsPageInfo> pageInfo(int index) async {
    pageInfoCalls++;
    _parallel++;
    if (_parallel > maxParallelInfos) maxParallelInfos = _parallel;
    await Future<void>.delayed(Duration.zero);
    _parallel--;
    return PdfJsPageInfo(size: sizes[index], rotation: rotations?[index] ?? 0);
  }

  @override
  PdfJsRender render(int index, ui.Rect region, double scale) {
    final r = _FakeRender(region, scale);
    renders.add(r);
    return r;
  }

  @override
  Future<void> trim() async => trims++;

  @override
  Future<void> destroy() async {
    destroyed = true;
    for (final r in renders) {
      if (!r.completer.isCompleted) {
        r.completer.completeError(
          const PdfJsException(PdfJsFailure.destroyed, 'destroyed'),
        );
      }
    }
  }
}

class _FakeBridge implements PdfJsBridge {
  int loads = 0;
  PdfJsException? loadError;
  PdfJsException? openError;
  final List<_FakeDocument> documents = [];
  final List<({Uint8List bytes, String? password})> opens = [];
  List<ui.Size> pages = const [ui.Size(612, 792)];

  @override
  Future<void> ensureLoaded() async {
    loads++;
    final e = loadError;
    if (e != null) throw e;
  }

  @override
  Future<PdfJsDocument> open(Uint8List bytes, {String? password}) async {
    opens.add((bytes: bytes, password: password));
    final e = openError;
    if (e != null) throw e;
    final d = _FakeDocument(pages, rotations: [for (final _ in pages) 90]);
    documents.add(d);
    return d;
  }
}

Matcher _code(PdfBackendErrorCode code, {Object? message}) {
  var m = isA<PdfBackendException>().having((e) => e.code, 'code', code);
  if (message != null) m = m.having((e) => e.message, 'message', message);
  return m;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeBridge bridge;
  late WebPdfBackend backend;
  final bytes = Uint8List.fromList([1, 2, 3]);

  setUp(() {
    bridge = _FakeBridge();
    backend = WebPdfBackend(bridge: bridge, pageInfoBatch: 2);
  });

  test(
    'capabilities: pdf.js handles passwords, two renders at a time',
    () async {
      final caps = await backend.capabilities();
      expect(caps.supportsNativePassword, isTrue);
      expect(caps.maxConcurrentRenders, 2);
      expect(caps.platform, 'web-pdfjs');
      await backend.capabilities();
      expect(bridge.loads, 1);
    },
  );

  test(
    'a blocked asset is unavailable, not cached, and can be retried',
    () async {
      bridge.loadError = const PdfJsException(
        PdfJsFailure.unavailable,
        'Could not load pdf.js from https://x/pdf.min.mjs',
      );
      await expectLater(
        backend.capabilities(),
        throwsA(
          _code(
            PdfBackendErrorCode.unavailable,
            message: contains('https://x/pdf.min.mjs'),
          ),
        ),
      );
      bridge.loadError = null;
      expect((await backend.capabilities()).maxConcurrentRenders, 2);
      expect(bridge.loads, 2);
    },
  );

  test('open: sizes and rotations, bytes and password go through', () async {
    bridge.pages = const [
      ui.Size(100, 200),
      ui.Size(300, 100),
      ui.Size(50, 50),
    ];
    final doc = await backend.openDocument(bytes: bytes, password: 'pw');
    expect(doc.pageSizes, bridge.pages);
    expect(doc.pageRotations, [90, 90, 90]);
    expect(bridge.opens.single.password, 'pw');
    expect(bridge.opens.single.bytes, bytes);
    // Page sizes are fetched in batches, never all at once.
    expect(bridge.documents.single.maxParallelInfos, lessThanOrEqualTo(2));
  });

  test('open: a path is refused on the web', () async {
    await expectLater(
      backend.openDocument(path: '/a.pdf'),
      throwsA(
        _code(
          PdfBackendErrorCode.unsupported,
          message:
              'File paths are unavailable on web; use DocumentSource.bytes',
        ),
      ),
    );
  });

  test('open: maxBytes is enforced before pdf.js sees the bytes', () async {
    await expectLater(
      backend.openDocument(bytes: bytes, maxBytes: 2),
      throwsA(_code(PdfBackendErrorCode.limit)),
    );
    expect(bridge.opens, isEmpty);
  });

  test('open: password failures map to the backend codes', () async {
    bridge.openError = const PdfJsException(PdfJsFailure.passwordRequired, '');
    await expectLater(
      backend.openDocument(bytes: bytes),
      throwsA(_code(PdfBackendErrorCode.passwordRequired)),
    );
    bridge.openError = const PdfJsException(PdfJsFailure.incorrectPassword, '');
    await expectLater(
      backend.openDocument(bytes: bytes, password: 'no'),
      throwsA(_code(PdfBackendErrorCode.incorrectPassword)),
    );
    bridge.openError = const PdfJsException(PdfJsFailure.invalidPdf, 'bad');
    await expectLater(
      backend.openDocument(bytes: bytes),
      throwsA(_code(PdfBackendErrorCode.corrupt)),
    );
  });

  test('open: a document without pages is corrupt and released', () async {
    bridge.pages = const [];
    await expectLater(
      backend.openDocument(bytes: bytes),
      throwsA(_code(PdfBackendErrorCode.corrupt)),
    );
    expect(bridge.documents.single.destroyed, isTrue);
  });

  test('renderTile returns an ImageTile for the requested region', () async {
    final image = await _image(4, 3);
    final doc = await backend.openDocument(bytes: bytes);
    final future = backend.renderTile(
      docId: doc.docId,
      page: 0,
      region: const ui.Rect.fromLTWH(10, 20, 2, 1.5),
      scale: 2,
      requestId: 1,
    );
    final render = bridge.documents.single.renders.single;
    expect(render.region, const ui.Rect.fromLTWH(10, 20, 2, 1.5));
    expect(render.scale, 2);
    render.completer.complete(image);
    final tile = await future;
    expect(tile, isA<ImageTile>());
    expect(tile.width, 4);
    expect(tile.height, 3);
    tile.dispose();
  });

  test('cancel stops the running render and reports cancelled', () async {
    final doc = await backend.openDocument(bytes: bytes);
    final future = backend.renderTile(
      docId: doc.docId,
      page: 0,
      region: const ui.Rect.fromLTWH(0, 0, 10, 10),
      scale: 1,
      requestId: 7,
    );
    final expectation = expectLater(
      future,
      throwsA(_code(PdfBackendErrorCode.cancelled)),
    );
    await backend.cancel(7);
    await backend.cancel(999); // unknown ids are ignored
    await expectation;
    expect(bridge.documents.single.renders.single.cancelled, isTrue);
  });

  test('a tile that finishes after cancel is disposed, not returned', () async {
    final image = await _image(2, 2);
    final doc = await backend.openDocument(bytes: bytes);
    final future = backend.renderTile(
      docId: doc.docId,
      page: 0,
      region: const ui.Rect.fromLTWH(0, 0, 2, 2),
      scale: 1,
      requestId: 8,
    );
    final expectation = expectLater(
      future,
      throwsA(_code(PdfBackendErrorCode.cancelled)),
    );
    final render = bridge.documents.single.renders.single..ignoreCancel = true;
    await backend.cancel(8);
    expect(render.cancelled, isTrue);
    render.completer.complete(image);
    await expectation;
    expect(image.debugDisposed, isTrue);
  });

  test('closing a document fails its running renders as closed', () async {
    final doc = await backend.openDocument(bytes: bytes);
    final future = backend.renderTile(
      docId: doc.docId,
      page: 0,
      region: const ui.Rect.fromLTWH(0, 0, 10, 10),
      scale: 1,
      requestId: 3,
    );
    final expectation = expectLater(
      future,
      throwsA(_code(PdfBackendErrorCode.closed)),
    );
    await backend.closeDocument(doc.docId);
    await backend.closeDocument(doc.docId); // idempotent
    await expectation;
    expect(bridge.documents.single.destroyed, isTrue);
    await expectLater(
      backend.renderTile(
        docId: doc.docId,
        page: 0,
        region: const ui.Rect.fromLTWH(0, 0, 1, 1),
        scale: 1,
        requestId: 4,
      ),
      throwsA(_code(PdfBackendErrorCode.closed)),
    );
  });

  test('page index out of range is a bad argument', () async {
    final doc = await backend.openDocument(bytes: bytes);
    await expectLater(
      backend.renderTile(
        docId: doc.docId,
        page: 5,
        region: const ui.Rect.fromLTWH(0, 0, 1, 1),
        scale: 1,
        requestId: 5,
      ),
      throwsA(_code(PdfBackendErrorCode.badArgument)),
    );
  });

  test('canvas allocation failure is out of memory', () async {
    final doc = await backend.openDocument(bytes: bytes);
    final future = backend.renderTile(
      docId: doc.docId,
      page: 0,
      region: const ui.Rect.fromLTWH(0, 0, 10, 10),
      scale: 1,
      requestId: 6,
    );
    bridge.documents.single.renders.single.completer.completeError(
      const PdfJsException(PdfJsFailure.outOfMemory, 'canvas'),
    );
    await expectLater(future, throwsA(_code(PdfBackendErrorCode.outOfMemory)));
  });

  test('trimMemory trims every open document', () async {
    await backend.openDocument(bytes: bytes);
    await backend.openDocument(bytes: bytes);
    await backend.trimMemory();
    expect(bridge.documents.map((d) => d.trims), [1, 1]);
  });
}
