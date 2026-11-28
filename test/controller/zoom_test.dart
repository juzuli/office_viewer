import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/controller/viewport_binding.dart';
import 'package:office_viewer/testing.dart';

class _Binding implements OfficeViewportBinding {
  _Binding({this.fitWidth = 0.75});
  double fitWidth;
  @override
  double? fitWidthScale(int part) => fitWidth;
  @override
  double? fitPageScale(int part) => fitWidth / 2;
  @override
  void revealRect(int part, Rect? rect) {}
}

Future<OfficeDocumentController> _ready({
  OfficeViewOptions options = const OfficeViewOptions(),
  OfficeViewportBinding? binding,
  List<double>? steps,
}) async {
  final c = OfficeDocumentController(
    registry: OfficeEngineRegistry(engines: [FakeOfficeEngine()]),
    viewOptions: options,
    zoomSteps: steps ?? defaultZoomSteps,
  );
  addTearDown(c.dispose);
  if (binding != null) c.attachViewport(binding);
  await c.load(const DocumentSource.file('a.docx'));
  return c;
}

void main() {
  group('ZoomLevel', () {
    test('values, equality and JSON round trip', () {
      expect(ZoomLevel.fitWidth, same(ZoomLevel.fitWidth));
      expect(const ZoomLevel.percent(150), const ZoomLevel.percent(150));
      expect(const ZoomLevel.percent(150), isNot(const ZoomLevel.percent(151)));
      for (final level in const [
        ZoomLevel.fitWidth,
        ZoomLevel.fitPage,
        ZoomLevel.percent(87.5),
      ]) {
        final json = jsonDecode(jsonEncode(level.toJson()));
        expect(ZoomLevel.fromJson(json), level);
      }
      expect(ZoomLevel.fromJson(null), isNull);
      expect(ZoomLevel.fromJson({'type': 'bogus'}), isNull);
      expect(ZoomLevel.fromJson({'type': 'percent', 'value': 'x'}), isNull);
      expect(ZoomLevel.fitWidth.toString(), contains('fitWidth'));
      String kind(ZoomLevel l) => switch (l) {
        ZoomFitWidth() => 'w',
        ZoomFitPage() => 'p',
        ZoomPercent() => 'x',
      };
      expect(kind(ZoomLevel.fitPage), 'p');
    });
  });

  group('zoom without a view (headless)', () {
    test('starts at fit width, which reads as actual size', () async {
      final c = await _ready();
      final z = c.zoomListenable.value;
      expect(z.level, ZoomLevel.fitWidth);
      expect(z.fit, ZoomFit.width);
      expect(z.percent, closeTo(100, 1e-6));
      expect(z.scale, closeTo(96 / 72, 1e-9));
      expect(z.canZoomOut, isFalse, reason: 'fit width is the minimum');
      expect(z.canZoomIn, isTrue);
    });

    test(
      'setZoom percent / fit levels update the listenable once each',
      () async {
        final c = await _ready();
        final seen = <OfficeZoom>[];
        c.zoomListenable.addListener(() => seen.add(c.zoomListenable.value));
        c.setZoom(const ZoomLevel.percent(250));
        expect(c.zoom.percent, closeTo(250, 1e-6));
        expect(c.zoom.level, const ZoomLevel.percent(250));
        expect(c.zoom.fit, isNull);
        expect(c.zoom.canZoomIn, isTrue);
        expect(c.zoom.canZoomOut, isTrue);
        c.setZoom(ZoomLevel.fitPage);
        expect(c.zoom.fit, ZoomFit.page);
        c.fitWidth();
        expect(c.zoom.fit, ZoomFit.width);
        expect(seen, hasLength(3));
      },
    );

    test(
      'actualSize is 100% and fitWidth/fitPage convenience calls work',
      () async {
        final c = await _ready();
        c.setZoom(const ZoomLevel.percent(300));
        c.actualSize();
        expect(c.zoom.percent, closeTo(100, 1e-6));
        c.fitPage();
        expect(c.zoom.fit, ZoomFit.page);
        c.fitWidth();
        expect(c.zoom.fit, ZoomFit.width);
      },
    );

    test(
      'requests beyond the range are clamped and reported honestly',
      () async {
        final c = await _ready();
        c.setZoom(const ZoomLevel.percent(9999));
        expect(c.zoom.canZoomIn, isFalse);
        expect(c.zoom.percent, closeTo(500, 1e-6), reason: 'maxZoom 5x of fit');
        expect(c.zoom.level, isA<ZoomPercent>());
        expect((c.zoom.level as ZoomPercent).percent, closeTo(500, 1));
        c.setZoom(const ZoomLevel.percent(1));
        expect(c.zoom.canZoomOut, isFalse);
        expect(
          c.zoom.percent,
          closeTo(100, 1e-6),
          reason: 'minZoom is fit width',
        );
      },
    );
  });

  group('zoom ladder', () {
    test('zoomIn walks up the steps and stops at the top', () async {
      final c = await _ready(
        options: const OfficeViewOptions(minZoom: 0.25, maxZoom: 6),
        steps: [50, 100, 200, 400],
      );
      c.setZoom(const ZoomLevel.percent(50));
      final path = <double>[];
      for (var i = 0; i < 5; i++) {
        c.zoomIn();
        path.add(c.zoom.percent.roundToDouble());
      }
      expect(path, [100, 200, 400, 400, 400]);
      expect(
        c.zoom.canZoomIn,
        isTrue,
        reason: '400% is still inside the view range here',
      );
    });

    test('zoomOut walks down and stops at the bottom step', () async {
      final c = await _ready(
        options: const OfficeViewOptions(minZoom: 0.25, maxZoom: 6),
        steps: [50, 100, 200, 400],
      );
      c.setZoom(const ZoomLevel.percent(400));
      final path = <double>[];
      for (var i = 0; i < 5; i++) {
        c.zoomOut();
        path.add(c.zoom.percent.roundToDouble());
      }
      expect(path, [200, 100, 50, 50, 50]);
    });

    test('from between steps the next step in the direction is used', () async {
      final c = await _ready(
        options: const OfficeViewOptions(minZoom: 0.1, maxZoom: 9),
      );
      c.setZoom(const ZoomLevel.percent(110));
      c.zoomIn();
      expect(c.zoom.percent, closeTo(125, 1e-6));
      c.setZoom(const ZoomLevel.percent(110));
      c.zoomOut();
      expect(c.zoom.percent, closeTo(100, 1e-6));
    });

    test('the default ladder is the documented one', () {
      expect(defaultZoomSteps, [25, 50, 75, 100, 125, 150, 200, 300, 400, 500]);
      expect(defaultPointsToLogicalPixels, closeTo(1.3333, 1e-4));
    });

    test('a custom pointsToLogicalPixels redefines 100%', () async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [FakeOfficeEngine()]),
        pointsToLogicalPixels: 1,
        viewOptions: const OfficeViewOptions(minZoom: 0.1),
      );
      addTearDown(c.dispose);
      await c.load(const DocumentSource.file('a.docx'));
      c.setZoom(const ZoomLevel.percent(100));
      expect(c.zoom.scale, closeTo(1, 1e-9));
      expect(c.zoomSteps, defaultZoomSteps);
    });
  });

  group('zoom with a view attached', () {
    test('fit width reports the real percentage of the viewport', () async {
      final c = await _ready(binding: _Binding(fitWidth: 0.75));
      // 0.75 logical px per point at fit width = 56.25% of actual size.
      expect(c.zoom.percent, closeTo(56.25, 1e-6));
      expect(c.zoom.scale, closeTo(0.75, 1e-9));
    });

    test('percent zoom is converted against the fit scale', () async {
      final c = await _ready(binding: _Binding(fitWidth: 0.75));
      c.setZoom(const ZoomLevel.percent(100));
      // 100% = 1.333 px/pt, fit = 0.75 px/pt => 1.78x fit width.
      expect(c.tileZoom, closeTo(1.7778, 1e-3));
      expect(c.zoom.percent, closeTo(100, 1e-6));
    });

    test(
      'fit page uses the binding and is clamped by the old view minimum',
      () async {
        final c = await _ready(binding: _Binding(fitWidth: 0.75));
        c.setZoom(ZoomLevel.fitPage);
        expect(c.zoom.fit, ZoomFit.page);
        expect(
          c.tileZoom,
          1.0,
          reason: 'the P2a view cannot zoom below fit width',
        );
      },
    );

    test('invalidateZoomMetrics re-reads the fit scale', () async {
      final binding = _Binding(fitWidth: 0.75);
      final c = await _ready(binding: binding);
      final seen = <double>[];
      c.zoomListenable.addListener(() => seen.add(c.zoom.percent));
      binding.fitWidth = 1.5;
      c.invalidateZoomMetrics();
      expect(seen, [closeTo(112.5, 1e-6)]);
    });
  });

  group('pinch preview (@internal view plumbing)', () {
    test('preview shows in the listenable without committing', () async {
      final c = await _ready();
      c.previewTileZoom(2);
      expect(c.isZoomGestureActive, isTrue);
      expect(c.tileZoom, 1.0);
      expect(c.displayTileZoom, 2.0);
      expect(c.zoom.percent, closeTo(200, 1e-6));
      expect(c.viewState.zoom, isA<ZoomPercent>());
      c.commitZoomPreview();
      expect(c.tileZoom, 2.0);
      expect(c.isZoomGestureActive, isFalse);
      c.previewTileZoom(3);
      c.cancelZoomPreview();
      expect(c.zoom.percent, closeTo(200, 1e-6));
    });

    test('setTileZoom maps fit width back to the fitWidth level', () async {
      final c = await _ready();
      c.setTileZoom(2);
      expect(c.zoom.level, isA<ZoomPercent>());
      c.setTileZoom(1);
      expect(c.zoom.level, ZoomLevel.fitWidth);
    });

    test('changing view options re-clamps zoom', () async {
      final c = await _ready();
      c.setTileZoom(4);
      c.setViewOptions(c.viewOptions.copyWith(maxZoom: 2));
      expect(c.tileZoom, 2.0);
      expect(c.zoom.canZoomIn, isFalse);
    });
  });
}
