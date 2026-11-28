import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../../../../api/links.dart';
import '../file.dart';
import '../objects.dart';
import 'names.dart';
import 'page_tree.dart';

/// Applies the affine matrix [m] (`a b c d e f`) to a user-space rectangle
/// and returns the bounding box.
Rect transformRect(List<double> m, double x0, double y0, double x1, double y1) {
  final xs = <double>[];
  final ys = <double>[];
  for (final (x, y) in [(x0, y0), (x1, y0), (x0, y1), (x1, y1)]) {
    xs.add(m[0] * x + m[2] * y + m[4]);
    ys.add(m[1] * x + m[3] * y + m[5]);
  }
  return Rect.fromLTRB(
    xs.reduce(math.min),
    ys.reduce(math.min),
    xs.reduce(math.max),
    ys.reduce(math.max),
  );
}

/// Link annotations of [page] as [PartLink]s (part points). Annotations with
/// neither a URL nor a destination are skipped.
List<PartLink> readLinks(PdfFile file, PdfPage page, Destinations dests) {
  final annots = file.arrayOf(page.dict['Annots']);
  if (annots == null) return const [];
  final m = page.toPartMatrix;
  final out = <PartLink>[];
  final limit = annots.items.length > 100000 ? 100000 : annots.items.length;
  for (var i = 0; i < limit; i++) {
    final a = file.dictOf(annots.items[i]);
    if (a == null || file.nameOf(a['Subtype']) != 'Link') continue;
    final flags = file.numOf(a['F'])?.toInt() ?? 0;
    if (flags & 0x02 != 0) continue; // hidden
    LinkTarget? target;
    if (a['A'] != null) target = dests.resolveAction(a['A']);
    if (target == null && a['Dest'] != null) {
      target = dests.resolveDest(a['Dest']);
    }
    if (target == null) continue;
    final rects = <Rect>[];
    final q = file.arrayOf(a['QuadPoints']);
    if (q != null && q.items.length >= 8) {
      final v = <double>[];
      for (final o in q.items) {
        final n = file.numOf(o);
        v.add(n == null || !n.isFinite ? 0 : n.toDouble());
      }
      for (var k = 0; k + 8 <= v.length; k += 8) {
        final xs = [v[k], v[k + 2], v[k + 4], v[k + 6]];
        final ys = [v[k + 1], v[k + 3], v[k + 5], v[k + 7]];
        rects.add(
          transformRect(
            m,
            xs.reduce(math.min),
            ys.reduce(math.min),
            xs.reduce(math.max),
            ys.reduce(math.max),
          ),
        );
      }
    }
    if (rects.isEmpty) {
      final r = file.rectOf(a['Rect']);
      if (r == null) continue;
      rects.add(transformRect(m, r[0], r[1], r[2], r[3]));
    }
    final contents = file.textOf(a['Contents']);
    out.add(
      PartLink(
        partIndex: page.index,
        rects: rects,
        target: target,
        tooltip: contents != null && contents.isNotEmpty ? contents : null,
      ),
    );
  }
  return out;
}
