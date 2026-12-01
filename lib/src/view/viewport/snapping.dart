import 'dart:ui';

import 'package:flutter/widgets.dart' show ClampingScrollSimulation;

import 'document_layout.dart';
import 'viewport_transform.dart';

/// What to do when a drag ends in a paged mode.
sealed class SnapDecision {
  const SnapDecision();
}

/// Animate to [origin] (document points), which shows [part] aligned.
final class SnapToPart extends SnapDecision {
  const SnapToPart(this.part, this.origin);

  final int part;
  final Offset origin;

  @override
  String toString() => 'SnapToPart($part)';
}

/// Keep scrolling freely (fling) but stay inside the main-axis origin range
/// [minMain]..[maxMain] (document points): the part being looked at.
final class FreeScroll extends SnapDecision {
  const FreeScroll(this.part, this.minMain, this.maxMain);

  final int part;
  final double minMain;
  final double maxMain;

  @override
  String toString() => 'FreeScroll($part, $minMain..$maxMain)';
}

/// Decides where a paged viewport settles.
///
/// * A part that **fits** the viewport behaves like a pager: it settles on
///   the nearest part, or on the next/previous one after a fling.
/// * A part that is **larger** (zoomed in) scrolls freely inside its bounds.
/// * A fling that would carry the view past the edge of such a part, or a
///   drag that already pulled well past it, **pages on** to the neighbour.
class PartSnapPolicy {
  const PartSnapPolicy({this.flingVelocity = 500, this.edgeFraction = 0.2});

  /// Fling speed, in logical px/s, from which a gesture counts as a fling.
  final double flingVelocity;

  /// How far past the edge of a zoomed part (as a fraction of the viewport)
  /// a drag must be to page on.
  final double edgeFraction;

  /// The main-axis origin (document points) that shows [part] aligned. A
  /// part that fits sits at the top of a vertical strip, under the strip's
  /// padding like the first page of a document (centring a landscape slide
  /// on a tall phone left it floating mid-screen), and centred in a
  /// horizontal one, like a carousel. A larger part shows its start (or its
  /// end when [fromEnd]).
  double alignedMain({
    required StripLayout layout,
    required int part,
    required double visibleMain,
    bool fromEnd = false,
  }) {
    final start = layout.mainStart(part);
    final len = layout.mainLength(part);
    if (len <= visibleMain) {
      return layout.isVertical
          ? start - layout.padding
          : start + len / 2 - visibleMain / 2;
    }
    return fromEnd ? start + len - visibleMain : start;
  }

  Offset _withMain(StripLayout layout, Offset origin, double main) =>
      layout.isVertical ? Offset(origin.dx, main) : Offset(main, origin.dy);

  /// Decides what happens after a drag ended at [t].
  ///
  /// [mainVelocity] is the speed of the **origin** along the main axis in
  /// document points per second: positive means toward the next part.
  SnapDecision decide({
    required StripLayout layout,
    required ViewportTransform t,
    required Size viewport,
    required double mainVelocity,
  }) {
    assert(layout.partCount > 0);
    final vertical = layout.isVertical;
    final viewMain = vertical ? viewport.height : viewport.width;
    final visible = viewMain / t.scale;
    final o = vertical ? t.origin.dy : t.origin.dx;
    final centre = o + visible / 2;
    final fling = mainVelocity.abs() * t.scale >= flingVelocity;
    final forward = mainVelocity > 0;
    final last = layout.partCount - 1;

    final p = (layout.partAtMain(centre) ?? 0).clamp(0, last);
    final len = layout.mainLength(p);
    final start = layout.mainStart(p);
    final fits = len <= visible + 0.5 / t.scale;

    SnapToPart snap(int part, {bool fromEnd = false}) => SnapToPart(
      part,
      _withMain(
        layout,
        t.origin,
        alignedMain(
          layout: layout,
          part: part,
          visibleMain: visible,
          fromEnd: fromEnd,
        ),
      ),
    );

    if (fits) {
      // Parts that fit sit at the top line of a vertical strip (under the
      // padding) and at the centre of a horizontal one: measure there.
      final frac = vertical
          ? _startFraction(layout, o + layout.padding)
          : _pageFraction(layout, centre);
      var target = frac.round();
      if (fling) {
        // Like a pager: a fling adds half a part in its direction, so it
        // moves on from the part the view mostly shows.
        final near = frac.round();
        target = (frac - near).abs() < 1e-6
            ? near + (forward ? 1 : -1)
            : (frac + (forward ? 0.5 : -0.5)).round();
      }
      return snap(target.clamp(0, last), fromEnd: !forward && fling);
    }

    // The part is larger than the viewport: free scroll inside it.
    final lo = start;
    final hi = start + len - visible;
    final threshold = edgeFraction * visible;
    if (o > hi + 1e-6) {
      final past = o - hi;
      if (p < last && (past >= threshold || (fling && forward))) {
        return snap(p + 1);
      }
      return snap(p, fromEnd: true);
    }
    if (o < lo - 1e-6) {
      final past = lo - o;
      if (p > 0 && (past >= threshold || (fling && !forward))) {
        return snap(p - 1, fromEnd: true);
      }
      return snap(p);
    }
    if (fling) {
      // Would the fling reach beyond the edge? Estimate its travel.
      final travel = _flingTravel(mainVelocity * t.scale) / t.scale;
      final end = o + (forward ? travel : -travel);
      if (forward && end > hi + threshold && p < last) return snap(p + 1);
      if (!forward && end < lo - threshold && p > 0) {
        return snap(p - 1, fromEnd: true);
      }
    }
    return FreeScroll(p, lo, hi);
  }

  /// Where [line] is among the part starts, as a fractional part index.
  static double _startFraction(StripLayout layout, double line) {
    final n = layout.partCount;
    if (n == 1 || line <= layout.mainStart(0)) return 0;
    if (line >= layout.mainStart(n - 1)) return (n - 1).toDouble();
    var lo = 0;
    var hi = n - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (layout.mainStart(mid) <= line) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final a = layout.mainStart(lo);
    final b = layout.mainStart(lo + 1);
    return lo + (line - a) / (b - a);
  }

  /// Where the viewport centre is, as a fractional part index.
  static double _pageFraction(StripLayout layout, double centre) {
    final n = layout.partCount;
    double c(int i) => layout.mainStart(i) + layout.mainLength(i) / 2;
    if (centre <= c(0)) return 0;
    if (centre >= c(n - 1)) return (n - 1).toDouble();
    var i = layout.partAtMain(centre) ?? 0;
    if (centre < c(i)) i--;
    i = i.clamp(0, n - 2);
    final a = c(i);
    final b = c(i + 1);
    return i + (centre - a) / (b - a);
  }

  /// The distance (px) a fling of [velocity] px/s travels with the same
  /// physics the viewport uses.
  static double _flingTravel(double velocity) =>
      ClampingScrollSimulation(position: 0, velocity: velocity.abs()).x(100);
}
