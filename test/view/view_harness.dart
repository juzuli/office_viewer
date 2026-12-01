// Shared helpers for the viewport widget tests.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/tiles/tile_layer.dart';
import 'package:office_viewer/src/view/viewport/viewport_controller.dart';
import 'package:office_viewer/testing.dart';

const kViewport = Size(400, 600);

class ViewHarness {
  ViewHarness(this.tester, this.engine, this.controller);
  final WidgetTester tester;
  final OfficeEngine engine;

  FakeOfficeEngine get fake => engine as FakeOfficeEngine;
  final OfficeDocumentController controller;

  ViewportController get viewport =>
      tester.widget<TileLayer>(find.byType(TileLayer)).viewport;

  RenderTileLayer get layer =>
      tester.renderObject<RenderTileLayer>(find.byType(TileLayer));

  /// Pumps frames until motion has settled, tiles decoded and debounces fired.
  Future<void> settle({int rounds = 6}) => settleTiles(tester, rounds: rounds);
}

/// Lets tile requests render and decode (real async) and paints the frames.
Future<void> settleTiles(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<ViewHarness> pumpView(
  WidgetTester tester, {
  OfficeEngine? engine,
  OfficeViewOptions options = const OfficeViewOptions(),
  String fileName = 'doc.docx',
  Size size = kViewport,
  double dpr = 1.0,
  OfficePartDecoration decoration = const OfficePartDecoration(),
  OfficePartOverlayBuilder? overlay,
  OfficePartPlaceholderBuilder? placeholder,
  bool settle = true,
  bool disableAnimations = false,
  bool Function(PartLink)? onLinkTap,
  ValueChanged<Uri>? onExternalLink,
  VoidCallback? onTap,
  VoidCallback? onFind,
  OfficeDocumentController? controller,
  bool load = true,
}) async {
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final eng = engine ?? FakeOfficeEngine();
  final c =
      controller ??
      OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [eng]),
        viewOptions: options,
      );
  if (controller == null) addTearDown(c.dispose);
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        size: size,
        devicePixelRatio: dpr,
        disableAnimations: disableAnimations,
      ),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: OfficeDocumentView(
            controller: c,
            partDecoration: decoration,
            partOverlayBuilder: overlay,
            partPlaceholderBuilder: placeholder,
            onLinkTap: onLinkTap,
            onExternalLink: onExternalLink,
            onTap: onTap,
            onFindRequested: onFind,
            autofocus: true,
          ),
        ),
      ),
    ),
  );
  if (load) {
    await tester.runAsync(() => c.load(DocumentSource.file(fileName)));
    await tester.pump();
    await tester.pump();
  }
  final h = ViewHarness(tester, eng, c);
  if (settle && load) await h.settle();
  return h;
}

/// The union of the on-screen rectangles of every part (viewport coords).
Rect partBounds(ViewHarness h, int part) =>
    h.viewport.geometry!.partBounds(part);
