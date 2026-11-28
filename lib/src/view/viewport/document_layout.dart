import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' show Axis;

/// How much the document coordinates of existing parts moved when the layout
/// changed. The viewport adds [originShift] to its origin so what the user
/// looks at stays where it is.
final class LayoutDelta {
  const LayoutDelta(this.originShift);

  static const LayoutDelta zero = LayoutDelta(Offset.zero);

  /// Shift of existing parts, in document points.
  final Offset originShift;

  bool get isZero => originShift == Offset.zero;

  @override
  String toString() => 'LayoutDelta($originShift)';
}

/// Where every part sits in document space (points, top-left origin).
///
/// Part sizes only ever grow in number: parts are appended, never moved along
/// the main axis (see [StripLayout.append]).
abstract interface class DocumentLayout {
  int get partCount;

  /// The size of part [i] in points.
  Size sizeOf(int i);

  /// The rectangle of part [i] in document points.
  Rect partRect(int i);

  /// The extent of everything, including the pending slot and padding.
  Size get contentSize;

  /// Where the next, not yet discovered part will go, or null.
  Rect? get pendingRect;

  /// Inclusive range of parts that intersect [docRect], or null.
  (int, int)? visibleRange(Rect docRect);

  /// Adds a part at the end.
  LayoutDelta append(Size size);
}

/// A strip of parts along [axis], centred on the cross axis.
///
/// Positions come from prefix sums, so [partRect] and [visibleRange] are
/// `O(1)` and `O(log n)` even for a 10,000-page PDF.
///
/// [append] never moves existing parts along the main axis. When the new part
/// is wider (cross axis) than all before, centred parts shift sideways; the
/// returned [LayoutDelta] says by how much so the viewport can compensate.
class StripLayout implements DocumentLayout {
  StripLayout({
    required this.axis,
    this.gap = 0,
    this.padding = 0,
    Iterable<Size> sizes = const [],
  }) {
    for (final s in sizes) {
      _add(_sane(s));
    }
  }

  final Axis axis;

  /// Space between parts along the main axis, in points.
  final double gap;

  /// Space around the strip, in points.
  final double padding;

  final List<Size> _sizes = [];
  final List<double> _starts = [];
  double _maxCross = 0;
  double _mainEnd = 0;

  /// While true, a slot the size of the last part is reserved after it (the
  /// ghost of a part a progressive document has not delivered yet).
  bool pending = false;

  bool get isVertical => axis == Axis.vertical;

  @override
  int get partCount => _sizes.length;

  @override
  Size sizeOf(int i) => _sizes[i];

  double _main(Size s) => isVertical ? s.height : s.width;
  double _cross(Size s) => isVertical ? s.width : s.height;

  static Size _sane(Size s) => Size(
    s.width.isFinite && s.width > 0 ? s.width : 1,
    s.height.isFinite && s.height > 0 ? s.height : 1,
  );

  /// The extent of the strip across the main axis, padding included.
  double get crossExtent => _maxCross + 2 * padding;

  /// Main-axis start of part [i].
  double mainStart(int i) => _starts[i];

  /// Main-axis length of part [i].
  double mainLength(int i) => _main(_sizes[i]);

  /// Main-axis end of part [i].
  double mainEnd(int i) => _starts[i] + _main(_sizes[i]);

  void _add(Size s) {
    final start = _sizes.isEmpty ? padding : _mainEnd + gap;
    _sizes.add(s);
    _starts.add(start);
    _mainEnd = start + _main(s);
    _maxCross = math.max(_maxCross, _cross(s));
  }

  @override
  LayoutDelta append(Size size) {
    final before = crossExtent;
    final hadParts = _sizes.isNotEmpty;
    _add(_sane(size));
    if (!hadParts) return LayoutDelta.zero;
    final shift = (crossExtent - before) / 2;
    if (shift == 0) return LayoutDelta.zero;
    return LayoutDelta(isVertical ? Offset(shift, 0) : Offset(0, shift));
  }

  @override
  Rect partRect(int i) {
    final s = _sizes[i];
    final cross = (crossExtent - _cross(s)) / 2;
    return isVertical
        ? Rect.fromLTWH(cross, _starts[i], s.width, s.height)
        : Rect.fromLTWH(_starts[i], cross, s.width, s.height);
  }

  @override
  Rect? get pendingRect {
    if (!pending || _sizes.isEmpty) return null;
    final s = _sizes.last;
    final start = _mainEnd + gap;
    final cross = (crossExtent - _cross(s)) / 2;
    return isVertical
        ? Rect.fromLTWH(cross, start, s.width, s.height)
        : Rect.fromLTWH(start, cross, s.width, s.height);
  }

  @override
  Size get contentSize {
    final end = pendingRect;
    final main =
        (end == null ? _mainEnd : (isVertical ? end.bottom : end.right)) +
        padding;
    final mainTotal = _sizes.isEmpty ? 2 * padding : main;
    return isVertical
        ? Size(crossExtent, mainTotal)
        : Size(mainTotal, crossExtent);
  }

  /// The last part that starts at or before main-axis position [pos]; the
  /// first part when [pos] is before all of them. Null without parts.
  int? partAtMain(double pos) {
    if (_sizes.isEmpty) return null;
    var lo = 0;
    var hi = _sizes.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_starts[mid] <= pos) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  @override
  (int, int)? visibleRange(Rect docRect) {
    if (_sizes.isEmpty) return null;
    final a = isVertical ? docRect.top : docRect.left;
    final b = isVertical ? docRect.bottom : docRect.right;
    var first = partAtMain(a)!;
    if (mainEnd(first) <= a) first++;
    // Last part starting before b.
    var lo = 0;
    var hi = _sizes.length - 1;
    var last = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_starts[mid] < b) {
        last = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (first >= _sizes.length || last < first) return null;
    return (first, last);
  }
}

/// One part at a time at a fixed spot: used for sheets. Every part shares the
/// same top-left corner, so switching parts needs no scrolling; only the
/// [current] one is ever visible.
class SinglePartLayout implements DocumentLayout {
  SinglePartLayout({
    this.padding = 0,
    Iterable<Size> sizes = const [],
    this.current = 0,
  }) {
    _sizes.addAll(sizes.map(StripLayout._sane));
  }

  final double padding;

  /// The visible part.
  int current;

  final List<Size> _sizes = [];

  @override
  int get partCount => _sizes.length;

  @override
  Size sizeOf(int i) => _sizes[i];

  @override
  Rect partRect(int i) =>
      Rect.fromLTWH(padding, padding, _sizes[i].width, _sizes[i].height);

  @override
  Size get contentSize {
    if (_sizes.isEmpty) return Size(2 * padding, 2 * padding);
    final s = _sizes[current.clamp(0, _sizes.length - 1)];
    return Size(s.width + 2 * padding, s.height + 2 * padding);
  }

  @override
  Rect? get pendingRect => null;

  @override
  (int, int)? visibleRange(Rect docRect) {
    if (_sizes.isEmpty) return null;
    final i = current.clamp(0, _sizes.length - 1);
    return partRect(i).overlaps(docRect) ? (i, i) : null;
  }

  @override
  LayoutDelta append(Size size) {
    _sizes.add(StripLayout._sane(size));
    return LayoutDelta.zero;
  }
}
