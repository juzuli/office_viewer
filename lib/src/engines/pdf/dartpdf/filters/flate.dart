import 'dart:typed_data';

import '../objects.dart';

/// Thrown when a decoded size exceeds the configured cap.
final class PdfLimitException extends PdfParseException {
  PdfLimitException(super.message);
}

/// A growable byte sink with a hard size cap.
final class ByteSink {
  ByteSink(this.maxBytes, [int initial = 4096]) : _buf = Uint8List(initial);
  final int maxBytes;
  Uint8List _buf;
  int length = 0;

  void add(int b) {
    if (length == _buf.length) _grow(length + 1);
    _buf[length++] = b;
  }

  void addAll(Uint8List src, int from, int to) {
    final n = to - from;
    if (length + n > _buf.length) _grow(length + n);
    _buf.setRange(length, length + n, src, from);
    length += n;
  }

  void _grow(int need) {
    if (need > maxBytes) {
      throw PdfLimitException('decoded stream exceeds $maxBytes bytes');
    }
    var cap = _buf.length * 2;
    if (cap < need) cap = need;
    if (cap > maxBytes) cap = maxBytes;
    final n = Uint8List(cap);
    n.setRange(0, length, _buf);
    _buf = n;
  }

  /// Copies [dist] bytes back and appends [len] bytes (overlap allowed).
  void copyBack(int dist, int len) {
    if (length + len > _buf.length) _grow(length + len);
    var s = length - dist;
    for (var i = 0; i < len; i++) {
      _buf[length++] = _buf[s++];
    }
  }

  Uint8List bytes() => Uint8List.sublistView(_buf, 0, length);
}

const List<int> _lenBase = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, //
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
];
const List<int> _lenExtra = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, //
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
];
const List<int> _distBase = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, //
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385,
  24577,
];
const List<int> _distExtra = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, //
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
];
const List<int> _clOrder = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15, //
];

/// A canonical Huffman table decoded with a direct lookup table.
final class _Huffman {
  _Huffman(List<int> lengths, int n) {
    final count = List<int>.filled(16, 0);
    for (var i = 0; i < n; i++) {
      count[lengths[i]]++;
    }
    count[0] = 0;
    var maxLen = 0;
    for (var l = 1; l < 16; l++) {
      if (count[l] != 0) maxLen = l;
    }
    this.maxLen = maxLen == 0 ? 1 : maxLen;
    final offs = List<int>.filled(17, 0);
    for (var l = 1; l < 16; l++) {
      offs[l + 1] = offs[l] + count[l];
    }
    final symbols = List<int>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      if (lengths[i] != 0) symbols[offs[lengths[i]]++] = i;
    }
    // Build a (maxLen)-bit lookup table: entry = (len << 16) | symbol.
    final size = 1 << this.maxLen;
    table = Int32List(size);
    var code = 0;
    var idx = 0;
    for (var l = 1; l <= this.maxLen; l++) {
      for (var k = 0; k < count[l]; k++) {
        final sym = symbols[idx++];
        // Reverse the code bits (deflate reads LSB first).
        var rev = 0;
        for (var b = 0; b < l; b++) {
          if (code & (1 << b) != 0) rev |= 1 << (l - 1 - b);
        }
        for (var fill = rev; fill < size; fill += 1 << l) {
          table[fill] = (l << 16) | sym;
        }
        code++;
      }
      code <<= 1;
    }
  }

  late final int maxLen;
  late final Int32List table;
}

final class _Bits {
  _Bits(this.data, this.pos);
  final Uint8List data;
  int pos;
  int bitBuf = 0;
  int bitCnt = 0;

  /// Ensures at least [n] bits are buffered if the input allows; returns
  /// the number of bits actually available (<= 24 supported).
  void fill(int n) {
    while (bitCnt < n && pos < data.length) {
      bitBuf |= data[pos++] << bitCnt;
      bitCnt += 8;
    }
  }

  int bits(int n) {
    if (n == 0) return 0;
    fill(n);
    if (bitCnt < n) throw const FormatException('truncated');
    final v = bitBuf & ((1 << n) - 1);
    bitBuf >>= n;
    bitCnt -= n;
    return v;
  }
}

int _decodeSym(_Bits b, _Huffman h) {
  b.fill(h.maxLen);
  if (b.bitCnt == 0) throw const FormatException('truncated');
  final e = h.table[b.bitBuf & ((1 << h.maxLen) - 1)];
  final len = e >> 16;
  if (len == 0 || len > b.bitCnt) throw const FormatException('bad code');
  b.bitBuf >>= len;
  b.bitCnt -= len;
  return e & 0xFFFF;
}

_Huffman? _fixedLit;
_Huffman? _fixedDist;

/// Inflates a zlib (or raw deflate) stream. Corrupt or truncated input yields
/// the bytes decoded so far instead of throwing; only [PdfLimitException]
/// (output cap) propagates.
Uint8List inflate(Uint8List data, {int maxBytes = 256 * 1024 * 1024}) {
  var start = 0;
  if (data.length >= 2) {
    final cmf = data[0];
    final flg = data[1];
    if ((cmf & 0x0F) == 8 && ((cmf << 8) | flg) % 31 == 0) {
      start = 2;
      if (flg & 0x20 != 0) start += 4; // preset dictionary id
    }
  }
  final out = ByteSink(
    maxBytes,
    data.length < 1 << 20 ? data.length * 4 + 64 : 1 << 22,
  );
  final bits = _Bits(data, start);
  try {
    var last = false;
    while (!last) {
      last = bits.bits(1) == 1;
      final type = bits.bits(2);
      if (type == 0) {
        // stored
        bits.bitBuf = 0;
        bits.bitCnt = 0;
        if (bits.pos + 4 > data.length) break;
        final len = data[bits.pos] | (data[bits.pos + 1] << 8);
        bits.pos += 4;
        final n = bits.pos + len > data.length ? data.length - bits.pos : len;
        out.addAll(data, bits.pos, bits.pos + n);
        bits.pos += n;
        if (n < len) break;
      } else if (type == 1) {
        if (_fixedLit == null) {
          final l = List<int>.filled(288, 8);
          for (var i = 144; i < 256; i++) {
            l[i] = 9;
          }
          for (var i = 256; i < 280; i++) {
            l[i] = 7;
          }
          _fixedLit = _Huffman(l, 288);
          _fixedDist = _Huffman(List<int>.filled(30, 5), 30);
        }
        _block(bits, out, _fixedLit!, _fixedDist!);
      } else if (type == 2) {
        final nlen = bits.bits(5) + 257;
        final ndist = bits.bits(5) + 1;
        final ncode = bits.bits(4) + 4;
        if (nlen > 286 || ndist > 30) throw const FormatException('bad counts');
        final lengths = List<int>.filled(320, 0);
        for (var i = 0; i < ncode; i++) {
          lengths[_clOrder[i]] = bits.bits(3);
        }
        final cl = _Huffman(lengths, 19);
        final all = List<int>.filled(nlen + ndist, 0);
        var i = 0;
        while (i < nlen + ndist) {
          final sym = _decodeSym(bits, cl);
          if (sym < 16) {
            all[i++] = sym;
          } else {
            var prev = 0;
            int rep;
            if (sym == 16) {
              if (i == 0) throw const FormatException('bad repeat');
              prev = all[i - 1];
              rep = 3 + bits.bits(2);
            } else if (sym == 17) {
              rep = 3 + bits.bits(3);
            } else {
              rep = 11 + bits.bits(7);
            }
            if (i + rep > nlen + ndist) {
              throw const FormatException('bad repeat');
            }
            while (rep-- > 0) {
              all[i++] = prev;
            }
          }
        }
        final lit = _Huffman(all.sublist(0, nlen), nlen);
        final dist = _Huffman(all.sublist(nlen), ndist);
        _block(bits, out, lit, dist);
      } else {
        break; // invalid block type
      }
    }
  } on FormatException {
    // Return what we have.
  } on RangeError {
    // Same.
  }
  return out.bytes();
}

void _block(_Bits b, ByteSink out, _Huffman lit, _Huffman dist) {
  while (true) {
    final sym = _decodeSym(b, lit);
    if (sym < 256) {
      out.add(sym);
    } else if (sym == 256) {
      return;
    } else {
      final li = sym - 257;
      if (li >= 29) throw const FormatException('bad length');
      final len = _lenBase[li] + b.bits(_lenExtra[li]);
      final ds = _decodeSym(b, dist);
      if (ds >= 30) throw const FormatException('bad distance');
      final d = _distBase[ds] + b.bits(_distExtra[ds]);
      if (d > out.length) throw const FormatException('distance too far');
      out.copyBack(d, len);
    }
  }
}
