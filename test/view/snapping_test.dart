import 'dart:ui';

import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/view/viewport/document_layout.dart';
import 'package:office_viewer/src/view/viewport/snapping.dart';
import 'package:office_viewer/src/view/viewport/viewport_transform.dart';

const _viewport = Size(400, 600);
const _policy = PartSnapPolicy();

StripLayout _strip({Axis axis = Axis.vertical, int parts = 5}) => StripLayout(
  axis: axis,
  gap: 12,
  padding: 12,
  sizes: List.filled(parts, const Size(612, 792)),
);

SnapDecision _decide(
  StripLayout l, {
  required double origin,
  required double scale,
  double velocityPx = 0, // px/s of the content's travel toward the next part
}) {
  final t = ViewportTransform(
    origin: l.isVertical ? Offset(0, origin) : Offset(origin, 0),
    scale: scale,
  );
  return _policy.decide(
    layout: l,
    t: t,
    viewport: _viewport,
    mainVelocity: velocityPx / scale,
  );
}

int _part(SnapDecision d) => switch (d) {
  SnapToPart(:final part) => part,
  FreeScroll(:final part) => part,
};

void main() {
  group('a part that fits behaves like a pager', () {
    const s = 0.5; // 396 px tall parts in a 600 px viewport
    final l = _strip();
    const visible = 600 / s;
    double aligned(int p) =>
        _policy.alignedMain(layout: l, part: p, visibleMain: visible);
    // Distance between the origins that align two neighbouring parts.
    final step = aligned(3) - aligned(2);

    test('a vertical strip aligns a part that fits to its top', () {
      // Under the strip's padding, like the first page of a document.
      expect(aligned(0), closeTo(0, 1e-9));
      expect(aligned(2), closeTo(l.mainStart(2) - l.padding, 1e-9));
    });

    test('a horizontal strip centres a part that fits', () {
      final h = _strip(axis: Axis.horizontal);
      const vis = 400 / 0.4;
      final c = _policy.alignedMain(layout: h, part: 1, visibleMain: vis);
      expect(c + vis / 2, closeTo(h.mainStart(1) + h.mainLength(1) / 2, 1e-9));
    });

    test('at rest it stays on its part, aligned', () {
      final d = _decide(l, origin: aligned(2), scale: s);
      expect(d, isA<SnapToPart>());
      expect(_part(d), 2);
      expect((d as SnapToPart).origin.dy, closeTo(aligned(2), 1e-9));
    });

    test('a slow release settles on the nearest part', () {
      expect(_part(_decide(l, origin: aligned(2) + 0.3 * step, scale: s)), 2);
      expect(_part(_decide(l, origin: aligned(2) + 0.7 * step, scale: s)), 3);
      expect(_part(_decide(l, origin: aligned(2) - 0.3 * step, scale: s)), 2);
      expect(_part(_decide(l, origin: aligned(2) - 0.7 * step, scale: s)), 1);
    });

    test('a velocity below the fling threshold does not page', () {
      expect(
        _part(
          _decide(
            l,
            origin: aligned(2) + 0.3 * step,
            scale: s,
            velocityPx: 300,
          ),
        ),
        2,
      );
    });

    test('a fling pages on in its direction', () {
      expect(
        _part(_decide(l, origin: aligned(2), scale: s, velocityPx: 1500)),
        3,
      );
      expect(
        _part(_decide(l, origin: aligned(2), scale: s, velocityPx: -1500)),
        1,
      );
    });

    test('a fling past the half way point moves on by one part only', () {
      // 70% of the way to part 3 and flung forward: part 3, not 4.
      expect(
        _part(
          _decide(
            l,
            origin: aligned(2) + 0.7 * step,
            scale: s,
            velocityPx: 1500,
          ),
        ),
        3,
      );
      // 70% of the way and flung back: back to part 2.
      expect(
        _part(
          _decide(
            l,
            origin: aligned(2) + 0.7 * step,
            scale: s,
            velocityPx: -1500,
          ),
        ),
        2,
      );
    });

    test('the ends clamp', () {
      expect(
        _part(_decide(l, origin: aligned(0), scale: s, velocityPx: -3000)),
        0,
      );
      expect(
        _part(_decide(l, origin: aligned(4), scale: s, velocityPx: 3000)),
        4,
      );
      expect(_part(_decide(l, origin: aligned(0) - 500, scale: s)), 0);
      expect(_part(_decide(l, origin: aligned(4) + 500, scale: s)), 4);
    });

    test('a horizontal pager works the same way along x', () {
      final h = _strip(axis: Axis.horizontal);
      const hs = 0.4; // 245 px wide parts in a 400 px viewport
      const vis = 400 / hs;
      double c(int p) =>
          _policy.alignedMain(layout: h, part: p, visibleMain: vis);
      expect(
        _part(_decide(h, origin: c(1) + 0.7 * (c(2) - c(1)), scale: hs)),
        2,
      );
      expect(_part(_decide(h, origin: c(1), scale: hs, velocityPx: -1500)), 0);
    });
  });

  group('a zoomed part scrolls freely inside its bounds', () {
    const s = 2.0; // 1584 px tall parts: larger than the 600 px viewport
    final l = _strip();
    const visible = 600 / s;
    double lo(int p) => l.mainStart(p);
    double hi(int p) => l.mainStart(p) + l.mainLength(p) - visible;

    test('inside the part: free scroll limited to the part', () {
      final d = _decide(l, origin: (lo(2) + hi(2)) / 2, scale: s);
      expect(d, isA<FreeScroll>());
      final f = d as FreeScroll;
      expect(f.part, 2);
      expect(f.minMain, closeTo(lo(2), 1e-9));
      expect(f.maxMain, closeTo(hi(2), 1e-9));
    });

    test('a fling that stays inside does not page', () {
      final d = _decide(
        l,
        origin: (lo(2) + hi(2)) / 2,
        scale: s,
        velocityPx: 1500,
      );
      expect(d, isA<FreeScroll>());
    });

    test('a fling that would run past the edge pages on', () {
      final d = _decide(l, origin: hi(2) - 20, scale: s, velocityPx: 4000);
      expect(d, isA<SnapToPart>());
      expect(_part(d), 3);
      // The next part does not fit: it arrives top-aligned.
      expect((d as SnapToPart).origin.dy, closeTo(lo(3), 1e-9));
      final back = _decide(l, origin: lo(2) + 20, scale: s, velocityPx: -4000);
      expect(_part(back), 1);
      // The previous part arrives bottom-aligned.
      expect((back as SnapToPart).origin.dy, closeTo(hi(1), 1e-9));
    });

    test('pulled well past the edge pages on, slightly past springs back', () {
      final far = _decide(l, origin: hi(2) + 100, scale: s);
      expect(_part(far), 3);
      final near = _decide(l, origin: hi(2) + 20, scale: s);
      expect(_part(near), 2);
      expect((near as SnapToPart).origin.dy, closeTo(hi(2), 1e-9));
      final farBack = _decide(l, origin: lo(2) - 100, scale: s);
      expect(_part(farBack), 1);
      final nearBack = _decide(l, origin: lo(2) - 20, scale: s);
      expect(_part(nearBack), 2);
      expect((nearBack as SnapToPart).origin.dy, closeTo(lo(2), 1e-9));
    });

    test('a fling at the very edge of the first and last part stays', () {
      final first = _decide(l, origin: lo(0), scale: s, velocityPx: -4000);
      expect(first, isA<FreeScroll>().having((f) => f.part, 'part', 0));
      final last = _decide(l, origin: hi(4), scale: s, velocityPx: 4000);
      expect(last, isA<FreeScroll>().having((f) => f.part, 'part', 4));
      expect(_part(_decide(l, origin: hi(4) + 200, scale: s)), 4);
    });
  });

  group('decision matrix: velocity x position x fits', () {
    for (final fits in [true, false]) {
      for (final v in [-3000.0, -200.0, 0.0, 200.0, 3000.0]) {
        for (final frac in [0.0, 0.25, 0.5, 0.75, 1.0]) {
          test('fits=$fits v=$v position=$frac decides a valid part', () {
            final l = _strip();
            final s = fits ? 0.5 : 2.0;
            final visible = 600 / s;
            final a = fits
                ? _policy.alignedMain(layout: l, part: 2, visibleMain: visible)
                : l.mainStart(2);
            final b = fits
                ? _policy.alignedMain(layout: l, part: 3, visibleMain: visible)
                : l.mainStart(2) + l.mainLength(2) - visible;
            final d = _decide(
              l,
              origin: a + (b - a) * frac,
              scale: s,
              velocityPx: v,
            );
            expect(_part(d), inInclusiveRange(1, 4));
            if (d is FreeScroll) {
              expect(
                fits,
                isFalse,
                reason: 'a fitting part never free scrolls',
              );
              expect(d.minMain, lessThan(d.maxMain));
            }
          });
        }
      }
    }
  });
}
