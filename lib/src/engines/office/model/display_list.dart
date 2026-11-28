import 'dart:typed_data';
import 'dart:ui' show Color, Rect, Size;

import '../ooxml/drawing/charts/chart_model.dart';
import 'path_data.dart';
import 'text_block.dart';

/// The display list is **sendable data**: no `ui.Path`, `ui.Paragraph` or
/// `ui.Image` appears anywhere in it. Native objects live only in the UI
/// isolate's `PreparedPart` (see `paint/prepared_part.dart`).
///
/// Every op has [bounds]: the rectangle it covers in its *parent's* space (the
/// part's space at the top level, the group's local space inside a
/// [GroupOp]). The painter culls by them.
sealed class DisplayOp {
  const DisplayOp();

  Rect get bounds;
}

/// Children drawn under a [transform] (4x4, column-major, may be null for
/// identity), an optional [clip] (in the group's *local* space), and
/// [opacity]. [bounds] is the union of the children in the *parent's* space.
class GroupOp extends DisplayOp {
  const GroupOp({
    required this.bounds,
    required this.children,
    this.transform,
    this.clip,
    this.opacity = 1.0,
  });

  @override
  final Rect bounds;
  final List<DisplayOp> children;
  final Float64List? transform;
  final Rect? clip;
  final double opacity;
}

class FillRectOp extends DisplayOp {
  const FillRectOp(this.rect, this.color);

  final Rect rect;
  final Color color;

  @override
  Rect get bounds => rect;
}

/// A gradient fill over [bounds] (the shape's box in the path's space).
class GradientPaint {
  const GradientPaint({
    required this.colors,
    required this.stops,
    required this.bounds,
    this.angleDeg = 0,
    this.radial = false,
    this.focus,
  });

  final List<Color> colors;
  final List<double> stops;
  final Rect bounds;

  /// Direction of a linear gradient, clockwise from +x (`a:lin/@ang`).
  final double angleDeg;

  /// A path gradient (`a:path`): colour 0 at [focus] (fractions of [bounds]
  /// as `l, t, r, b` insets; centre when null), the last at the far edge.
  final bool radial;
  final ({double l, double t, double r, double b})? focus;
}

/// A two-colour hatch / dot pattern over [bounds] (`a:pattFill`).
class PatternPaint {
  const PatternPaint({
    required this.preset,
    required this.foreground,
    required this.background,
  });

  final String preset;
  final Color foreground;
  final Color background;
}

/// How a [PathOp] is painted. A [gradient] or [pattern] replaces the solid
/// [fill]; [dash] is the stroke's on / off lengths in points.
class PaintSpec {
  const PaintSpec({
    this.fill,
    this.stroke,
    this.strokeWidth = 1.0,
    this.gradient,
    this.pattern,
    this.dash,
    this.cap,
    this.join,
  });

  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
  final GradientPaint? gradient;
  final PatternPaint? pattern;
  final List<double>? dash;

  /// `rnd`, `sq` or `flat`.
  final String? cap;

  /// `round`, `bevel` or `miter`.
  final String? join;

  bool get hasFill => fill != null || gradient != null || pattern != null;
}

class PathOp extends DisplayOp {
  const PathOp(this.path, this.paint, this.bounds);

  /// Bounds are padded by the stroke width.
  factory PathOp.of(PathData path, PaintSpec paint) {
    final pad = paint.stroke == null ? 0.0 : paint.strokeWidth / 2 + 0.5;
    return PathOp(path, paint, path.bounds.inflate(pad));
  }

  final PathData path;
  final PaintSpec paint;

  @override
  final Rect bounds;
}

/// Text in [bounds]; see [TextBlock].
class TextOp extends DisplayOp {
  const TextOp(this.block, this.bounds);

  final TextBlock block;

  @override
  final Rect bounds;
}

/// A reference to an image part of the package (resolved lazily by the
/// per-handle `ImageStore`; the bytes are never in the display list).
class ImageRef {
  const ImageRef(this.path);

  /// Part path inside the package, e.g. `ppt/media/image1.png`.
  final String path;

  @override
  bool operator ==(Object other) => other is ImageRef && other.path == path;

  @override
  int get hashCode => path.hashCode;

  @override
  String toString() => 'ImageRef($path)';
}

/// A tiled picture: copies of the picture, [tileW] x [tileH] points, from
/// the top-left of the destination moved by [offsetX] / [offsetY].
class ImageTileSpec {
  const ImageTileSpec({
    required this.tileW,
    required this.tileH,
    this.offsetX = 0,
    this.offsetY = 0,
  });

  final double tileW;
  final double tileH;
  final double offsetX;
  final double offsetY;
}

class ImageOp extends DisplayOp {
  const ImageOp({
    required this.image,
    required this.dst,
    this.srcCrop,
    this.opacity = 1.0,
    this.clip,
    this.tile,
  });

  final ImageRef image;
  final Rect dst;

  /// Draw only inside this path (a picture filling a non-rectangular shape),
  /// in the same space as [dst].
  final PathData? clip;

  /// Repeat the picture instead of stretching it.
  final ImageTileSpec? tile;

  /// The visible part of the source as fractions `0..1` (`a:srcRect`), or the
  /// whole image when null.
  final Rect? srcCrop;
  final double opacity;

  @override
  Rect get bounds => dst;
}

/// A chart, parsed once into [model] and painted into [bounds].
class ChartOp extends DisplayOp {
  const ChartOp(this.model, this.bounds);

  final ChartModel model;

  @override
  final Rect bounds;
}

/// The ops of one part plus its size in points.
class DisplayList {
  const DisplayList({required this.ops, required this.size});

  final List<DisplayOp> ops;
  final Size size;

  static DisplayList blankWhite(Size size) => DisplayList(
    size: size,
    ops: [
      FillRectOp(
        Rect.fromLTWH(0, 0, size.width, size.height),
        const Color(0xFFFFFFFF),
      ),
    ],
  );

  /// Every op in the tree, depth first (tests and tools).
  Iterable<DisplayOp> get flat sync* {
    Iterable<DisplayOp> walk(List<DisplayOp> ops) sync* {
      for (final op in ops) {
        yield op;
        if (op is GroupOp) yield* walk(op.children);
      }
    }

    yield* walk(ops);
  }

  /// Rough bytes of data held, for cache accounting.
  int get estimatedBytes {
    var n = 64;
    for (final op in flat) {
      n += switch (op) {
        PathOp(:final path) => 96 + path.byteSize,
        TextOp(:final block) => 96 + block.byteSize,
        ChartOp(:final model) => 96 + model.byteSize,
        _ => 80,
      };
    }
    return n;
  }
}

/// A 4x4 column-major translation matrix.
Float64List translationMatrix(double dx, double dy) => Float64List.fromList([
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  dx, dy, 0, 1,
]);

/// The bounding box of [r] after the 2D part of the 4x4 matrix [m].
Rect transformBounds(Float64List m, Rect r) {
  final a = m[0], b = m[1], c = m[4], d = m[5], tx = m[12], ty = m[13];
  double x(double px, double py) => a * px + c * py + tx;
  double y(double px, double py) => b * px + d * py + ty;
  final xs = [
    x(r.left, r.top),
    x(r.right, r.top),
    x(r.right, r.bottom),
    x(r.left, r.bottom),
  ];
  final ys = [
    y(r.left, r.top),
    y(r.right, r.top),
    y(r.right, r.bottom),
    y(r.left, r.bottom),
  ];
  return Rect.fromLTRB(
    xs.reduce((p, q) => p < q ? p : q),
    ys.reduce((p, q) => p < q ? p : q),
    xs.reduce((p, q) => p > q ? p : q),
    ys.reduce((p, q) => p > q ? p : q),
  );
}

/// The union of the bounds of [ops] (empty list gives [Rect.zero]).
Rect unionBounds(List<DisplayOp> ops) {
  Rect? out;
  for (final op in ops) {
    out = out == null ? op.bounds : out.expandToInclude(op.bounds);
  }
  return out ?? Rect.zero;
}
