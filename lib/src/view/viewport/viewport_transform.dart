import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'document_layout.dart';

/// Maps document points to viewport logical pixels:
/// `viewport = (doc - origin) * scale`.
///
/// [origin] is the document point shown at the viewport's top-left corner;
/// content smaller than the viewport has a negative origin, which centres it.
/// The same transform serves every overlay, so nothing maps through more than
/// one coordinate space.
@immutable
final class ViewportTransform {
  const ViewportTransform({this.origin = Offset.zero, this.scale = 1.0});

  static const ViewportTransform identity = ViewportTransform();

  /// The document point (points) at the viewport's top-left.
  final Offset origin;

  /// Logical pixels per document point.
  final double scale;

  Offset docToViewport(Offset doc) => (doc - origin) * scale;

  Offset viewportToDoc(Offset viewport) => viewport / scale + origin;

  Rect docRectToViewport(Rect r) => Rect.fromLTRB(
    (r.left - origin.dx) * scale,
    (r.top - origin.dy) * scale,
    (r.right - origin.dx) * scale,
    (r.bottom - origin.dy) * scale,
  );

  /// The part of the document shown in a viewport of [viewport] size.
  Rect visibleDocRect(Size viewport) => Rect.fromLTWH(
    origin.dx,
    origin.dy,
    viewport.width / scale,
    viewport.height / scale,
  );

  /// The same view at [newScale] with the document point under [focal]
  /// (viewport coordinates) staying under it.
  ViewportTransform zoomedAround(Offset focal, double newScale) {
    final doc = viewportToDoc(focal);
    return ViewportTransform(origin: doc - focal / newScale, scale: newScale);
  }

  /// The view moved by [viewportDelta] logical pixels: content follows the
  /// finger.
  ViewportTransform panned(Offset viewportDelta) =>
      ViewportTransform(origin: origin - viewportDelta / scale, scale: scale);

  ViewportTransform withOrigin(Offset o) =>
      ViewportTransform(origin: o, scale: scale);

  ViewportTransform withScale(double s) =>
      ViewportTransform(origin: origin, scale: s);

  /// Interpolates from [a] to [b] like a "fly to": the scale changes
  /// geometrically around the one screen point that is fixed between the two
  /// views, so zooming looks steady. Same-scale views interpolate linearly.
  static ViewportTransform lerp(
    ViewportTransform a,
    ViewportTransform b,
    double t,
  ) {
    if (t <= 0) return a;
    if (t >= 1) return b;
    final ds = b.scale - a.scale;
    if (ds.abs() < 1e-9 * math.max(a.scale, b.scale)) {
      return ViewportTransform(
        origin: Offset.lerp(a.origin, b.origin, t)!,
        scale: a.scale,
      );
    }
    // The doc point whose viewport position is the same in a and b.
    final fixedDoc = Offset(
      (b.origin.dx * b.scale - a.origin.dx * a.scale) / ds,
      (b.origin.dy * b.scale - a.origin.dy * a.scale) / ds,
    );
    final pivot = a.docToViewport(fixedDoc);
    final s = a.scale * math.pow(b.scale / a.scale, t);
    return a.zoomedAround(pivot, s.toDouble());
  }

  @override
  bool operator ==(Object other) =>
      other is ViewportTransform &&
      other.origin == origin &&
      other.scale == scale;

  @override
  int get hashCode => Object.hash(origin, scale);

  @override
  String toString() =>
      'ViewportTransform(origin $origin, scale ${scale.toStringAsFixed(4)})';
}

/// A position inside a part.
final class PartHit {
  const PartHit(this.part, this.position);

  final int part;

  /// In part points, top-left origin.
  final Offset position;

  @override
  String toString() => 'PartHit($part, $position)';
}

/// Part <-> viewport mapping and hit-testing over one layout and transform.
final class DocumentGeometry {
  const DocumentGeometry({
    required this.layout,
    required this.transform,
    required this.viewportSize,
  });

  final DocumentLayout layout;
  final ViewportTransform transform;
  final Size viewportSize;

  /// A part point in viewport logical pixels.
  Offset partToViewport(int part, Offset point) =>
      transform.docToViewport(layout.partRect(part).topLeft + point);

  /// A part rectangle (part points) in viewport logical pixels.
  Rect partRectToViewport(int part, Rect rect) =>
      transform.docRectToViewport(rect.shift(layout.partRect(part).topLeft));

  /// Where part [part] is on screen.
  Rect partBounds(int part) =>
      transform.docRectToViewport(layout.partRect(part));

  /// A viewport position as a point in [part] (it need not lie inside it).
  Offset viewportToPart(int part, Offset viewport) =>
      transform.viewportToDoc(viewport) - layout.partRect(part).topLeft;

  /// The part under [viewport], or null over the gaps and padding.
  PartHit? hitTest(Offset viewport) {
    final doc = transform.viewportToDoc(viewport);
    final range = layout.visibleRange(
      Rect.fromLTWH(doc.dx, doc.dy, 0.001, 0.001),
    );
    if (range == null) return null;
    for (var i = range.$1; i <= range.$2; i++) {
      final r = layout.partRect(i);
      if (r.contains(doc)) return PartHit(i, doc - r.topLeft);
    }
    return null;
  }

  /// The parts visible in the viewport, grown by [inflate] logical pixels on
  /// every side.
  (int, int)? visibleParts({double inflate = 0}) => layout.visibleRange(
    transform.visibleDocRect(viewportSize).inflate(inflate / transform.scale),
  );
}
