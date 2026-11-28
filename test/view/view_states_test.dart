// OfficeDocumentView states: the new builders, the default password prompt,
// and rendering of both tile kinds.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

OfficeDocumentController _controller(OfficeEngine engine) =>
    OfficeDocumentController(registry: OfficeEngineRegistry(engines: [engine]));

Future<void> _show(
  WidgetTester tester,
  OfficeDocumentController c, {
  Widget? view,
}) async {
  tester.view.physicalSize = const Size(400, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(c.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: view ?? OfficeDocumentView(controller: c)),
    ),
  );
}

Future<void> _load(
  WidgetTester tester,
  OfficeDocumentController c, [
  String name = 'a.docx',
]) async {
  await tester.runAsync(() => c.load(DocumentSource.file(name)));
  await tester.pump();
  await tester.pump();
}

void main() {
  group('default states', () {
    testWidgets('idle shows nothing, loading shows a progress indicator', (
      tester,
    ) async {
      final c = _controller(
        FakeOfficeEngine(openDelay: const Duration(milliseconds: 50)),
      );
      await _show(tester, c);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      late Future<void> load;
      await tester.runAsync(() async {
        load = c.load(const DocumentSource.file('a.docx'));
      });
      await tester.pump();
      expect(find.byType(OfficeLoadingView), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.runAsync(() => load);
      await tester.pump();
      expect(find.byType(OfficeLoadingView), findsNothing);
    });

    testWidgets('failure shows the message and a retry that reloads', (
      tester,
    ) async {
      var fail = true;
      final engine = _FlipEngine(() => fail);
      final c = _controller(engine);
      await _show(tester, c);
      await _load(tester, c);
      expect(find.byType(OfficeErrorView), findsOneWidget);
      expect(find.text('flaky'), findsOneWidget);
      fail = false;
      await tester.tap(find.text('Try again'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(OfficeErrorView), findsNothing);
      expect(c.status, isA<LoadReady>());
    });

    testWidgets('a password-protected document shows the inline prompt', (
      tester,
    ) async {
      final c = _controller(
        FakeOfficeEngine(requiredPassword: 'pw', partCount: 1),
      );
      await _show(tester, c);
      await _load(tester, c);
      expect(find.byType(OfficePasswordPrompt), findsOneWidget);
      expect(find.text('That password did not work. Try again.'), findsNothing);

      // Wrong password: the prompt stays and says so.
      await tester.enterText(find.byType(TextField), 'nope');
      await tester.tap(find.text('Open'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text('That password did not work. Try again.'),
        findsOneWidget,
      );
      expect(c.status, isA<LoadPasswordNeeded>());

      // Right password: the document opens.
      await tester.enterText(find.byType(TextField), 'pw');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(OfficePasswordPrompt), findsNothing);
      expect(c.status, isA<LoadReady>());
    });

    testWidgets('the prompt field is focused, and again after a wrong one', (
      tester,
    ) async {
      final c = _controller(
        FakeOfficeEngine(requiredPassword: 'pw', partCount: 1),
      );
      await _show(
        tester,
        c,
        // The document view holds focus, so `autofocus` alone would not
        // reach the field.
        view: OfficeDocumentView(controller: c, autofocus: true),
      );
      await _load(tester, c);
      await tester.pump();
      EditableText field() =>
          tester.widget<EditableText>(find.byType(EditableText));
      expect(field().focusNode.hasFocus, isTrue);

      // Typing a wrong password and pressing Enter disables the field while
      // the attempt runs (which drops focus); it must come back.
      await tester.enterText(find.byType(TextField), 'nope');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text('That password did not work. Try again.'),
        findsOneWidget,
      );
      expect(field().focusNode.hasFocus, isTrue);
    });

    testWidgets('Cancel in the prompt fails with a retryable error', (
      tester,
    ) async {
      final c = _controller(FakeOfficeEngine(requiredPassword: 'pw'));
      await _show(tester, c);
      await _load(tester, c);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(c.status, isA<LoadFailed>());
      expect(find.byType(OfficeErrorView), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });

  group('builders', () {
    testWidgets(
      'idle, loading, error and password builders replace the defaults',
      (tester) async {
        final engine = _SwitchEngine();
        final c = _controller(engine);
        Object? retried;
        LoadPasswordNeeded? needed;
        Future<void> Function(String)? unlock;
        await _show(
          tester,
          c,
          view: OfficeDocumentView(
            controller: c,
            idleBuilder: (_) => const Text('IDLE'),
            loadingBuilder: (_) => const Text('LOADING'),
            errorBuilder: (ctx, error, retry) => TextButton(
              onPressed: () {
                retried = error;
                retry();
              },
              child: Text('ERR ${error.runtimeType}'),
            ),
            passwordBuilder: (ctx, n, u) {
              needed = n;
              unlock = u;
              return const Text('PW');
            },
          ),
        );
        expect(find.text('IDLE'), findsOneWidget);

        engine.mode = 'error';
        await _load(tester, c);
        expect(find.text('ERR CorruptDocumentError'), findsOneWidget);
        engine.mode = 'password';
        await tester.tap(find.text('ERR CorruptDocumentError'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        await tester.pump();
        expect(retried, isA<CorruptDocumentError>());
        expect(find.text('PW'), findsOneWidget);
        expect(needed!.attempts, 0);

        engine.mode = 'ok';
        await tester.runAsync(() => unlock!('anything'));
        await tester.pump();
        await tester.pump();
        expect(find.text('PW'), findsNothing);
        expect(c.status, isA<LoadReady>());
      },
    );
  });

  group('tile rendering', () {
    ui.Image firstTile(OfficeDocumentController c) {
      final tiles = c.renderCaches.tiles;
      final key = tiles.keys.firstWhere((k) => !k.isBase);
      return tiles.peek(key)!;
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('PixelTile (rgba) is uploaded and cached', (tester) async {
      final c = _controller(_TileKindEngine(_Kind.rgba));
      await _show(tester, c);
      await _load(tester, c);
      await settle(tester);
      expect(firstTile(c).width, 2);
    });

    testWidgets('PixelTile (bgra with row padding) is uploaded and cached', (
      tester,
    ) async {
      final c = _controller(_TileKindEngine(_Kind.bgra));
      await _show(tester, c);
      await _load(tester, c);
      await settle(tester);
      final image = firstTile(c);
      final bytes = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      // First pixel was written as BGRA (0, 0, 255) = red.
      expect(bytes!.buffer.asUint8List().sublist(0, 4), [255, 0, 0, 255]);
    });

    testWidgets('ImageTile is used as is; the caches outlive the view and are '
        'disposed with the controller', (tester) async {
      final c = _controller(_TileKindEngine(_Kind.image));
      await _show(tester, c);
      await _load(tester, c);
      await settle(tester);
      final image = firstTile(c);
      expect(image.debugDisposed, isFalse);
      // A view remount keeps the cached pixels (controller-owned caches).
      await tester.pumpWidget(const SizedBox());
      expect(image.debugDisposed, isFalse);
      c.dispose();
      expect(image.debugDisposed, isTrue);
    });

    testWidgets(
      'requests carry a cancellation token that fires when the view goes away',
      (tester) async {
        final engine = _TileKindEngine(_Kind.slow);
        final c = _controller(engine);
        await _show(tester, c);
        await _load(tester, c);
        await tester.pump();
        expect(engine.tokens, isNotEmpty);
        expect(engine.tokens.every((t) => t != null), isTrue);
        await tester.pumpWidget(const SizedBox());
        expect(engine.tokens.every((t) => t!.isCancelled), isTrue);
      },
    );
  });

  group('one view per controller', () {
    testWidgets('a second view on the same controller is rejected', (
      tester,
    ) async {
      final c = _controller(FakeOfficeEngine());
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              Expanded(child: OfficeDocumentView(controller: c)),
              Expanded(child: OfficeDocumentView(controller: c)),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isA<AssertionError>());
    });

    testWidgets('a view can be replaced by another on the same controller', (
      tester,
    ) async {
      final c = _controller(FakeOfficeEngine());
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(home: OfficeDocumentView(controller: c)),
      );
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpWidget(
        MaterialApp(home: OfficeDocumentView(controller: c)),
      );
      expect(tester.takeException(), isNull);
    });
  });
}

class _FlipEngine extends FakeOfficeEngine {
  _FlipEngine(this.failing);
  final bool Function() failing;
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    if (failing()) throw const CorruptDocumentError('flaky');
    return super.open(source, options: options);
  }
}

class _SwitchEngine extends FakeOfficeEngine {
  String mode = 'ok';
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    switch (mode) {
      case 'error':
        throw const CorruptDocumentError('broken');
      case 'password':
        throw const PasswordRequiredError();
    }
    return super.open(source, options: options);
  }
}

enum _Kind { rgba, bgra, image, slow }

class _TileKindEngine extends FakeOfficeEngine {
  _TileKindEngine(this.tile)
    : super(partCount: 1, partSize: const Size(100, 100));
  final _Kind tile;
  final List<CancellationToken?> tokens = [];

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async => _TileKindHandle(this);
}

class _TileKindHandle extends OfficeDocumentHandle {
  _TileKindHandle(this.engine);
  final _TileKindEngine engine;
  bool _closed = false;

  @override
  OfficeFormat get format => OfficeFormat.docx;
  @override
  List<PartInfo> get parts => const [
    PartInfo(index: 0, kind: PartKind.page, size: Size(100, 100)),
  ];
  @override
  bool get isClosed => _closed;
  @override
  Future<void> close() async => _closed = true;

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) async {
    engine.tokens.add(cancel);
    switch (engine.tile) {
      case _Kind.rgba:
        return PixelTile(
          pixels: Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 255]),
          width: 2,
          height: 1,
        );
      case _Kind.bgra:
        // 2x1 BGRA with 12 byte rows.
        return PixelTile(
          pixels: Uint8List.fromList([
            0,
            0,
            255,
            255,
            255,
            0,
            0,
            255,
            0,
            0,
            0,
            0,
          ]),
          width: 2,
          height: 1,
          rowBytes: 12,
          format: TilePixelFormat.bgra8888,
        );
      case _Kind.image:
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder)
            .drawRect(const Rect.fromLTWH(0, 0, 4, 4), ui.Paint());
        final picture = recorder.endRecording();
        final image = await picture.toImage(4, 4);
        picture.dispose();
        return ImageTile(image);
      case _Kind.slow:
        await cancel!.whenCancelled;
        throw const OperationCancelledException();
    }
  }
}
