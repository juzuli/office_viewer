import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/metafile/metafile.dart';
import 'package:office_viewer/src/engines/office/metafile/metafile_renderer.dart';

import 'metafile_writer.dart';

/// Rendered RGBA (premultiplied) pixels.
class _Px {
  _Px(this.w, this.h, this.rgba);

  final int w;
  final int h;
  final Uint8List rgba;

  (int, int, int, int) at(int x, int y) {
    final i = (y * w + x) * 4;
    return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]);
  }

  bool isColor(int x, int y, (int, int, int) c, {int tol = 40}) {
    final (r, g, b, a) = at(x, y);
    return a > 200 &&
        (r - c.$1).abs() <= tol &&
        (g - c.$2).abs() <= tol &&
        (b - c.$3).abs() <= tol;
  }

  bool empty(int x, int y) => at(x, y).$4 < 30;

  /// Pixels with ink (alpha > 128) in row [y].
  int inkInRow(int y) {
    var n = 0;
    for (var x = 0; x < w; x++) {
      if (at(x, y).$4 > 128) n++;
    }
    return n;
  }

  /// Bounding box of ink, or null.
  (int, int, int, int)? inkBox() {
    int? l, t, r, b;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (at(x, y).$4 > 128) {
          l = l == null ? x : math.min(l, x);
          r = r == null ? x : math.max(r, x);
          t ??= y;
          b = y;
        }
      }
    }
    return l == null ? null : (l, t!, r!, b!);
  }
}

Future<_Px> _render(Uint8List bytes, {int width = 100, int? height}) async {
  final mf = readMetafile(bytes);
  expect(mf, isNotNull, reason: 'parses');
  final img = await renderMetafile(mf!, width: width, height: height);
  expect(img, isNotNull, reason: 'renders');
  final data = await img!.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = _Px(img.width, img.height, data!.buffer.asUint8List());
  img.dispose();
  return px;
}

const _red = (255, 0, 0);
const _green = (0, 255, 0);
const _blue = (0, 0, 255);
const _white = (255, 255, 255);

/// An EMF writer with a red solid brush (1) and a null pen selected.
EmfWriter _redFill({(int, int, int, int) bounds = (0, 0, 99, 99)}) =>
    EmfWriter(bounds: bounds)
      ..createBrush(1, 0, rgb(255, 0, 0))
      ..selectObject(1)
      ..selectObject(EmfWriter.stock(8));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  test('filled and stroked rectangle', () async {
    final w = EmfWriter()
      ..createBrush(1, 0, rgb(255, 0, 0))
      ..createPen(2, 0, 10, rgb(0, 0, 255))
      ..selectObject(1)
      ..selectObject(2)
      ..rectangle(20, 20, 80, 80);
    final px = await _render(w.build());
    expect((px.w, px.h), (100, 100));
    expect(px.isColor(50, 50, _red), isTrue);
    expect(px.isColor(20, 50, _blue), isTrue);
    expect(px.isColor(50, 17, _blue), isTrue);
    expect(px.empty(5, 5), isTrue);
    expect(px.empty(95, 95), isTrue);
  });

  test('ellipse', () async {
    final w = _redFill()..ellipse(0, 0, 100, 100);
    final px = await _render(w.build());
    expect(px.isColor(50, 50, _red), isTrue);
    expect(px.isColor(50, 3, _red), isTrue);
    expect(px.empty(4, 4), isTrue);
    expect(px.empty(96, 96), isTrue);
  });

  test(
    'polygon fill modes: alternate leaves a star hollow, winding not',
    () async {
      final star = [
        for (var i = 0; i < 5; i++)
          (
            (50 + 45 * math.cos(-math.pi / 2 + i * 4 * math.pi / 5)).round(),
            (50 + 45 * math.sin(-math.pi / 2 + i * 4 * math.pi / 5)).round(),
          ),
      ];
      final alternate =
          (_redFill()
                ..setPolyFillMode(1)
                ..poly16(86, star))
              .build();
      final winding =
          (_redFill()
                ..setPolyFillMode(2)
                ..poly16(86, star))
              .build();
      final a = await _render(alternate);
      final b = await _render(winding);
      expect(a.empty(50, 52), isTrue);
      expect(b.isColor(50, 52, _red), isTrue);
      // A star point is filled in both.
      expect(a.isColor(50, 15, _red), isTrue);
      expect(b.isColor(50, 15, _red), isTrue);
    },
  );

  test('thick pens scale with the transform; width 0 is a hairline', () async {
    final w = EmfWriter()
      ..createPen(1, 0, 9, rgb(0, 0, 0))
      ..selectObject(1)
      ..moveTo(10, 30)
      ..lineTo(90, 30)
      ..createPen(2, 0, 0, rgb(0, 0, 0))
      ..selectObject(2)
      ..moveTo(10, 70)
      ..lineTo(90, 70);
    final px = await _render(w.build(), width: 200);
    // 9 logical units at 2x: 18 px around y = 60.
    expect(px.at(100, 53).$4, greaterThan(200));
    expect(px.at(100, 67).$4, greaterThan(200));
    expect(px.empty(100, 73), isTrue);
    // The hairline covers about one pixel around y = 140.
    final hair = [for (var y = 135; y <= 145; y++) px.at(100, y).$4];
    expect(hair.where((a) => a > 0).length, inInclusiveRange(1, 3));
  });

  test('dashed pens leave gaps', () async {
    final w = EmfWriter()
      ..setBkMode(1)
      ..createPen(1, 1, 0, rgb(0, 0, 0)) // PS_DASH, cosmetic width
      ..selectObject(1)
      ..moveTo(0, 50)
      ..lineTo(100, 50);
    final px = await _render(w.build());
    final row = [for (var x = 0; x < 100; x++) px.at(x, 50).$4 > 0];
    expect(row.where((v) => v).length, inInclusiveRange(50, 90));
    expect(row.where((v) => !v).length, greaterThan(10));
  });

  test('MM_ANISOTROPIC maps the window onto the viewport', () async {
    final w = _redFill()
      ..setMapMode(8)
      ..setWindowExt(1000, 1000)
      ..setViewportExt(100, 50)
      ..rectangle(0, 0, 1000, 1000);
    final px = await _render(w.build());
    expect(px.isColor(50, 25, _red), isTrue);
    expect(px.empty(50, 75), isTrue);
  });

  test('MM_ISOTROPIC keeps units square', () async {
    final w = _redFill()
      ..setMapMode(7)
      ..setWindowExt(100, 100)
      ..setViewportExt(100, 50)
      ..rectangle(0, 0, 100, 100);
    final px = await _render(w.build());
    // 0.5 in both directions: a 50 x 50 square.
    expect(px.isColor(25, 25, _red), isTrue);
    expect(px.empty(75, 25), isTrue);
  });

  test('WMF: the placeable box maps onto the image', () async {
    final w = WmfWriter(placeable: (1000, 1000, 2000, 2000, 1440))
      ..createBrush(0, rgb(255, 0, 0))
      ..selectObject(0)
      ..createPen(5, 0, 0)
      ..selectObject(1)
      ..rectangle(1000, 1000, 1500, 2000);
    final px = await _render(w.build());
    expect(px.isColor(25, 50, _red), isTrue);
    expect(px.empty(75, 50), isTrue);
  });

  test('WMF without a placeable header: SetWindowOrg/Ext, y up', () async {
    final w = WmfWriter()
      ..setWindowOrg(0, 100)
      ..setWindowExt(100, -100)
      ..createBrush(0, rgb(0, 0, 255))
      ..selectObject(0)
      ..createPen(5, 0, 0)
      ..selectObject(1)
      ..rectangle(0, 0, 100, 50); // the lower half, y grows upwards
    final px = await _render(w.build());
    expect(px.isColor(50, 75, _blue), isTrue);
    expect(px.empty(50, 25), isTrue);
  });

  test('WMF: a later window inside the reference viewport scales', () async {
    final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
      ..setWindowExt(200, 200) // twice as many units in the same box
      ..createBrush(0, rgb(0, 255, 0))
      ..selectObject(0)
      ..createPen(5, 0, 0)
      ..selectObject(1)
      ..rectangle(0, 0, 100, 100);
    final px = await _render(w.build());
    expect(px.isColor(25, 25, _green), isTrue);
    expect(px.empty(75, 75), isTrue);
  });

  test('EMF y-flipped page transform keeps text upright', () async {
    final w = EmfWriter(bounds: (0, 0, 199, 99))
      ..setMapMode(8)
      ..setWindowOrg(0, 100)
      ..setWindowExt(200, -100)
      ..setViewportExt(200, 100)
      ..createFont(1, -60, weight: 700)
      ..selectObject(1)
      ..setBkMode(1)
      ..setTextAlign(0) // TA_TOP | TA_LEFT
      ..extTextOutW(10, 90, 'TTT');
    final px = await _render(w.build(), width: 200);
    final box = px.inkBox()!;
    // TA_TOP at logical y 90 is device y 10: the text hangs below it.
    expect(box.$2, inInclusiveRange(10, 30));
    // The crossbar (the fullest row) is near the top of the ink.
    var best = box.$2, bestInk = -1;
    for (var y = box.$2; y <= box.$4; y++) {
      final n = px.inkInRow(y);
      if (n > bestInk) {
        bestInk = n;
        best = y;
      }
    }
    expect(best - box.$2, lessThan((box.$4 - box.$2) ~/ 3));
  });

  test('EMF world transform: rotation and scale', () async {
    final w = _redFill()
      // x' = 100 - y, y' = x: a 90 degree turn.
      ..setWorldTransform(0, 1, -1, 0, 100, 0)
      ..rectangle(0, 0, 50, 20)
      ..modifyWorldTransform([1, 0, 0, 1, 0, 0], 1) // MWT_IDENTITY
      ..setWorldTransform(2, 0, 0, 2, 0, 0)
      ..createBrush(2, 0, rgb(0, 0, 255))
      ..selectObject(2)
      ..ellipse(10, 30, 20, 40);
    final px = await _render(w.build());
    expect(px.isColor(90, 25, _red), isTrue);
    expect(px.empty(25, 10), isTrue);
    expect(px.isColor(30, 70, _blue), isTrue);
    expect(px.empty(30, 55), isTrue);
  });

  test('ModifyWorldTransform multiplies on the left', () async {
    final w = _redFill()
      ..setWorldTransform(1, 0, 0, 1, 50, 0) // translate 50
      ..modifyWorldTransform([0.5, 0, 0, 0.5, 0, 0], 2) // scale first
      ..rectangle(0, 0, 100, 100);
    final px = await _render(w.build());
    // Scaled to 50 then moved right: x 50..100, y 0..50.
    expect(px.isColor(75, 25, _red), isTrue);
    expect(px.empty(25, 25), isTrue);
    expect(px.empty(75, 75), isTrue);
  });

  test('SaveDC / IntersectClipRect / RestoreDC', () async {
    final w = _redFill()
      ..saveDc()
      ..intersectClipRect(0, 0, 50, 100)
      ..rectangle(0, 0, 100, 100)
      ..restoreDc(-1)
      ..createBrush(2, 0, rgb(0, 0, 255))
      ..selectObject(2)
      ..rectangle(0, 80, 100, 100);
    final px = await _render(w.build());
    expect(px.isColor(25, 50, _red), isTrue);
    expect(px.empty(75, 50), isTrue);
    expect(px.isColor(75, 90, _blue), isTrue);
  });

  test('ExcludeClipRect punches a hole', () async {
    final w = _redFill()
      ..excludeClipRect(40, 40, 60, 60)
      ..rectangle(0, 0, 100, 100);
    final px = await _render(w.build());
    expect(px.empty(50, 50), isTrue);
    expect(px.isColor(10, 10, _red), isTrue);
    expect(px.isColor(70, 50, _red), isTrue);
  });

  test('EXTSELECTCLIPRGN sets and resets a device clip', () async {
    final w = _redFill()
      ..extSelectClipRgn(5, [(0, 0, 50, 50)])
      ..rectangle(0, 0, 100, 100)
      ..extSelectClipRgn(5, null)
      ..createBrush(2, 0, rgb(0, 0, 255))
      ..selectObject(2)
      ..rectangle(60, 60, 100, 100);
    final px = await _render(w.build());
    expect(px.isColor(25, 25, _red), isTrue);
    expect(px.empty(75, 25), isTrue);
    expect(px.isColor(80, 80, _blue), isTrue);
  });

  test('path bracket: FillPath', () async {
    final w = _redFill()
      ..beginPath()
      ..moveTo(10, 10)
      ..lineTo(90, 10)
      ..lineTo(50, 90)
      ..closeFigure()
      ..endPath()
      ..fillPath();
    final px = await _render(w.build());
    expect(px.isColor(50, 30, _red), isTrue);
    expect(px.empty(10, 80), isTrue);
  });

  test(
    'path bracket: shapes inside it do not draw; SelectClipPath clips',
    () async {
      final w = _redFill()
        ..beginPath()
        ..ellipse(0, 0, 100, 100)
        ..endPath()
        ..selectClipPath(5)
        ..rectangle(0, 0, 100, 100);
      final px = await _render(w.build());
      expect(px.isColor(50, 50, _red), isTrue);
      expect(px.empty(3, 3), isTrue);
    },
  );

  test(
    'hatched brush: lines about 8 px apart, opaque background fills',
    () async {
      final transparent = EmfWriter()
        ..setBkMode(1)
        ..createBrush(1, 2, rgb(0, 0, 0), 0) // BS_HATCHED, HS_HORIZONTAL
        ..selectObject(1)
        ..selectObject(EmfWriter.stock(8))
        ..rectangle(0, 0, 100, 100);
      final px = await _render(transparent.build());
      var rows = 0;
      for (var y = 0; y < 100; y++) {
        if (px.inkInRow(y) > 50) rows++;
      }
      expect(rows, inInclusiveRange(10, 16));
      expect(px.empty(50, 4) || px.empty(50, 5) || px.empty(50, 3), isTrue);

      final opaque = EmfWriter()
        ..setBkMode(2)
        ..setBkColor(rgb(0, 255, 0))
        ..createBrush(1, 2, rgb(0, 0, 0), 5) // HS_DIAGCROSS
        ..selectObject(1)
        ..selectObject(EmfWriter.stock(8))
        ..rectangle(0, 0, 100, 100);
      final o = await _render(opaque.build());
      var green = 0, dark = 0;
      for (var y = 10; y < 90; y += 3) {
        for (var x = 10; x < 90; x += 3) {
          if (o.isColor(x, y, _green, tol: 60)) green++;
          final (r, g, b, a) = o.at(x, y);
          if (a > 200 && r + g + b < 200) dark++;
        }
      }
      expect(green, greaterThan(dark));
      expect(dark, greaterThan(0));
    },
  );

  test('DIB pattern brush tiles in device pixels', () async {
    final pattern = dib24([
      [(255, 0, 0), (0, 0, 255)],
      [(0, 0, 255), (255, 0, 0)],
    ]);
    final w = EmfWriter()
      ..createDibPatternBrush(1, pattern)
      ..selectObject(1)
      ..selectObject(EmfWriter.stock(8))
      ..rectangle(0, 0, 100, 100);
    final px = await _render(w.build());
    expect(px.isColor(10, 10, _red), isTrue);
    expect(px.isColor(11, 10, _blue), isTrue);
    expect(px.isColor(11, 11, _red), isTrue);
  });

  test('pie, chord and arc follow the arc direction', () async {
    final pie = (_redFill()..arcLike(47, 0, 0, 100, 100, 100, 50, 50, 0))
        .build();
    final p = await _render(pie);
    expect(p.isColor(70, 30, _red), isTrue); // upper right quadrant
    expect(p.empty(30, 70), isTrue);
    expect(p.empty(30, 30), isTrue);

    final cw =
        (_redFill()
              ..record(57, EmfWriter.ints([2])) // AD_CLOCKWISE
              ..arcLike(47, 0, 0, 100, 100, 100, 50, 50, 0))
            .build();
    final c = await _render(cw);
    expect(c.empty(70, 30), isTrue);
    expect(c.isColor(30, 70, _red), isTrue);
    expect(c.isColor(30, 30, _red), isTrue);

    final chord = (_redFill()..arcLike(46, 0, 0, 100, 100, 100, 50, 0, 50))
        .build();
    final ch = await _render(chord);
    expect(ch.isColor(50, 25, _red), isTrue);
    expect(ch.empty(50, 75), isTrue);

    final arc =
        (EmfWriter()
              ..createPen(1, 0, 6, rgb(0, 0, 255))
              ..selectObject(1)
              ..arcLike(45, 0, 0, 100, 100, 100, 50, 0, 50))
            .build();
    final a = await _render(arc);
    expect(a.isColor(50, 1, _blue), isTrue); // the top of the circle
    expect(a.empty(50, 50), isTrue); // not filled
    expect(a.empty(50, 98), isTrue); // the lower half is not drawn
  });

  test('StretchDIBits scales a tiny 24-bit DIB up (nearest)', () async {
    final dib = dib24([
      [(255, 0, 0), (0, 255, 0)],
      [(0, 0, 255), (255, 255, 255)],
    ]);
    final w = EmfWriter()..stretchDibits((0, 0, 100, 100), (0, 0, 2, 2), dib);
    final px = await _render(w.build());
    expect(px.isColor(25, 25, _red, tol: 5), isTrue);
    expect(px.isColor(75, 25, _green, tol: 5), isTrue);
    expect(px.isColor(25, 75, _blue, tol: 5), isTrue);
    expect(px.isColor(75, 75, _white, tol: 5), isTrue);
    // Nearest neighbour: hard edges.
    expect(px.isColor(48, 25, _red, tol: 5), isTrue);
  });

  test('WMF StretchDIB and DIBStretchBlt draw their bitmaps', () async {
    final dib = dib24([
      [(255, 0, 0), (0, 255, 0)],
    ]);
    final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
      ..stretchDib(0x00CC0020, (0, 0, 100, 50), (0, 0, 2, 1), dib)
      ..dibStretchBlt(0x00CC0020, (0, 50, 100, 50), (0, 0, 2, 1), dib);
    final px = await _render(w.build());
    expect(px.isColor(25, 25, _red, tol: 5), isTrue);
    expect(px.isColor(75, 25, _green, tol: 5), isTrue);
    expect(px.isColor(25, 75, _red, tol: 5), isTrue);
    expect(px.isColor(75, 75, _green, tol: 5), isTrue);
  });

  test('SRCAND mask + SRCPAINT picture is drawn with transparency', () async {
    // 20 x 20: the mask is white (transparent) on the left half, black on
    // the right; the picture is black on the left, red on the right.
    final mask = dib24([
      for (var y = 0; y < 20; y++)
        [for (var x = 0; x < 20; x++) x < 10 ? (255, 255, 255) : (0, 0, 0)],
    ]);
    final picture = dib24([
      for (var y = 0; y < 20; y++)
        [for (var x = 0; x < 20; x++) x < 10 ? (0, 0, 0) : (255, 0, 0)],
    ]);
    final w = EmfWriter(bounds: (0, 0, 19, 19))
      ..createBrush(1, 0, rgb(0, 0, 255))
      ..selectObject(1)
      ..selectObject(EmfWriter.stock(8))
      ..rectangle(0, 0, 20, 20)
      ..bitBlt((0, 0, 20, 20), 0x008800C6, mask) // SRCAND
      ..bitBlt((0, 0, 20, 20), 0x00EE0086, picture); // SRCPAINT
    final px = await _render(w.build());
    expect(px.isColor(25, 50, _blue, tol: 10), isTrue);
    expect(px.isColor(75, 50, _red, tol: 10), isTrue);
  });

  test('PatBlt-style blits use the brush or a fixed colour', () async {
    final w = _redFill()
      ..bitBlt((0, 0, 50, 100), 0x00F00021) // PATCOPY
      ..bitBlt((50, 0, 50, 50), 0x00000042) // BLACKNESS
      ..bitBlt((50, 50, 50, 50), 0x00550009); // DSTINVERT: skipped
    final px = await _render(w.build());
    expect(px.isColor(25, 50, _red), isTrue);
    expect(px.isColor(75, 25, (0, 0, 0)), isTrue);
    expect(px.empty(75, 75), isTrue);
  });

  test('text: TA_BASELINE | TA_CENTER, text colour, where expected', () async {
    final w = EmfWriter(bounds: (0, 0, 199, 99))
      ..createFont(1, -40)
      ..selectObject(1)
      ..setTextColor(rgb(255, 0, 0))
      ..setBkMode(1)
      ..setTextAlign(0x18 | 6)
      ..extTextOutW(100, 60, 'HH');
    final px = await _render(w.build(), width: 200);
    final (l, t, r, b) = px.inkBox()!;
    expect(((l + r) / 2 - 100).abs(), lessThan(6));
    expect(b, inInclusiveRange(56, 62)); // sits on the baseline
    expect(t, inInclusiveRange(25, 40)); // about a cap height above
    var red = 0;
    for (var y = t; y <= b; y++) {
      for (var x = l; x <= r; x++) {
        if (px.isColor(x, y, _red, tol: 30)) red++;
      }
    }
    expect(red, greaterThan(50));
  });

  test('text with advances is stretched to their sum', () async {
    Future<int> width(List<int>? dx) async {
      final w = EmfWriter(bounds: (0, 0, 199, 99))
        ..createFont(1, -20)
        ..selectObject(1)
        ..setBkMode(1)
        ..extTextOutW(10, 20, 'IIII', dx: dx);
      final box = (await _render(w.build(), width: 200)).inkBox()!;
      return box.$3 - box.$1;
    }

    final natural = await width(null);
    final wide = await width([30, 30, 30, 30]);
    expect(wide, greaterThan(natural));
  });

  test('ETO_OPAQUE fills the rectangle; WMF text decodes CP1252', () async {
    final w = WmfWriter(placeable: (0, 0, 100, 100, 1440))
      ..setBkColor(rgb(0, 255, 0))
      ..createFont(-20)
      ..selectObject(0)
      ..extTextOut(10, 10, '\u0080', options: 2, rect: (0, 0, 100, 50));
    final px = await _render(w.build());
    expect(px.isColor(90, 40, _green), isTrue);
    expect(px.empty(50, 80), isTrue);
  });

  test('R2_NOP draws nothing', () async {
    final w = _redFill()
      ..setRop2(11)
      ..rectangle(0, 0, 100, 100);
    final px = await _render(w.build());
    expect(px.inkBox(), isNull);
  });

  test('gradient fill: rectangles and triangles', () async {
    final rect = EmfWriter()
      ..gradientFill(0, [(0, 0, 255, 0, 0), (100, 100, 0, 0, 255)], [0, 1]);
    final r = await _render(rect.build());
    final (lr, _, lb, _) = r.at(3, 50);
    final (rr, _, rb, _) = r.at(96, 50);
    expect(lr, greaterThan(200));
    expect(lb, lessThan(50));
    expect(rb, greaterThan(200));
    expect(rr, lessThan(50));

    final tri = EmfWriter()
      ..gradientFill(
        2,
        [(0, 0, 255, 0, 0), (100, 0, 0, 255, 0), (0, 100, 0, 0, 255)],
        [0, 1, 2],
      );
    final t = await _render(tri.build());
    expect(t.at(3, 2).$1, greaterThan(200));
    expect(t.at(94, 2).$2, greaterThan(180));
    expect(t.at(2, 94).$3, greaterThan(180));
    expect(t.empty(90, 90), isTrue);
  });

  test('stock objects: NULL_PEN, WHITE_BRUSH, BLACK_PEN', () async {
    final w = EmfWriter()
      ..selectObject(EmfWriter.stock(4)) // BLACK_BRUSH
      ..selectObject(EmfWriter.stock(8)) // NULL_PEN
      ..rectangle(0, 0, 50, 50)
      ..selectObject(EmfWriter.stock(5)) // NULL_BRUSH
      ..selectObject(EmfWriter.stock(7)) // BLACK_PEN
      ..rectangle(60, 60, 90, 90);
    final px = await _render(w.build());
    expect(px.isColor(25, 25, (0, 0, 0)), isTrue);
    expect(px.empty(75, 75), isTrue); // hollow
    expect(px.at(60, 75).$4, greaterThan(50)); // the outline
  });
}
