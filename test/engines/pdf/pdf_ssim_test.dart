// The SSIM helper of the PDF device tests (example_app/integration_test).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../../example_app/integration_test/pdf_ssim.dart';

Uint8List _image(int w, int h, int Function(int x, int y) gray) {
  final p = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = gray(x, y);
      final i = (y * w + x) * 4;
      p[i] = v;
      p[i + 1] = v;
      p[i + 2] = v;
      p[i + 3] = 255;
    }
  }
  return p;
}

/// Black stripes on white: a stand-in for text.
int _stripes(int x, int y) => (x ~/ 3 + y ~/ 5).isEven ? 255 : 20;

void main() {
  const w = 96, h = 64;

  test('identical images score 1, also all white', () {
    final a = _image(w, h, _stripes);
    expect(ssim(a, Uint8List.fromList(a), w, h), closeTo(1, 1e-12));
    final white = _image(w, h, (x, y) => 255);
    expect(ssim(white, Uint8List.fromList(white), w, h), closeTo(1, 1e-12));
  });

  test('unrelated or inverted images score low', () {
    final a = _image(w, h, _stripes);
    final inverted = _image(w, h, (x, y) => 255 - _stripes(x, y));
    expect(ssim(a, inverted, w, h), lessThan(0.2));
    final white = _image(w, h, (x, y) => 255);
    expect(ssim(a, white, w, h), lessThan(0.5));
  });

  test('a shifted copy scores below 0.99, light noise stays above', () {
    final a = _image(w, h, _stripes);
    final shifted = _image(w, h, (x, y) => _stripes(x + 2, y));
    expect(ssim(a, shifted, w, h), lessThan(0.99));

    final rnd = math.Random(7);
    final noisy = _image(
      w,
      h,
      (x, y) => (_stripes(x, y) + rnd.nextInt(3) - 1).clamp(0, 255),
    );
    expect(ssim(a, noisy, w, h), greaterThan(0.99));
  });

  test('row padding and BGRA order are handled', () {
    final a = _image(w, h, _stripes);
    // The same image with 16 padding bytes per row.
    final padded = Uint8List((w * 4 + 16) * h);
    for (var y = 0; y < h; y++) {
      padded.setRange(y * (w * 4 + 16), y * (w * 4 + 16) + w * 4, a, y * w * 4);
    }
    expect(ssim(a, padded, w, h, rowBytesB: w * 4 + 16), closeTo(1, 1e-12));
    expect(ssim(a, a, w, h, bgra: true), closeTo(1, 1e-12));
  });

  test('mean absolute difference', () {
    final a = _image(w, h, (x, y) => 100);
    final b = _image(w, h, (x, y) => 110);
    expect(meanAbsoluteDifference(a, b, w, h), closeTo(10, 1e-9));
    expect(meanAbsoluteDifference(a, a, w, h), 0);
  });

  test('tiny images still compare', () {
    final a = _image(4, 4, (x, y) => x * 40);
    expect(ssim(a, a, 4, 4), closeTo(1, 1e-12));
    expect(ssim(a, _image(4, 4, (x, y) => 255), 4, 4), lessThan(0.9));
  });
}
