import 'dart:math' as math;
import 'dart:typed_data';

import 'metafile.dart';

// Device-independent bitmaps ([MS-WMF] 2.2.2.9 DeviceIndependentBitmap,
// 2.2.2.3 BitmapInfoHeader, 2.2.2.2 BitmapCoreHeader): header parsing, the
// split of a packed DIB, palette substitution and a pure-Dart decoder to
// premultiplied RGBA that downsamples while it reads, so a huge embedded
// bitmap never needs its full size in memory.

/// Compression values of a `BITMAPINFOHEADER`.
abstract final class BiCompression {
  static const int rgb = 0;
  static const int rle8 = 1;
  static const int rle4 = 2;
  static const int bitfields = 3;
  static const int jpeg = 4;
  static const int png = 5;
  static const int alphaBitfields = 6;
}

/// The parsed header of a DIB.
class DibInfo {
  const DibInfo({
    required this.headerSize,
    required this.width,
    required this.height,
    required this.topDown,
    required this.bitCount,
    required this.compression,
    required this.colors,
    required this.tableBytes,
    required this.core,
  });

  final int headerSize;
  final int width;

  /// Absolute height; [topDown] says whether the rows are stored top first.
  final int height;
  final bool topDown;
  final int bitCount;
  final int compression;

  /// Colour table entries.
  final int colors;

  /// Bytes after the header that belong to the info block (colour table, or
  /// the three/four `BI_BITFIELDS` masks).
  final int tableBytes;

  /// A `BITMAPCOREHEADER` (3-byte colour entries, 16-bit sizes).
  final bool core;

  int get infoBytes => headerSize + tableBytes;

  /// Bytes per stored row (rows are padded to 32 bits).
  int get stride => ((width * bitCount + 31) >> 5) << 2;

  bool get isEmbeddedImage =>
      compression == BiCompression.jpeg || compression == BiCompression.png;
}

/// Parses the header at the start of [info]. [palIndices] means the colour
/// table holds 16-bit palette indexes (`DIB_PAL_COLORS`).
DibInfo? parseDibInfo(Uint8List info, {bool palIndices = false}) {
  if (info.length < 12) return null;
  final d = ByteData.sublistView(info);
  final size = d.getUint32(0, Endian.little);
  if (size == 12) {
    final w = d.getUint16(4, Endian.little);
    final h = d.getUint16(6, Endian.little);
    final bpp = d.getUint16(10, Endian.little);
    final colors = bpp <= 8 ? 1 << bpp : 0;
    return DibInfo(
      headerSize: 12,
      width: w,
      height: h,
      topDown: false,
      bitCount: bpp,
      compression: BiCompression.rgb,
      colors: colors,
      tableBytes: colors * (palIndices ? 2 : 3),
      core: true,
    );
  }
  if (size < 16 || size > 1024 || info.length < 16) return null;
  final w = d.getInt32(4, Endian.little);
  final hRaw = d.getInt32(8, Endian.little);
  final bpp = d.getUint16(14, Endian.little);
  final compression = size >= 20 && info.length >= 20
      ? d.getUint32(16, Endian.little)
      : BiCompression.rgb;
  var used = size >= 36 && info.length >= 36
      ? d.getUint32(32, Endian.little)
      : 0;
  if (bpp <= 8 && bpp > 0) {
    if (used == 0 || used > (1 << bpp)) used = 1 << bpp;
  } else if (used > 4096) {
    used = 0;
  }
  var table = used * (palIndices ? 2 : 4);
  if (size == 40 && compression == BiCompression.bitfields) table += 12;
  if (size == 40 && compression == BiCompression.alphaBitfields) table += 16;
  return DibInfo(
    headerSize: size,
    width: w,
    height: hRaw < 0 ? -hRaw : hRaw,
    topDown: hRaw < 0,
    bitCount: bpp,
    compression: compression,
    colors: used,
    tableBytes: table,
    core: false,
  );
}

/// Splits a packed DIB (header, colour table and bits back to back, as WMF
/// records store it) into an [MfDib]. Null when the header is unreadable.
MfDib? splitPackedDib(Uint8List packed, {bool palIndices = false}) {
  final info = parseDibInfo(packed, palIndices: palIndices);
  if (info == null) return null;
  final infoEnd = info.infoBytes;
  if (infoEnd > packed.length) return null;
  return MfDib(
    Uint8List.fromList(Uint8List.sublistView(packed, 0, infoEnd)),
    Uint8List.fromList(Uint8List.sublistView(packed, infoEnd)),
  );
}

/// Replaces the 16-bit palette indexes of a `DIB_PAL_COLORS` colour table
/// with the RGB entries of [palette] (`0x00BBGGRR`), giving a normal DIB.
MfDib? dibWithPalette(MfDib dib, Uint32List palette) {
  final h = parseDibInfo(dib.info, palIndices: true);
  if (h == null) return null;
  final entry = h.core ? 3 : 4;
  final out = Uint8List(h.headerSize + h.colors * entry);
  out.setRange(0, math.min(h.headerSize, dib.info.length), dib.info);
  for (var i = 0; i < h.colors; i++) {
    final at = h.headerSize + i * 2;
    final idx = at + 1 < dib.info.length
        ? dib.info[at] | (dib.info[at + 1] << 8)
        : 0;
    final c = idx < palette.length ? palette[idx] : 0;
    final o = h.headerSize + i * entry;
    out[o] = (c >> 16) & 0xFF; // blue
    out[o + 1] = (c >> 8) & 0xFF; // green
    out[o + 2] = c & 0xFF; // red
  }
  return MfDib(out, dib.bits);
}

/// The JPEG or PNG stream of a `BI_JPEG` / `BI_PNG` DIB, else null.
Uint8List? dibEmbeddedImage(MfDib dib) {
  final h = parseDibInfo(dib.info);
  if (h == null || !h.isEmbeddedImage || dib.bits.isEmpty) return null;
  return dib.bits;
}

/// How a DIB is turned into pixels.
enum DibVariant {
  /// Opaque colours (a 32-bit DIB's fourth byte is ignored, like GDI does).
  normal,

  /// 32-bit premultiplied alpha (AlphaBlend with `AC_SRC_ALPHA`).
  alpha,

  /// Colour index 0 opaque white, the rest transparent: a monochrome pattern
  /// recoloured with the text colour at draw time.
  monoMask,

  /// Alpha = 255 - luminance: a SRCAND mask (white = transparent).
  inverseLumaMask,

  /// Alpha = luminance: a MaskBlt mask (white = draw).
  lumaMask,

  /// Opaque, except pixels equal to the key colour (TransparentBlt).
  colorKey,
}

/// Decoded premultiplied RGBA pixels.
class DibPixels {
  const DibPixels(this.width, this.height, this.rgba);

  final int width;
  final int height;
  final Uint8List rgba;
}

/// The largest declared DIB the decoder accepts (pixels).
const int maxDibDeclaredPixels = 1 << 28;

/// Decodes [dib] to premultiplied RGBA no larger than [maxDim] on either
/// side and [maxPixels] in all (box-averaged by an integer factor while the
/// rows are read). [key] is the transparent `0x00BBGGRR` of
/// [DibVariant.colorKey]. Returns null for an unsupported or broken DIB
/// (JPEG/PNG DIBs: see [dibEmbeddedImage]).
DibPixels? decodeDib(
  MfDib dib, {
  int maxDim = 4096,
  int maxPixels = 1 << 24,
  DibVariant variant = DibVariant.normal,
  int key = 0,
}) {
  final h = parseDibInfo(dib.info);
  if (h == null || h.isEmbeddedImage) return null;
  final w = h.width, ht = h.height;
  if (w <= 0 || ht <= 0 || w * ht > maxDibDeclaredPixels) return null;
  const okDepths = {1, 2, 4, 8, 16, 24, 32};
  if (!okDepths.contains(h.bitCount)) return null;
  final rle =
      h.compression == BiCompression.rle8 ||
      h.compression == BiCompression.rle4;
  if (rle && h.bitCount != 8 && h.bitCount != 4) return null;
  if (!rle &&
      h.compression != BiCompression.rgb &&
      h.compression != BiCompression.bitfields &&
      h.compression != BiCompression.alphaBitfields) {
    return null;
  }
  // The work is proportional to the declared size, so the data must be able
  // to back it: every row of an uncompressed DIB, and a plausible run-length
  // ratio for RLE.
  if (!rle && dib.bits.length < h.stride * ht) return null;
  if (rle && w * ht > math.max(1 << 20, dib.bits.length * 512)) return null;

  // Colour table as 0xAARRGGBB.
  final palette = Uint32List(h.colors);
  final entry = h.core ? 3 : 4;
  for (var i = 0; i < h.colors; i++) {
    final o = h.headerSize + i * entry;
    if (o + 2 >= dib.info.length) break;
    palette[i] =
        0xFF000000 |
        (dib.info[o + 2] << 16) |
        (dib.info[o + 1] << 8) |
        dib.info[o];
  }

  // Masks for 16/32-bit pixels.
  var rMask = 0, gMask = 0, bMask = 0, aMask = 0;
  if (h.bitCount == 16 || h.bitCount == 32) {
    if (h.compression == BiCompression.bitfields ||
        h.compression == BiCompression.alphaBitfields) {
      final d = ByteData.sublistView(dib.info);
      const at = 40; // after a 40-byte header, or inside a V4/V5 one
      if (dib.info.length >= at + 12) {
        rMask = d.getUint32(at, Endian.little);
        gMask = d.getUint32(at + 4, Endian.little);
        bMask = d.getUint32(at + 8, Endian.little);
      }
      const aAt = at + 12;
      if ((h.compression == BiCompression.alphaBitfields ||
              h.headerSize >= 56) &&
          dib.info.length >= aAt + 4) {
        aMask = d.getUint32(aAt, Endian.little);
      }
    }
    if (rMask == 0 && gMask == 0 && bMask == 0) {
      if (h.bitCount == 16) {
        rMask = 0x7C00;
        gMask = 0x03E0;
        bMask = 0x001F;
      } else {
        rMask = 0x00FF0000;
        gMask = 0x0000FF00;
        bMask = 0x000000FF;
        aMask = 0xFF000000;
      }
    }
  }
  final rc = _MaskChannel(rMask), gc = _MaskChannel(gMask);
  final bc = _MaskChannel(bMask), ac = _MaskChannel(aMask);
  final useAlpha = variant == DibVariant.alpha && aMask != 0;

  // Box factor.
  var k = math.max(
    1,
    math.max((w + maxDim - 1) ~/ maxDim, (ht + maxDim - 1) ~/ maxDim),
  );
  while (((w + k - 1) ~/ k) * ((ht + k - 1) ~/ k) > maxPixels) {
    k++;
  }
  final tw = (w + k - 1) ~/ k, th = (ht + k - 1) ~/ k;
  final out = Uint8List(tw * th * 4);
  final acc = _BoxAccumulator(out, w, tw, k);

  // One decoded row as 0xAARRGGBB (not premultiplied unless [useAlpha]);
  // RLE leaves skipped pixels transparent. For [DibVariant.monoMask] an
  // indexed row already holds the mask.
  final row = Uint32List(w);
  final indexedMask = variant == DibVariant.monoMask && h.bitCount <= 8 && !rle;
  final kr = key & 0xFF, kg = (key >> 8) & 0xFF, kb = (key >> 16) & 0xFF;

  void finishRow(int imageRow) {
    if (variant != DibVariant.normal &&
        variant != DibVariant.alpha &&
        !indexedMask) {
      for (var x = 0; x < w; x++) {
        final c = row[x];
        final a = c >>> 24;
        if (a == 0) {
          row[x] = 0;
          continue;
        }
        final r = (c >> 16) & 0xFF, g = (c >> 8) & 0xFF, b = c & 0xFF;
        final l = (r * 54 + g * 183 + b * 19) >> 8;
        row[x] = switch (variant) {
          DibVariant.monoMask => l < 128 ? 0xFFFFFFFF : 0,
          DibVariant.inverseLumaMask => (255 - l) << 24,
          DibVariant.lumaMask => l << 24,
          DibVariant.colorKey => (r == kr && g == kg && b == kb) ? 0 : c,
          _ => c,
        };
      }
    }
    acc.addRow(imageRow, row, premultiplied: useAlpha);
  }

  final bits = dib.bits;
  if (rle) {
    _decodeRle(bits, h, palette, row, (storedRow) {
      finishRow(ht - 1 - storedRow);
    });
  } else {
    final stride = h.stride;
    final bpp = h.bitCount;
    for (var y = 0; y < ht; y++) {
      final stored = h.topDown ? y : ht - 1 - y;
      final base = stored * stride;
      if (bpp <= 8) {
        final perByte = 8 ~/ bpp;
        final mask = (1 << bpp) - 1;
        for (var x = 0; x < w; x++) {
          final byte = bits[base + x ~/ perByte];
          final shift = 8 - bpp * (x % perByte + 1);
          final idx = (byte >> shift) & mask;
          if (indexedMask) {
            row[x] = idx == 0 ? 0xFFFFFFFF : 0;
          } else {
            row[x] = idx < palette.length ? palette[idx] : 0xFF000000;
          }
        }
      } else if (bpp == 24) {
        for (var x = 0; x < w; x++) {
          final o = base + x * 3;
          row[x] =
              0xFF000000 | (bits[o + 2] << 16) | (bits[o + 1] << 8) | bits[o];
        }
      } else {
        final bytes = bpp ~/ 8;
        for (var x = 0; x < w; x++) {
          final o = base + x * bytes;
          final v = bytes == 2
              ? bits[o] | (bits[o + 1] << 8)
              : bits[o] |
                    (bits[o + 1] << 8) |
                    (bits[o + 2] << 16) |
                    (bits[o + 3] << 24);
          final a = useAlpha ? ac.value(v) : 0xFF;
          row[x] =
              (a << 24) |
              (rc.value(v) << 16) |
              (gc.value(v) << 8) |
              bc.value(v);
        }
      }
      finishRow(y);
    }
  }
  acc.finish();
  return DibPixels(tw, th, out);
}

class _MaskChannel {
  _MaskChannel(int mask) : _mask = mask {
    if (mask == 0) return;
    var s = 0;
    while ((mask >>> s) & 1 == 0 && s < 32) {
      s++;
    }
    _shift = s;
    var bits = 0;
    while (s + bits < 32 && ((mask >>> (s + bits)) & 1) == 1) {
      bits++;
    }
    _max = bits >= 31 ? 0x7FFFFFFF : (1 << bits) - 1;
  }

  final int _mask;
  int _shift = 0;
  int _max = 0;

  int value(int v) {
    if (_mask == 0 || _max == 0) return 0;
    final raw = ((v & _mask) >>> _shift) & _max;
    return _max == 255 ? raw : (raw * 255 + (_max >> 1)) ~/ _max;
  }
}

/// Averages `k x k` blocks of source rows into [out] (premultiplied RGBA).
class _BoxAccumulator {
  _BoxAccumulator(this.out, this.srcW, this.tw, this.k)
    : _sum = Uint32List(tw * 4),
      _colCount = Uint32List(tw) {
    for (var tx = 0; tx < tw; tx++) {
      _colCount[tx] = math.min(k, srcW - tx * k);
    }
  }

  final Uint8List out;
  final int srcW;
  final int tw;
  final int k;
  final Uint32List _sum;
  final Uint32List _colCount;
  int _target = -1;
  int _rows = 0;

  void addRow(int y, Uint32List row, {required bool premultiplied}) {
    final t = y ~/ k;
    if (t != _target) {
      _flush();
      _target = t;
    }
    _rows++;
    for (var x = 0; x < srcW; x++) {
      final c = row[x];
      final a = c >>> 24;
      var r = (c >> 16) & 0xFF, g = (c >> 8) & 0xFF, b = c & 0xFF;
      if (premultiplied) {
        if (r > a) r = a;
        if (g > a) g = a;
        if (b > a) b = a;
      } else if (a != 255) {
        r = (r * a + 127) ~/ 255;
        g = (g * a + 127) ~/ 255;
        b = (b * a + 127) ~/ 255;
      }
      final o = (x ~/ k) * 4;
      _sum[o] += r;
      _sum[o + 1] += g;
      _sum[o + 2] += b;
      _sum[o + 3] += a;
    }
  }

  void _flush() {
    if (_target < 0 || _rows == 0) return;
    final th = out.length ~/ (tw * 4);
    if (_target < th) {
      final base = _target * tw * 4;
      for (var tx = 0; tx < tw; tx++) {
        final n = _colCount[tx] * _rows;
        final o = tx * 4;
        out[base + o] = _sum[o] ~/ n;
        out[base + o + 1] = _sum[o + 1] ~/ n;
        out[base + o + 2] = _sum[o + 2] ~/ n;
        out[base + o + 3] = _sum[o + 3] ~/ n;
      }
    }
    _sum.fillRange(0, _sum.length, 0);
    _rows = 0;
  }

  void finish() => _flush();
}

/// Decodes RLE8 / RLE4 bits row by row (stored order, bottom-up); calls
/// [emit] with the stored row index after filling [row].
void _decodeRle(
  Uint8List bits,
  DibInfo h,
  Uint32List palette,
  Uint32List row,
  void Function(int storedRow) emit,
) {
  final w = h.width, ht = h.height;
  final four = h.compression == BiCompression.rle4;
  int color(int idx) => idx < palette.length ? palette[idx] : 0xFF000000;
  var x = 0, y = 0, p = 0;
  row.fillRange(0, w, 0);
  void nextRow() {
    if (y < ht) emit(y);
    y++;
    x = 0;
    row.fillRange(0, w, 0);
  }

  while (p + 1 < bits.length && y < ht) {
    final n = bits[p], c = bits[p + 1];
    p += 2;
    if (n > 0) {
      for (var i = 0; i < n && x < w; i++, x++) {
        row[x] = four ? color(i.isEven ? c >> 4 : c & 0xF) : color(c);
      }
      continue;
    }
    switch (c) {
      case 0: // end of line
        nextRow();
      case 1: // end of bitmap
        nextRow();
        while (y < ht) {
          nextRow();
        }
        return;
      case 2: // delta
        if (p + 1 >= bits.length) return;
        final dx = bits[p], dy = bits[p + 1];
        p += 2;
        for (var i = 0; i < dy && y < ht; i++) {
          final keepX = x;
          nextRow();
          x = keepX;
        }
        x += dx;
      default: // absolute run of c pixels
        final count = c;
        if (four) {
          for (var i = 0; i < count; i++) {
            final at = p + (i >> 1);
            if (at >= bits.length) break;
            final v = i.isEven ? bits[at] >> 4 : bits[at] & 0xF;
            if (x < w) row[x] = color(v);
            x++;
          }
          final used = (count + 1) >> 1;
          p += (used + 1) & ~1;
        } else {
          for (var i = 0; i < count; i++) {
            if (p + i >= bits.length) break;
            if (x < w) row[x] = color(bits[p + i]);
            x++;
          }
          p += (count + 1) & ~1;
        }
    }
  }
  while (y < ht) {
    nextRow();
  }
}
