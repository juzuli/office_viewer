import 'dart:typed_data';

import '../lexer.dart';
import 'flate.dart';

/// ASCIIHexDecode.
Uint8List asciiHexDecode(Uint8List data) {
  final out = <int>[];
  var hi = -1;
  for (final c in data) {
    if (c == 0x3E) break;
    int v;
    if (c >= 0x30 && c <= 0x39) {
      v = c - 0x30;
    } else if (c >= 0x41 && c <= 0x46) {
      v = c - 0x41 + 10;
    } else if (c >= 0x61 && c <= 0x66) {
      v = c - 0x61 + 10;
    } else {
      continue;
    }
    if (hi < 0) {
      hi = v;
    } else {
      out.add(hi * 16 + v);
      hi = -1;
    }
  }
  if (hi >= 0) out.add(hi * 16);
  return Uint8List.fromList(out);
}

/// ASCII85Decode.
Uint8List ascii85Decode(Uint8List data) {
  final out = <int>[];
  final group = List<int>.filled(5, 0);
  var n = 0;
  var i = 0;
  // Optional "<~" prefix.
  while (i < data.length && isPdfWhite(data[i])) {
    i++;
  }
  if (i + 1 < data.length && data[i] == 0x3C && data[i + 1] == 0x7E) i += 2;
  for (; i < data.length; i++) {
    final c = data[i];
    if (isPdfWhite(c)) continue;
    if (c == 0x7E) break; // "~>"
    if (c == 0x7A && n == 0) {
      out.addAll(const [0, 0, 0, 0]);
      continue;
    }
    if (c < 0x21 || c > 0x75) continue;
    group[n++] = c - 0x21;
    if (n == 5) {
      var v = 0;
      for (var k = 0; k < 5; k++) {
        v = v * 85 + group[k];
      }
      out
        ..add((v >> 24) & 0xFF)
        ..add((v >> 16) & 0xFF)
        ..add((v >> 8) & 0xFF)
        ..add(v & 0xFF);
      n = 0;
    }
  }
  if (n > 1) {
    for (var k = n; k < 5; k++) {
      group[k] = 84;
    }
    var v = 0;
    for (var k = 0; k < 5; k++) {
      v = v * 85 + group[k];
    }
    final bytes = [
      (v >> 24) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 8) & 0xFF,
      v & 0xFF,
    ];
    for (var k = 0; k < n - 1; k++) {
      out.add(bytes[k]);
    }
  }
  return Uint8List.fromList(out);
}

/// RunLengthDecode.
Uint8List runLengthDecode(Uint8List data, {int maxBytes = 256 * 1024 * 1024}) {
  final out = ByteSink(maxBytes);
  var i = 0;
  while (i < data.length) {
    final l = data[i++];
    if (l == 128) break;
    if (l < 128) {
      final n = l + 1;
      final e = i + n > data.length ? data.length : i + n;
      out.addAll(data, i, e);
      i += n;
    } else {
      if (i >= data.length) break;
      final b = data[i++];
      for (var k = 0; k < 257 - l; k++) {
        out.add(b);
      }
    }
  }
  return out.bytes();
}

/// LZWDecode (PDF flavour: MSB-first codes, 9-12 bits, clear = 256, EOD = 257).
Uint8List lzwDecode(
  Uint8List data, {
  int earlyChange = 1,
  int maxBytes = 256 * 1024 * 1024,
}) {
  final out = ByteSink(maxBytes);
  // Table entries: prefix code and suffix byte; lengths for expansion.
  final prefix = Int32List(4096);
  final suffix = Uint8List(4096);
  final lens = Int32List(4096);
  for (var i = 0; i < 256; i++) {
    suffix[i] = i;
    lens[i] = 1;
    prefix[i] = -1;
  }
  var next = 258;
  var codeLen = 9;
  var prev = -1;
  var bitBuf = 0;
  var bitCnt = 0;
  var pos = 0;
  final tmp = Uint8List(4097);

  void emit(int code) {
    final l = lens[code];
    var c = code;
    for (var k = l - 1; k >= 0; k--) {
      tmp[k] = suffix[c];
      c = prefix[c];
    }
    out.addAll(tmp, 0, l);
  }

  int firstByte(int code) {
    var c = code;
    while (prefix[c] >= 0) {
      c = prefix[c];
    }
    return suffix[c];
  }

  while (true) {
    while (bitCnt < codeLen && pos < data.length) {
      bitBuf = ((bitBuf << 8) | data[pos++]) & 0xFFFFFFF;
      bitCnt += 8;
    }
    if (bitCnt < codeLen) break;
    final code = (bitBuf >> (bitCnt - codeLen)) & ((1 << codeLen) - 1);
    bitCnt -= codeLen;
    if (code == 256) {
      next = 258;
      codeLen = 9;
      prev = -1;
      continue;
    }
    if (code == 257) break;
    if (prev < 0) {
      if (code >= 256) break;
      emit(code);
      prev = code;
      continue;
    }
    if (code < next) {
      emit(code);
      if (next < 4096) {
        prefix[next] = prev;
        suffix[next] = firstByte(code);
        lens[next] = lens[prev] + 1;
        next++;
      }
    } else if (code == next && next < 4096) {
      prefix[next] = prev;
      suffix[next] = firstByte(prev);
      lens[next] = lens[prev] + 1;
      next++;
      emit(code);
    } else {
      break; // corrupt
    }
    prev = code;
    final limit = next + earlyChange;
    if (limit >= 2048) {
      codeLen = 12;
    } else if (limit >= 1024) {
      codeLen = 11;
    } else if (limit >= 512) {
      codeLen = 10;
    } else {
      codeLen = 9;
    }
  }
  return out.bytes();
}

/// Applies a PNG (10-15) or TIFF (2) predictor.
Uint8List applyPredictor(
  Uint8List data, {
  required int predictor,
  int colors = 1,
  int bitsPerComponent = 8,
  int columns = 1,
}) {
  if (predictor < 2) return data;
  if (colors < 1 || colors > 64) colors = 1;
  if (columns < 1) columns = 1;
  if (![1, 2, 4, 8, 16].contains(bitsPerComponent)) bitsPerComponent = 8;
  final rowBytes = (colors * bitsPerComponent * columns + 7) ~/ 8;
  final bpp = (colors * bitsPerComponent + 7) ~/ 8;
  if (predictor == 2) {
    final out = Uint8List.fromList(data);
    if (bitsPerComponent == 8) {
      for (var r = 0; r < out.length; r += rowBytes) {
        final end = r + rowBytes > out.length ? out.length : r + rowBytes;
        for (var i = r + colors; i < end; i++) {
          out[i] = (out[i] + out[i - colors]) & 0xFF;
        }
      }
    } else if (bitsPerComponent == 16) {
      for (var r = 0; r < out.length; r += rowBytes) {
        final end = r + rowBytes > out.length ? out.length : r + rowBytes;
        for (var i = r + colors * 2; i + 1 < end; i += 2) {
          final cur = (out[i] << 8) | out[i + 1];
          final left = (out[i - colors * 2] << 8) | out[i - colors * 2 + 1];
          final v = (cur + left) & 0xFFFF;
          out[i] = v >> 8;
          out[i + 1] = v & 0xFF;
        }
      }
    }
    return out;
  }
  // PNG predictors: every row starts with a filter-type byte.
  final stride = rowBytes + 1;
  final rows = (data.length + stride - 1) ~/ stride;
  final out = Uint8List(rows * rowBytes);
  var prevOff = -1;
  var outOff = 0;
  var written = 0;
  for (var r = 0; r < rows; r++) {
    final inOff = r * stride;
    final ft = data[inOff];
    final avail = data.length - inOff - 1;
    final n = avail < rowBytes ? (avail < 0 ? 0 : avail) : rowBytes;
    for (var i = 0; i < n; i++) {
      final x = data[inOff + 1 + i];
      final a = i >= bpp ? out[outOff + i - bpp] : 0;
      final b = prevOff >= 0 ? out[prevOff + i] : 0;
      final c = (prevOff >= 0 && i >= bpp) ? out[prevOff + i - bpp] : 0;
      int v;
      switch (ft) {
        case 1:
          v = x + a;
        case 2:
          v = x + b;
        case 3:
          v = x + ((a + b) >> 1);
        case 4:
          final p = a + b - c;
          final pa = (p - a).abs();
          final pb = (p - b).abs();
          final pc = (p - c).abs();
          final pr = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c);
          v = x + pr;
        default:
          v = x;
      }
      out[outOff + i] = v & 0xFF;
    }
    written = outOff + n;
    prevOff = outOff;
    outOff += rowBytes;
  }
  return Uint8List.sublistView(out, 0, written);
}
