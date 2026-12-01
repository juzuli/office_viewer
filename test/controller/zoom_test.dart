import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/controller/viewport_binding.dart';
import 'package:office_viewer/testing.dart';

class _Binding implements OfficeViewportBinding {
  final zooms = <(ZoomLevel, Offset?)>[];
  @override
  void revealRect(int part, Rect? rect) {}
  @override
  void goToPart(int part) {}
  @override
  void setZoom(ZoomLevel level, {Offset? focalPoint}) =>
      zooms.add((level, focalPoint));
  @override
  Offset? get viewPosition => const Offset(3, 4);
  @override
  void applyViewState(OfficeViewState state, Duration duration) =>
      applied.add(state);
  final applied = <OfficeViewState>[];
}

OfficeZoom _zoom(double percent, {ZoomLevel? level}) => OfficeZoom(
  level: level ?? ZoomLevel.percent(percent),
  scale: percent / 100 * 96 / 72,
  percent: percent,
  canZoomIn: percent < 500,
  canZoomOut: percent > 25,
);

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
      expect(z.canZoomOut, isFalse, reason: 'fit page is the minimum');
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
        expect(
          c.zoom.percent,
          closeTo(500, 1e-6),
          reason: 'the default maxZoom is 500%',
        );
        expect(c.zoom.level, isA<ZoomPercent>());
        expect((c.zoom.level as ZoomPercent).percent, closeTo(500, 1));
        c.setZoom(const ZoomLevel.percent(1));
        expect(c.zoom.canZoomOut, isFalse);
        expect(
          c.zoom.percent,
          closeTo(100, 1e-6),
          reason: 'the default minZoom is fit page (100% without a view)',
        );
      },
    );
  });

  group('zoom ladder', () {
    test('zoomIn walks up the steps and stops at the top', () async {
      final c = await _ready(
        options: const OfficeViewOptions(
          minZoom: ZoomLevel.percent(25),
          maxZoom: ZoomLevel.percent(600),
        ),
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
        options: const OfficeViewOptions(
          minZoom: ZoomLevel.percent(25),
          maxZoom: ZoomLevel.percent(600),
        ),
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
        options: const OfficeViewOptions(
          minZoom: ZoomLevel.percent(10),
          maxZoom: ZoomLevel.percent(900),
        ),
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
        viewOptions: const OfficeViewOptions(minZoom: ZoomLevel.percent(10)),
      );
      addTearDown(c.dispose);
      await c.load(const DocumentSource.file('a.docx'));
      c.setZoom(const ZoomLevel.percent(100));
      expect(c.zoom.scale, closeTo(1, 1e-9));
      expect(c.zoomSteps, defaultZoomSteps);
    });
  });

  group('zoom with a view attached', () {
    test(
      'the view drives the zoom: reports replace the headless value',
      () async {
        final binding = _Binding();
        final c = await _ready(binding: binding);
        final seen = <double>[];
        c.zoomListenable.addListener(() => seen.add(c.zoom.percent));
        c.viewportZoomChanged(_zoom(56.25, level: ZoomLevel.fitWidth));
        expect(c.zoom.percent, closeTo(56.25, 1e-9));
        expect(c.zoom.fit, ZoomFit.width);
        c.viewportZoomChanged(_zoom(120));
        expect(seen, [closeTo(56.25, 1e-9), 120]);
      },
    );

    test('setZoom, zoomIn and zoomOut are forwarded to the view', () async {
      final binding = _Binding();
      final c = await _ready(binding: binding);
      c.viewportZoomChanged(_zoom(100));
      c.setZoom(ZoomLevel.fitPage, focalPoint: const Offset(5, 6));
      expect(binding.zooms.last, (ZoomLevel.fitPage, const Offset(5, 6)));
      c.zoomIn();
      expect(binding.zooms.last.$1, const ZoomLevel.percent(125));
      c.zoomOut();
      expect(binding.zooms.last.$1, const ZoomLevel.percent(75));
      // While an animation to a percent runs the level is the target, so
      // repeated zoomIn keeps climbing the ladder.
      c.viewportZoomChanged(_zoom(110, level: const ZoomLevel.percent(150)));
      c.zoomIn();
      expect(binding.zooms.last.$1, const ZoomLevel.percent(200));
    });

    test('the view position feeds viewState and survives detaching', () async {
      final binding = _Binding();
      final c = await _ready(binding: binding);
      expect(c.viewState.position, const Offset(3, 4));
      c.viewportZoomChanged(_zoom(180));
      c.detachViewport(binding);
      expect(
        c.zoom.percent,
        closeTo(180, 1e-6),
        reason: 'the last reported zoom is kept without a view',
      );
      expect(c.viewState.position, const Offset(3, 4));
      expect(c.takePendingPosition(), const Offset(3, 4));
      expect(c.takePendingPosition(), isNull);
    });

    test('the requested zoom is kept for the view to start at', () async {
      final c = OfficeDocumentController(
        registry: OfficeEngineRegistry(engines: [FakeOfficeEngine()]),
      );
      addTearDown(c.dispose);
      expect(c.requestedZoom, isNull);
      await c.load(
        const DocumentSource.file('a.docx'),
        initialZoom: const ZoomLevel.percent(150),
      );
      expect(c.requestedZoom, const ZoomLevel.percent(150));
      expect(c.zoom.percent, closeTo(150, 1e-6));
    });

    test('changing the zoom range re-clamps the headless zoom', () async {
      final c = await _ready();
      c.setZoom(const ZoomLevel.percent(400));
      c.setViewOptions(
        c.viewOptions.copyWith(maxZoom: const ZoomLevel.percent(200)),
      );
      expect(c.zoom.percent, closeTo(200, 1e-6));
      expect(c.zoom.canZoomIn, isFalse);
    });
  });
}
