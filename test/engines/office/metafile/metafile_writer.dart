// Test-only builders for WMF and EMF byte streams, record by record, so
// tests can describe drawings in code. Layouts follow [MS-WMF] and [MS-EMF].

import 'dart:convert';
import 'dart:typed_data';

/// `0x00BBGGRR` from components.
int rgb(int r, int g, int b) => r | (g << 8) | (b << 16);

List<int> _u16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
List<int> _i16(int v) => _u16(v & 0xFFFF);
List<int> _u32(int v) => [
  v & 0xFF,
  (v >> 8) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 24) & 0xFF,
];
List<int> _f32(double v) =>
    (ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List();

/// A bottom-up 24-bit DIB (header + bits) from top-down rows of
/// `(r, g, b)` pixels.
Uint8List dib24(List<List<(int, int, int)>> rows) {
  final h = rows.length, w = rows.first.length;
  final stride = ((w * 24 + 31) >> 5) << 2;
  final out = BytesBuilder()
    ..add(_u32(40))
    ..add(_u32(w))
    ..add(_u32(h))
    ..add(_u16(1))
    ..add(_u16(24))
    ..add(_u32(0))
    ..add(_u32(stride * h))
    ..add(_u32(2835))
    ..add(_u32(2835))
    ..add(_u32(0))
    ..add(_u32(0));
  for (var y = h - 1; y >= 0; y--) {
    final row = <int>[];
    for (final (r, g, b) in rows[y]) {
      row.addAll([b, g, r]);
    }
    while (row.length < stride) {
      row.add(0);
    }
    out.add(row);
  }
  return out.takeBytes();
}

/// A bottom-up 1-bit DIB from top-down rows of 0/1 values with a two-entry
/// colour table.
Uint8List dib1(
  List<List<int>> rows, {
  (int, int, int) zero = (0, 0, 0),
  (int, int, int) one = (255, 255, 255),
}) {
  final h = rows.length, w = rows.first.length;
  final stride = ((w + 31) >> 5) << 2;
  final out = BytesBuilder()
    ..add(_u32(40))
    ..add(_u32(w))
    ..add(_u32(h))
    ..add(_u16(1))
    ..add(_u16(1))
    ..add(_u32(0))
    ..add(_u32(stride * h))
    ..add(_u32(0))
    ..add(_u32(0))
    ..add(_u32(2))
    ..add(_u32(0))
    ..add([zero.$3, zero.$2, zero.$1, 0, one.$3, one.$2, one.$1, 0]);
  for (var y = h - 1; y >= 0; y--) {
    final row = Uint8List(stride);
    for (var x = 0; x < w; x++) {
      if (rows[y][x] != 0) row[x >> 3] |= 0x80 >> (x & 7);
    }
    out.add(row);
  }
  return out.takeBytes();
}

/// Builds a WMF.
class WmfWriter {
  WmfWriter({this.placeable, this.objects = 16});

  /// `(left, top, right, bottom, unitsPerInch)` of a placeable header.
  final (int, int, int, int, int)? placeable;
  final int objects;
  final List<List<int>> _records = [];

  /// Adds a record: [fn] with 16-bit [params] and trailing [bytes] (padded
  /// to an even length).
  void record(
    int fn, [
    List<int> params = const [],
    List<int> bytes = const [],
  ]) {
    final body = <int>[for (final p in params) ..._i16(p), ...bytes];
    if (body.length.isOdd) body.add(0);
    _records.add([..._u32(3 + body.length ~/ 2), ..._u16(fn), ...body]);
  }

  /// Two 16-bit words of a 32-bit value (low first).
  static List<int> dword(int v) => [v & 0xFFFF, (v >> 16) & 0xFFFF];

  void setWindowOrg(int x, int y) => record(0x020B, [y, x]);
  void setWindowExt(int x, int y) => record(0x020C, [y, x]);
  void setViewportOrg(int x, int y) => record(0x020D, [y, x]);
  void setViewportExt(int x, int y) => record(0x020E, [y, x]);
  void setMapMode(int m) => record(0x0103, [m]);
  void setBkMode(int m) => record(0x0102, [m]);
  void setBkColor(int c) => record(0x0201, dword(c));
  void setTextColor(int c) => record(0x0209, dword(c));
  void setTextAlign(int a) => record(0x012E, [a]);
  void setPolyFillMode(int m) => record(0x0106, [m]);
  void setRop2(int m) => record(0x0104, [m]);
  void saveDc() => record(0x001E);
  void restoreDc(int n) => record(0x0127, [n]);
  void createPen(int style, int width, int color) =>
      record(0x02FA, [style, width, 0, ...dword(color)]);
  void createBrush(int style, int color, [int hatch = 0]) =>
      record(0x02FC, [style, ...dword(color), hatch]);
  void createFont(
    int height, {
    int weight = 400,
    int escapement = 0,
    int charSet = 0,
    String face = 'Arial',
  }) => record(
    0x02FB,
    [height, 0, escapement, escapement, weight],
    [0, 0, 0, charSet, 0, 0, 0, 0, ...latin1.encode(face), 0],
  );
  void createRegion(int l, int t, int r, int b) => record(0x06FF, [
    0, 6, 0, 0, // nextInChain, objectType, objectCount (i32)
    0, 1, 0, // regionSize, scanCount, maxScan
    l, t, r, b,
    2, t, b, l, r, 2, // one scan
  ]);
  void dibCreatePatternBrush(Uint8List dib) => record(0x0142, [5, 0], dib);
  void selectObject(int i) => record(0x012D, [i]);
  void deleteObject(int i) => record(0x01F0, [i]);
  void selectClipRegion(int i) => record(0x012C, [i]);
  void moveTo(int x, int y) => record(0x0214, [y, x]);
  void lineTo(int x, int y) => record(0x0213, [y, x]);
  void rectangle(int l, int t, int r, int b) => record(0x041B, [b, r, t, l]);
  void ellipse(int l, int t, int r, int b) => record(0x0418, [b, r, t, l]);
  void roundRect(int l, int t, int r, int b, int w, int h) =>
      record(0x061C, [h, w, b, r, t, l]);
  void polygon(List<(int, int)> pts) => record(0x0324, [
    pts.length,
    for (final (x, y) in pts) ...[x, y],
  ]);
  void polyline(List<(int, int)> pts) => record(0x0325, [
    pts.length,
    for (final (x, y) in pts) ...[x, y],
  ]);
  void polyPolygon(List<List<(int, int)>> polys) => record(0x0538, [
    polys.length,
    for (final p in polys) p.length,
    for (final p in polys)
      for (final (x, y) in p) ...[x, y],
  ]);
  void arcLike(
    int fn,
    int l,
    int t,
    int r,
    int b,
    int x1,
    int y1,
    int x2,
    int y2,
  ) => record(fn, [y2, x2, y1, x1, b, r, t, l]);
  void textOut(int x, int y, String text) {
    final bytes = latin1.encode(text);
    record(
      0x0521,
      [bytes.length],
      [...bytes, if (bytes.length.isOdd) 0, ..._i16(y), ..._i16(x)],
    );
  }

  void extTextOut(
    int x,
    int y,
    String text, {
    int options = 0,
    (int, int, int, int)? rect,
    List<int>? dx,
  }) {
    final bytes = latin1.encode(text);
    record(
      0x0A32,
      [y, x, bytes.length, options],
      [
        if (rect != null) ...[
          ..._i16(rect.$1),
          ..._i16(rect.$2),
          ..._i16(rect.$3),
          ..._i16(rect.$4),
        ],
        ...bytes,
        if (bytes.length.isOdd) 0,
        if (dx != null)
          for (final d in dx) ..._i16(d),
      ],
    );
  }

  void setPixel(int x, int y, int color) =>
      record(0x041F, [...dword(color), y, x]);
  void patBlt(int rop, int x, int y, int w, int h) =>
      record(0x061D, [...dword(rop), h, w, y, x]);
  void intersectClipRect(int l, int t, int r, int b) =>
      record(0x0416, [b, r, t, l]);
  void excludeClipRect(int l, int t, int r, int b) =>
      record(0x0415, [b, r, t, l]);
  void stretchDib(
    int rop,
    (int, int, int, int) dst,
    (int, int, int, int) src,
    Uint8List dib,
  ) => record(0x0F43, [
    ...dword(rop),
    0, // DIB_RGB_COLORS
    src.$4, src.$3, src.$2, src.$1,
    dst.$4, dst.$3, dst.$2, dst.$1,
  ], dib);
  void dibStretchBlt(
    int rop,
    (int, int, int, int) dst,
    (int, int, int, int) src,
    Uint8List dib,
  ) => record(0x0B41, [
    ...dword(rop),
    src.$4,
    src.$3,
    src.$2,
    src.$1,
    dst.$4,
    dst.$3,
    dst.$2,
    dst.$1,
  ], dib);

  Uint8List build({bool eof = true}) {
    final body = BytesBuilder();
    for (final r in _records) {
      body.add(r);
    }
    if (eof) body.add([..._u32(3), ..._u16(0)]);
    final records = body.takeBytes();
    var maxRecord = 3;
    for (final r in _records) {
      final words = r.length ~/ 2;
      if (words > maxRecord) maxRecord = words;
    }
    final out = BytesBuilder();
    final p = placeable;
    if (p != null) {
      final head = <int>[
        ..._u32(0x9AC6CDD7),
        ..._u16(0),
        ..._i16(p.$1),
        ..._i16(p.$2),
        ..._i16(p.$3),
        ..._i16(p.$4),
        ..._u16(p.$5),
        ..._u32(0),
      ];
      var sum = 0;
      for (var i = 0; i < head.length; i += 2) {
        sum ^= head[i] | (head[i + 1] << 8);
      }
      out
        ..add(head)
        ..add(_u16(sum));
    }
    out
      ..add(_u16(1))
      ..add(_u16(9))
      ..add(_u16(0x0300))
      ..add(_u32((18 + records.length) ~/ 2))
      ..add(_u16(objects))
      ..add(_u32(maxRecord))
      ..add(_u16(0))
      ..add(records);
    return out.takeBytes();
  }
}

/// Builds an EMF. The reference device is 1000 x 1000 px over 254 x 254 mm
/// (100 dpi); [bounds] is in device pixels (inclusive) and the frame
/// defaults to it, so a default picture maps device pixels 0..100 onto the
/// output.
class EmfWriter {
  EmfWriter({
    this.bounds = (0, 0, 99, 99),
    this.frame,
    this.handles = 16,
    this.description,
  });

  final (int, int, int, int) bounds;

  /// `rclFrame` in 0.01 mm; defaults to [bounds] converted.
  final (int, int, int, int)? frame;
  final int handles;

  /// A header description string (UTF-16).
  final String? description;
  final List<List<int>> _records = [];

  /// Stock object [n] as an `ihObject`.
  static int stock(int n) => 0x80000000 | n;

  /// Adds a record with [body] (padded to a multiple of 4).
  void record(int type, List<int> body) {
    final b = [...body];
    while (b.length % 4 != 0) {
      b.add(0);
    }
    _records.add([..._u32(type), ..._u32(8 + b.length), ...b]);
  }

  static List<int> ints(List<int> v) => [for (final x in v) ..._u32(x)];

  void setMapMode(int m) => record(17, ints([m]));
  void setBkMode(int m) => record(18, ints([m]));
  void setPolyFillMode(int m) => record(19, ints([m]));
  void setRop2(int m) => record(20, ints([m]));
  void setTextAlign(int a) => record(22, ints([a]));
  void setTextColor(int c) => record(24, ints([c]));
  void setBkColor(int c) => record(25, ints([c]));
  void setWindowExt(int x, int y) => record(9, ints([x, y]));
  void setWindowOrg(int x, int y) => record(10, ints([x, y]));
  void setViewportExt(int x, int y) => record(11, ints([x, y]));
  void setViewportOrg(int x, int y) => record(12, ints([x, y]));
  void saveDc() => record(33, const []);
  void restoreDc(int n) => record(34, ints([n]));
  void setWorldTransform(
    double m11,
    double m12,
    double m21,
    double m22,
    double dx,
    double dy,
  ) => record(35, [
    ..._f32(m11),
    ..._f32(m12),
    ..._f32(m21),
    ..._f32(m22),
    ..._f32(dx),
    ..._f32(dy),
  ]);
  void modifyWorldTransform(List<double> m, int mode) =>
      record(36, [for (final v in m) ..._f32(v), ..._u32(mode)]);
  void selectObject(int ih) => record(37, ints([ih]));
  void deleteObject(int ih) => record(40, ints([ih]));
  void createPen(int ih, int style, int width, int color) =>
      record(38, ints([ih, style, width, 0, color]));
  void extCreatePen(
    int ih,
    int style,
    int width,
    int color, {
    List<int> entries = const [],
  }) => record(
    95,
    ints([
      ih, 0, 0, 0, 0, // offBmi, cbBmi, offBits, cbBits
      style, width, 0, color, 0, entries.length, ...entries,
    ]),
  );
  void createBrush(int ih, int style, int color, [int hatch = 0]) =>
      record(39, ints([ih, style, color, hatch]));
  void createDibPatternBrush(int ih, Uint8List dib, {bool mono = false}) {
    final info = parseInfoSize(dib);
    record(mono ? 93 : 94, [
      ...ints([ih, 0, 32, info, 32 + info, dib.length - info]),
      ...dib,
    ]);
  }

  /// Header plus colour table size of a [dib] built by [dib24] / [dib1].
  static int parseInfoSize(Uint8List dib) {
    final bd = ByteData.sublistView(dib);
    final bpp = bd.getUint16(14, Endian.little);
    final used = bd.getUint32(32, Endian.little);
    final colors = bpp <= 8 ? (used == 0 ? 1 << bpp : used) : 0;
    return 40 + colors * 4;
  }

  void createFont(
    int ih,
    int height, {
    int weight = 400,
    int escapement = 0,
    bool italic = false,
    String face = 'Arial',
  }) {
    final name = <int>[];
    for (final c in face.codeUnits.take(31)) {
      name.addAll(_u16(c));
    }
    while (name.length < 64) {
      name.add(0);
    }
    record(82, [
      ...ints([ih, height, 0, escapement, escapement, weight]),
      italic ? 1 : 0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      ...name,
    ]);
  }

  void rectangle(int l, int t, int r, int b) => record(43, ints([l, t, r, b]));
  void ellipse(int l, int t, int r, int b) => record(42, ints([l, t, r, b]));
  void roundRect(int l, int t, int r, int b, int w, int h) =>
      record(44, ints([l, t, r, b, w, h]));
  void arcLike(
    int type,
    int l,
    int t,
    int r,
    int b,
    int x1,
    int y1,
    int x2,
    int y2,
  ) => record(type, ints([l, t, r, b, x1, y1, x2, y2]));
  void moveTo(int x, int y) => record(27, ints([x, y]));
  void lineTo(int x, int y) => record(54, ints([x, y]));
  void poly(int type, List<(int, int)> pts) => record(type, [
    ...ints([0, 0, 0, 0, pts.length]),
    for (final (x, y) in pts) ...ints([x, y]),
  ]);
  void poly16(int type, List<(int, int)> pts) => record(type, [
    ...ints([0, 0, 0, 0, pts.length]),
    for (final (x, y) in pts) ...[..._i16(x), ..._i16(y)],
  ]);
  void polyPolygon16(List<List<(int, int)>> polys) => record(91, [
    ...ints([0, 0, 0, 0, polys.length]),
    ..._u32(polys.fold(0, (a, p) => a + p.length)),
    for (final p in polys) ..._u32(p.length),
    for (final p in polys)
      for (final (x, y) in p) ...[..._i16(x), ..._i16(y)],
  ]);
  void beginPath() => record(59, const []);
  void endPath() => record(60, const []);
  void closeFigure() => record(61, const []);
  void fillPath() => record(62, ints([0, 0, 0, 0]));
  void strokePath() => record(64, ints([0, 0, 0, 0]));
  void selectClipPath(int mode) => record(67, ints([mode]));
  void intersectClipRect(int l, int t, int r, int b) =>
      record(30, ints([l, t, r, b]));
  void excludeClipRect(int l, int t, int r, int b) =>
      record(29, ints([l, t, r, b]));
  void extSelectClipRgn(int mode, List<(int, int, int, int)>? rects) {
    if (rects == null) {
      record(75, ints([0, mode]));
      return;
    }
    final data = ints([32, 1, rects.length, rects.length * 16, 0, 0, 0, 0]);
    for (final (l, t, r, b) in rects) {
      data.addAll(ints([l, t, r, b]));
    }
    record(75, [
      ...ints([data.length, mode]),
      ...data,
    ]);
  }

  void setPixel(int x, int y, int color) => record(15, ints([x, y, color]));

  /// `EMR_STRETCHDIBITS` of a packed [dib] (from [dib24] / [dib1]).
  void stretchDibits(
    (int, int, int, int) dst,
    (int, int, int, int) src,
    Uint8List dib, {
    int rop = 0x00CC0020,
  }) {
    final info = parseInfoSize(dib);
    record(81, [
      ...ints([0, 0, 0, 0]),
      ...ints([dst.$1, dst.$2, src.$1, src.$2, src.$3, src.$4]),
      ...ints([80, info, 80 + info, dib.length - info, 0, rop, dst.$3, dst.$4]),
      ...dib,
    ]);
  }

  /// `EMR_BITBLT` of [dib] (or a pattern blit without one).
  void bitBlt((int, int, int, int) dst, int rop, [Uint8List? dib]) {
    final info = dib == null ? 0 : parseInfoSize(dib);
    record(76, [
      ...ints([0, 0, 0, 0]),
      ...ints([dst.$1, dst.$2, dst.$3, dst.$4, rop, 0, 0]),
      ..._f32(1),
      ..._f32(0),
      ..._f32(0),
      ..._f32(1),
      ..._f32(0),
      ..._f32(0),
      ...ints([0, 0]),
      ...ints(
        dib == null ? [0, 0, 0, 0] : [100, info, 100 + info, dib.length - info],
      ),
      ...?dib,
    ]);
  }

  void extTextOutW(
    int x,
    int y,
    String text, {
    int options = 0,
    (int, int, int, int) rect = (0, 0, -1, -1),
    List<int>? dx,
  }) {
    const offString = 76;
    final str = <int>[for (final c in text.codeUnits) ..._u16(c)];
    while (str.length % 4 != 0) {
      str.add(0);
    }
    final offDx = dx == null ? 0 : offString + str.length;
    record(84, [
      ...ints([0, 0, 0, 0, 1]),
      ..._f32(0),
      ..._f32(0),
      ...ints([x, y, text.length, offString, options]),
      ...ints([rect.$1, rect.$2, rect.$3, rect.$4, offDx]),
      ...str,
      if (dx != null) ...ints(dx),
    ]);
  }

  /// `EMR_GRADIENTFILL`: vertices `(x, y, r, g, b)` (8-bit colours), then
  /// index pairs (rectangles) or triples (triangles).
  void gradientFill(
    int mode,
    List<(int, int, int, int, int)> vertices,
    List<int> indices,
  ) {
    final per = mode == 2 ? 3 : 2;
    record(118, [
      ...ints([0, 0, 0, 0, vertices.length, indices.length ~/ per, mode]),
      for (final (x, y, r, g, b) in vertices) ...[
        ..._u32(x),
        ..._u32(y),
        ..._u16(r << 8),
        ..._u16(g << 8),
        ..._u16(b << 8),
        ..._u16(0),
      ],
      ...ints(indices),
    ]);
  }

  void comment(List<int> data) => record(70, [..._u32(data.length), ...data]);

  Uint8List build({bool eof = true}) {
    final records = BytesBuilder();
    for (final r in _records) {
      records.add(r);
    }
    if (eof) records.add(ints([14, 20, 0, 16, 20]));
    final body = records.takeBytes();
    final desc = description;
    final descBytes = <int>[
      if (desc != null)
        for (final c in '$desc\u0000'.codeUnits) ..._u16(c),
    ];
    while (descBytes.length % 4 != 0) {
      descBytes.add(0);
    }
    final headerSize = 88 + descBytes.length;
    final f =
        frame ??
        (
          bounds.$1 * 254 ~/ 10,
          bounds.$2 * 254 ~/ 10,
          (bounds.$3 + 1) * 254 ~/ 10,
          (bounds.$4 + 1) * 254 ~/ 10,
        );
    final header = <int>[
      ...ints([1, headerSize]),
      ...ints([bounds.$1, bounds.$2, bounds.$3, bounds.$4]),
      ...ints([f.$1, f.$2, f.$3, f.$4]),
      ...ints([0x464D4520, 0x10000, headerSize + body.length]),
      ...ints([_records.length + (eof ? 2 : 1)]),
      ..._u16(handles),
      ..._u16(0),
      ...ints([desc == null ? 0 : desc.length + 1, desc == null ? 0 : 88, 0]),
      ...ints([1000, 1000, 254, 254]),
      ...descBytes,
    ];
    return Uint8List.fromList([...header, ...body]);
  }
}
