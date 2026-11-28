// Pure-Dart image comparison for the fidelity scoreboard (no dart:ui, so it
// is unit-testable anywhere).
import 'dart:math' as math;
import 'dart:typed_data';

/// An 8-bit grayscale image.
class GrayImage {
  GrayImage(this.width, this.height, this.pixels)
    : assert(pixels.length == width * height);

  final int width;
  final int height;
  final Uint8List pixels;

  /// From straight (non-premultiplied) RGBA, composited over white.
  factory GrayImage.fromRgba(int width, int height, Uint8List rgba) {
    final out = Uint8List(width * height);
    for (var i = 0, p = 0; i < out.length; i++, p += 4) {
      final a = rgba[p + 3] / 255.0;
      final r = rgba[p] * a + 255 * (1 - a);
      final g = rgba[p + 1] * a + 255 * (1 - a);
      final b = rgba[p + 2] * a + 255 * (1 - a);
      out[i] = (0.299 * r + 0.587 * g + 0.114 * b).round().clamp(0, 255);
    }
    return GrayImage(width, height, out);
  }

  /// Box-filter resize to [newWidth] keeping the aspect ratio.
  GrayImage scaledToWidth(int newWidth) {
    if (newWidth == width) return this;
    final newHeight = math.max(1, (height * newWidth / width).round());
    final out = Uint8List(newWidth * newHeight);
    final sx = width / newWidth;
    final sy = height / newHeight;
    for (var y = 0; y < newHeight; y++) {
      final y0 = (y * sy).floor();
      final y1 = math.min(height, math.max(y0 + 1, ((y + 1) * sy).ceil()));
      for (var x = 0; x < newWidth; x++) {
        final x0 = (x * sx).floor();
        final x1 = math.min(width, math.max(x0 + 1, ((x + 1) * sx).ceil()));
        var sum = 0;
        for (var yy = y0; yy < y1; yy++) {
          final row = yy * width;
          for (var xx = x0; xx < x1; xx++) {
            sum += pixels[row + xx];
          }
        }
        out[y * newWidth + x] = sum ~/ ((y1 - y0) * (x1 - x0));
      }
    }
    return GrayImage(newWidth, newHeight, out);
  }

  /// The top [rows] rows.
  GrayImage cropTop(int rows) => rows >= height
      ? this
      : GrayImage(width, rows, Uint8List.sublistView(pixels, 0, width * rows));
}

/// Result of comparing a render to its reference.
class Similarity {
  const Similarity({
    required this.ssim,
    required this.meanAbsDiff,
    required this.comparedRows,
  });

  /// Mean SSIM over the blocks where either image has ink (blank paper is
  /// ignored, otherwise every page would score about 0.95).
  final double ssim;

  /// Mean absolute pixel difference over the whole compared area, 0..1.
  final double meanAbsDiff;
  final int comparedRows;
}

/// Compares [render] with [reference]: the reference is scaled to the render's
/// width and both are cropped to the shorter height (Quick Look thumbnails are
/// letterboxed or cropped differently from the page).
///
/// SSIM is taken after both are reduced to [ssimWidth] pixels wide: at full
/// size, a 1 px text shift or a different font scores about 0, which would
/// make the scoreboard blind to everything but pixel-exact output. At this
/// size text lines are grey bars, so the score tracks where blocks of ink sit
/// (margins, columns, tables, line breaks) rather than glyph shapes.
Similarity compareImages(
  GrayImage render,
  GrayImage reference, {
  int ssimWidth = 200,
}) {
  final ref = reference.scaledToWidth(render.width);
  final rows = math.min(render.height, ref.height);
  final a = render.cropTop(rows);
  final b = ref.cropTop(rows);
  final w = math.min(ssimWidth, render.width);
  return Similarity(
    ssim: _contentSsim(a.scaledToWidth(w), b.scaledToWidth(w)),
    meanAbsDiff: _meanAbsDiff(a, b),
    comparedRows: rows,
  );
}

double _meanAbsDiff(GrayImage a, GrayImage b) {
  var sum = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    sum += (a.pixels[i] - b.pixels[i]).abs();
  }
  return a.pixels.isEmpty ? 0 : sum / a.pixels.length / 255;
}

const double _c1 = (0.01 * 255) * (0.01 * 255);
const double _c2 = (0.03 * 255) * (0.03 * 255);

/// SSIM with 6x6 windows at stride 3, averaged over windows holding ink.
double _contentSsim(GrayImage a, GrayImage b) {
  const win = 6, stride = 3;
  final w = a.width, h = a.height;
  if (w < win || h < win) return 1;
  var total = 0.0;
  var count = 0;
  for (var y = 0; y + win <= h; y += stride) {
    for (var x = 0; x + win <= w; x += stride) {
      var sa = 0, sb = 0, saa = 0, sbb = 0, sab = 0, minA = 255, minB = 255;
      for (var yy = 0; yy < win; yy++) {
        final row = (y + yy) * w + x;
        for (var xx = 0; xx < win; xx++) {
          final pa = a.pixels[row + xx];
          final pb = b.pixels[row + xx];
          sa += pa;
          sb += pb;
          saa += pa * pa;
          sbb += pb * pb;
          sab += pa * pb;
          if (pa < minA) minA = pa;
          if (pb < minB) minB = pb;
        }
      }
      if (minA > 250 && minB > 250) continue; // blank in both
      const n = win * win;
      final ma = sa / n, mb = sb / n;
      final va = saa / n - ma * ma;
      final vb = sbb / n - mb * mb;
      final cov = sab / n - ma * mb;
      total +=
          ((2 * ma * mb + _c1) * (2 * cov + _c2)) /
          ((ma * ma + mb * mb + _c1) * (va + vb + _c2));
      count++;
    }
  }
  return count == 0 ? 1 : (total / count).clamp(0.0, 1.0);
}
