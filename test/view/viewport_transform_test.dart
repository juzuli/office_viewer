import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/view/viewport/document_layout.dart';
import 'package:office_viewer/src/view/viewport/viewport_transform.dart';

void main() {
  group('ViewportTransform', () {
    test('maps document points to the viewport and back', () {
      const t = ViewportTransform(origin: Offset(100, 50), scale: 2);
      expect(t.docToViewport(const Offset(110, 60)), const Offset(20, 20));
      expect(t.viewportToDoc(const Offset(20, 20)), const Offset(110, 60));
      expect(
        t.docRectToViewport(const Rect.fromLTWH(100, 50, 10, 5)),
        const Rect.fromLTWH(0, 0, 20, 10),
      );
      expect(
        t.visibleDocRect(const Size(400, 600)),
        const Rect.fromLTWH(100, 50, 200, 300),
      );
    });

    test('panned moves content with the finger', () {
      const t = ViewportTransform(origin: Offset(10, 10), scale: 2);
      final p = t.panned(const Offset(20, -40));
      // Content moved right/up on screen = the origin moved left/down.
      expect(p.origin, const Offset(0, 30));
      expect(p.scale, 2);
    });

    test('focal invariance: zoomedAround keeps the point under the fingers '
        '(random transforms, drift <= 0.5 px)', () {
      final rnd = math.Random(42);
      var worst = 0.0;
      for (var i = 0; i < 2000; i++) {
        final t = ViewportTransform(
          origin: Offset(
            (rnd.nextDouble() - 0.5) * 20000,
            (rnd.nextDouble() - 0.5) * 50000,
          ),
          scale: 0.02 + rnd.nextDouble() * 12,
        );
        final focal = Offset(rnd.nextDouble() * 1200, rnd.nextDouble() * 900);
        final s = 0.02 + rnd.nextDouble() * 12;
        final doc = t.viewportToDoc(focal);
        final z = t.zoomedAround(focal, s);
        final drift = (z.docToViewport(doc) - focal).distance;
        worst = math.max(worst, drift);
        expect(z.scale, s);
        expect(drift, lessThanOrEqualTo(0.5), reason: '$t around $focal -> $s');
      }
      // Far better than the bound in practice.
      expect(worst, lessThan(1e-6));
    });

    test('a gesture composition keeps the start focal under the focal: '
        'start.zoomedAround(f0, s).panned(f - f0)', () {
      final rnd = math.Random(7);
      for (var i = 0; i < 500; i++) {
        final start = ViewportTransform(
          origin: Offset(rnd.nextDouble() * 3000, rnd.nextDouble() * 9000),
          scale: 0.3 + rnd.nextDouble() * 4,
        );
        final f0 = Offset(rnd.nextDouble() * 400, rnd.nextDouble() * 800);
        final f =
            f0 + Offset(rnd.nextDouble() * 80 - 40, rnd.nextDouble() * 80);
        final s = start.scale * (0.3 + rnd.nextDouble() * 4);
        final doc = start.viewportToDoc(f0);
        final t = start.zoomedAround(f0, s).panned(f - f0);
        expect((t.docToViewport(doc) - f).distance, lessThan(1e-6));
      }
    });

    test('lerp: endpoints, monotonic scale and a fixed screen point', () {
      const a = ViewportTransform(origin: Offset(0, 0), scale: 1);
      const b = ViewportTransform(origin: Offset(300, 200), scale: 4);
      expect(ViewportTransform.lerp(a, b, 0), a);
      expect(ViewportTransform.lerp(a, b, 1), b);
      var last = 1.0;
      for (var i = 1; i < 10; i++) {
        final m = ViewportTransform.lerp(a, b, i / 10);
        expect(m.scale, greaterThan(last));
        last = m.scale;
      }
      // Same-scale views interpolate linearly.
      final c = ViewportTransform.lerp(
        a,
        const ViewportTransform(origin: Offset(10, 20), scale: 1),
        0.5,
      );
      expect(c.origin, const Offset(5, 10));
    });
  });

  group('DocumentGeometry', () {
    final layout = StripLayout(
      axis: Axis.vertical,
      gap: 10,
      padding: 10,
      sizes: const [Size(100, 200), Size(100, 200)],
    );
    final geo = DocumentGeometry(
      layout: layout,
      transform: const ViewportTransform(origin: Offset(0, 0), scale: 2),
      viewportSize: const Size(300, 400),
    );

    test('part <-> viewport mapping', () {
      // Part 0 sits at (10, 10) in document space.
      expect(geo.partBounds(0), const Rect.fromLTWH(20, 20, 200, 400));
      expect(geo.partToViewport(0, const Offset(5, 5)), const Offset(30, 30));
      expect(
        geo.partRectToViewport(1, const Rect.fromLTWH(0, 0, 10, 10)),
        const Rect.fromLTWH(20, 440, 20, 20),
      );
      expect(geo.viewportToPart(0, const Offset(30, 30)), const Offset(5, 5));
    });

    test('hit testing finds the part under a point, not the gaps', () {
      final hit = geo.hitTest(const Offset(30, 30))!;
      expect(hit.part, 0);
      expect(hit.position, const Offset(5, 5));
      expect(geo.hitTest(const Offset(5, 5)), isNull, reason: 'padding');
      // The gap between the parts: doc y 210..220 = viewport y 420..440.
      expect(geo.hitTest(const Offset(100, 430)), isNull);
      expect(geo.hitTest(const Offset(100, 450))!.part, 1);
    });

    test('visibleParts', () {
      expect(geo.visibleParts(), (0, 0));
      expect(geo.visibleParts(inflate: 100), (0, 1));
    });
  });
}
