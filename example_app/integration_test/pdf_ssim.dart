// Image similarity for the PDF device tests: the mean structural similarity
// (SSIM, Wang et al. 2004) of two renderings of the same page, so "the
// decrypt-and-rewrite path renders the same as the native password path" is a
// number (target >= 0.99). Pure Dart, no dependencies: the host unit test
// test/engines/pdf/pdf_ssim_test.dart imports this file.

import 'dart:math' as math;
import 'dart:typed_data';

/// Mean SSIM of two images of `width x height` pixels, 4 bytes per pixel, as
/// luma. Identical images give 1.0, unrelated ones close to 0.
///
/// The score is the mean over `window x window` blocks taken every `stride`
/// pixels (uniform weights, the usual constants `K1 = 0.01`, `K2 = 0.03` on
/// an 8-bit range). [rowBytesA] and [rowBytesB] default to `width * 4`.
/// Pixels are read as R, G, B (or B, G, R when [bgra]): both images must use
/// the same order, which only changes the luma weights.
double ssim(
  Uint8List a,
  Uint8List b,
  int width,
  int height, {
  int? rowBytesA,
  int? rowBytesB,
  bool bgra = false,
  int window = 8,
  int stride = 4,
}) {
  assert(window > 1 && stride > 0);
  if (width < window || height < window) {
    window = math.min(width, height);
    if (window < 2) return a.isEmpty && b.isEmpty ? 1.0 : _flat(a, b);
  }
  final ra = rowBytesA ?? width * 4;
  final rb = rowBytesB ?? width * 4;
  final la = _luma(a, width, height, ra, bgra);
  final lb = _luma(b, width, height, rb, bgra);

  const l = 255.0;
  const c1 = (0.01 * l) * (0.01 * l);
  const c2 = (0.03 * l) * (0.03 * l);
  final n = (window * window).toDouble();

  var sum = 0.0;
  var count = 0;
  for (var y = 0; y + window <= height; y += stride) {
    for (var x = 0; x + window <= width; x += stride) {
      var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0;
      for (var j = 0; j < window; j++) {
        final row = (y + j) * width + x;
        for (var i = 0; i < window; i++) {
          final pa = la[row + i];
          final pb = lb[row + i];
          sa += pa;
          sb += pb;
          saa += pa * pa;
          sbb += pb * pb;
          sab += pa * pb;
        }
      }
      final ma = sa / n;
      final mb = sb / n;
      final va = saa / n - ma * ma;
      final vb = sbb / n - mb * mb;
      final cov = sab / n - ma * mb;
      sum +=
          ((2 * ma * mb + c1) * (2 * cov + c2)) /
          ((ma * ma + mb * mb + c1) * (va + vb + c2));
      count++;
    }
  }
  return count == 0 ? 1.0 : sum / count;
}

/// Mean absolute difference of the colour channels, in 0..255.
double meanAbsoluteDifference(
  Uint8List a,
  Uint8List b,
  int width,
  int height, {
  int? rowBytesA,
  int? rowBytesB,
}) {
  final ra = rowBytesA ?? width * 4;
  final rb = rowBytesB ?? width * 4;
  var sum = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = y * ra + x * 4;
      final j = y * rb + x * 4;
      for (var c = 0; c < 3; c++) {
        sum += (a[i + c] - b[j + c]).abs();
      }
    }
  }
  return width * height == 0 ? 0 : sum / (width * height * 3);
}

Float64List _luma(Uint8List p, int w, int h, int rowBytes, bool bgra) {
  final out = Float64List(w * h);
  final r = bgra ? 2 : 0;
  final b = bgra ? 0 : 2;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * rowBytes + x * 4;
      out[y * w + x] = 0.299 * p[i + r] + 0.587 * p[i + 1] + 0.114 * p[i + b];
    }
  }
  return out;
}

double _flat(Uint8List a, Uint8List b) {
  if (a.length != b.length) return 0;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return 0;
  }
  return 1;
}
