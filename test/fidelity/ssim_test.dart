import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/fidelity/ssim.dart';

Uint8List _stripes(int w, int h, int period) => Uint8List.fromList([
  for (var y = 0; y < h; y++)
    for (var x = 0; x < w; x++) ((x ~/ period) % 2 == 0 ? 0 : 255),
]);

void main() {
  test('identical images score 1, different images score lower', () {
    final a = GrayImage(64, 64, _stripes(64, 64, 4));
    final b = GrayImage(64, 64, _stripes(64, 64, 5));
    expect(compareImages(a, a).ssim, closeTo(1, 1e-9));
    expect(compareImages(a, a).meanAbsDiff, 0);
    expect(compareImages(a, b).ssim, lessThan(0.9));
  });

  test('blank paper does not count towards the score', () {
    final blank = GrayImage(
      64,
      64,
      Uint8List(64 * 64)..fillRange(0, 4096, 255),
    );
    final inked = GrayImage(64, 64, _stripes(64, 64, 4));
    expect(compareImages(blank, blank).ssim, 1);
    expect(compareImages(blank, inked).ssim, lessThan(0.2));
  });

  test('the reference is scaled to the render width and crops to the top', () {
    final big = GrayImage(128, 256, _stripes(128, 256, 8));
    final small = GrayImage(64, 64, _stripes(64, 64, 4));
    final s = compareImages(small, big);
    expect(s.comparedRows, 64);
    expect(s.ssim, greaterThan(0.9));
  });
}
