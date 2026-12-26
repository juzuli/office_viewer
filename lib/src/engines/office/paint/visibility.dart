import 'dart:typed_data';
import 'dart:ui';

import '../model/display_list.dart';

/// [region] expressed in a group's local space: the bounding box of [region]
/// mapped through the inverse of the 2D part of [m] (a 4x4 column-major
/// matrix), or null when the matrix is not invertible.
Rect? regionToLocal(Rect region, Float64List? m) {
  if (m == null) return region;
  final a = m[0], b = m[1], c = m[4], d = m[5], tx = m[12], ty = m[13];
  final det = a * d - b * c;
  if (det.abs() < 1e-12) return null;
  Offset inv(double x, double y) {
    final px = x - tx, py = y - ty;
    return Offset((d * px - c * py) / det, (-b * px + a * py) / det);
  }

  final p = [
    inv(region.left, region.top),
    inv(region.right, region.top),
    inv(region.right, region.bottom),
    inv(region.left, region.bottom),
  ];
  var l = p[0].dx, t = p[0].dy, r = l, bt = t;
  for (final o in p) {
    if (o.dx < l) l = o.dx;
    if (o.dx > r) r = o.dx;
    if (o.dy < t) t = o.dy;
    if (o.dy > bt) bt = o.dy;
  }
  return Rect.fromLTRB(l, t, r, bt);
}

/// Whether [bounds] meets [region] (touching counts: hairlines on an edge).
bool meets(Rect bounds, Rect region) =>
    bounds.right >= region.left &&
    bounds.left <= region.right &&
    bounds.bottom >= region.top &&
    bounds.top <= region.bottom;

/// Calls [visit] for every leaf op (everything but [GroupOp]) that can touch
/// [region] (in the space of [ops]), descending into groups only when their
/// bounds meet the region and mapping the region into each group's space.
/// [boundsOf] gives what an op actually paints, which can exceed its box.
void walkVisible(
  List<DisplayOp> ops,
  Rect region,
  Rect Function(DisplayOp op) boundsOf,
  void Function(DisplayOp op) visit,
) {
  for (final op in ops) {
    if (!meets(boundsOf(op), region)) continue;
    if (op is GroupOp) {
      final local = regionToLocal(region, op.transform);
      if (local == null) continue;
      final clip = op.clip;
      final r = clip == null ? local : local.intersect(clip);
      if (r.isEmpty && clip != null) continue;
      walkVisible(op.children, r, boundsOf, visit);
    } else {
      visit(op);
    }
  }
}
