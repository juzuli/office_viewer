import 'dart:typed_data';

/// DEFLATE (RFC 1951), zlib (RFC 1950) and gzip (RFC 1952) decoding, and
/// CRC-32, in pure Dart: one implementation for every platform (the web
/// included) with a hard output cap, so a compression bomb stops at the cap
/// instead of filling memory.
///
/// Strict decoding (zip entries, OfficeArt pictures, `.emz`) reports any
/// corruption with [InflateFormatException]; lenient decoding (PDF streams,
/// which are often damaged) returns the bytes decoded so far instead.

/// The compressed data is malformed or truncated (strict decoding only).
final class InflateFormatException extends FormatException {
  const InflateFormatException(super.message);
}

/// Decoding would produce more than the allowed number of bytes.
final class InflateLimitException implements Exception {
  const InflateLimitException(this.maxBytes);

  final int maxBytes;

  @override
  String toString() => 'InflateLimitException: more than $maxBytes bytes';
}

/// Inflates raw DEFLATE data starting at [start].
///
/// Throws [InflateLimitException] when the output would exceed [maxBytes].
/// With [strict], malformed or truncated input throws
/// [InflateFormatException]; otherwise the bytes decoded so far are
/// returned. [sizeHint] (the expected output size, when known) sizes the
/// first buffer.
Uint8List inflateRaw(
  Uint8List data, {
  int start = 0,
  required int maxBytes,
  bool strict = true,
  int? sizeHint,
}) {
  final initial = sizeHint != null && sizeHint > 0
      ? (sizeHint < maxBytes ? sizeHint : maxBytes)
      : (data.length < 1 << 20 ? data.length * 4 + 64 : 1 << 22);
  final out = _Sink(maxBytes, initial < 16 ? 16 : initial);
  final bits = _Bits(data, start);
  try {
    var last = false;
    while (!last) {
      last = bits.bits(1) == 1;
      final type = bits.bits(2);
      if (type == 0) {
        _stored(bits, out, strict);
      } else if (type == 1) {
        _block(bits, out, _fixedLit(), _fixedDist());
      } else if (type == 2) {
        final (lit, dist) = _dynamicTables(bits);
        _block(bits, out, lit, dist);
      } else {
        throw const InflateFormatException('invalid block type');
      }
    }
  } on InflateFormatException {
    if (strict) rethrow;
  } on RangeError {
    if (strict) throw const InflateFormatException('corrupt stream');
  }
  return out.bytes();
}

/// Inflates a zlib stream (2-byte header, DEFLATE data, Adler-32). In strict
/// mode the header must be valid; lenient mode also accepts raw DEFLATE.
Uint8List zlibDecode(
  Uint8List data, {
  required int maxBytes,
  bool strict = true,
  int? sizeHint,
}) {
  var start = 0;
  if (data.length >= 2) {
    final cmf = data[0];
    final flg = data[1];
    if ((cmf & 0x0F) == 8 && ((cmf << 8) | flg) % 31 == 0) {
      start = 2;
      if (flg & 0x20 != 0) {
        if (strict) {
          throw const InflateFormatException('preset dictionary unsupported');
        }
        start += 4;
      }
    } else if (strict) {
      throw const InflateFormatException('not a zlib stream');
    }
  } else if (strict) {
    throw const InflateFormatException('truncated zlib header');
  }
  return inflateRaw(
    data,
    start: start,
    maxBytes: maxBytes,
    strict: strict,
    sizeHint: sizeHint,
  );
}

/// Whether [data] starts like a gzip member.
bool isGzip(Uint8List data) =>
    data.length >= 3 && data[0] == 0x1F && data[1] == 0x8B && data[2] == 8;

/// Inflates the first member of a gzip stream; strict.
Uint8List gunzip(Uint8List gz, {required int maxBytes}) {
  if (!isGzip(gz) || gz.length < 10) {
    throw const InflateFormatException('not a gzip stream');
  }
  final flags = gz[3];
  var pos = 10;
  if (flags & 0x04 != 0) {
    // FEXTRA
    if (pos + 2 > gz.length) {
      throw const InflateFormatException('truncated gzip header');
    }
    pos += 2 + (gz[pos] | (gz[pos + 1] << 8));
  }
  for (final flag in const [0x08, 0x10]) {
    // FNAME, FCOMMENT: zero-terminated.
    if (flags & flag == 0) continue;
    while (pos < gz.length && gz[pos] != 0) {
      pos++;
    }
    pos++;
  }
  if (flags & 0x02 != 0) pos += 2; // FHCRC
  if (pos >= gz.length) {
    throw const InflateFormatException('truncated gzip header');
  }
  return inflateRaw(gz, start: pos, maxBytes: maxBytes);
}

// ---------------------------------------------------------------------------
// CRC-32 (ISO 3309 / ITU-T V.42, as zip and gzip use it)
// ---------------------------------------------------------------------------

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    t[n] = c;
  }
  return t;
}();

/// The CRC-32 of `data[start, end)`.
int crc32(Uint8List data, [int start = 0, int? end]) {
  final stop = end ?? data.length;
  final t = _crcTable;
  var c = 0xFFFFFFFF;
  for (var i = start; i < stop; i++) {
    c = t[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

// ---------------------------------------------------------------------------
// Decoder internals
// ---------------------------------------------------------------------------

/// A growable output buffer with a hard size cap.
final class _Sink {
  _Sink(this.maxBytes, int initial)
    : _buf = Uint8List(
        initial < maxBytes ? initial : (maxBytes < 1 ? 1 : maxBytes),
      );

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
    if (need > maxBytes) throw InflateLimitException(maxBytes);
    var cap = _buf.length * 2;
    if (cap < need) cap = need;
    if (cap > maxBytes) cap = maxBytes;
    final n = Uint8List(cap);
    n.setRange(0, length, _buf);
    _buf = n;
  }

  /// Appends [len] bytes copied from [dist] back (overlap allowed).
  void copyBack(int dist, int len) {
    if (length + len > _buf.length) _grow(length + len);
    final buf = _buf;
    var s = length - dist;
    var d = length;
    final end = d + len;
    while (d < end) {
      buf[d++] = buf[s++];
    }
    length = end;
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

/// A canonical Huffman code decoded through a direct lookup table indexed
/// by the next [maxLen] bits (entry = length << 16 | symbol).
final class _Huffman {
  _Huffman(List<int> lengths, int n) {
    final count = List<int>.filled(16, 0);
    for (var i = 0; i < n; i++) {
      count[lengths[i]]++;
    }
    count[0] = 0;
    var longest = 0;
    for (var l = 1; l < 16; l++) {
      if (count[l] != 0) longest = l;
    }
    maxLen = longest == 0 ? 1 : longest;
    final offs = List<int>.filled(17, 0);
    for (var l = 1; l < 16; l++) {
      offs[l + 1] = offs[l] + count[l];
    }
    final symbols = List<int>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      if (lengths[i] != 0) symbols[offs[lengths[i]]++] = i;
    }
    final size = 1 << maxLen;
    table = Int32List(size);
    var code = 0;
    var idx = 0;
    for (var l = 1; l <= maxLen; l++) {
      for (var k = 0; k < count[l]; k++) {
        final sym = symbols[idx++];
        // Deflate stores codes most significant bit first in an LSB-first
        // bit stream: index the table by the reversed code.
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

  /// Buffers at least [n] bits when the input allows (n <= 24).
  void fill(int n) {
    while (bitCnt < n && pos < data.length) {
      bitBuf |= data[pos++] << bitCnt;
      bitCnt += 8;
    }
  }

  int bits(int n) {
    if (n == 0) return 0;
    fill(n);
    if (bitCnt < n) throw const InflateFormatException('truncated');
    final v = bitBuf & ((1 << n) - 1);
    bitBuf >>= n;
    bitCnt -= n;
    return v;
  }

  /// Drops the bits left in the current byte (stored blocks are aligned).
  void alignToByte() {
    // Whole unread bytes in the buffer go back to the input.
    pos -= bitCnt >> 3;
    bitBuf = 0;
    bitCnt = 0;
  }
}

int _decodeSym(_Bits b, _Huffman h) {
  b.fill(h.maxLen);
  if (b.bitCnt == 0) throw const InflateFormatException('truncated');
  final e = h.table[b.bitBuf & ((1 << h.maxLen) - 1)];
  final len = e >> 16;
  if (len == 0 || len > b.bitCnt) {
    throw const InflateFormatException('invalid code');
  }
  b.bitBuf >>= len;
  b.bitCnt -= len;
  return e & 0xFFFF;
}

void _stored(_Bits bits, _Sink out, bool strict) {
  bits.alignToByte();
  final data = bits.data;
  if (bits.pos + 4 > data.length) {
    throw const InflateFormatException('truncated stored block');
  }
  final len = data[bits.pos] | (data[bits.pos + 1] << 8);
  final nlen = data[bits.pos + 2] | (data[bits.pos + 3] << 8);
  if (strict && (len ^ 0xFFFF) != nlen) {
    throw const InflateFormatException('stored block length mismatch');
  }
  bits.pos += 4;
  if (bits.pos + len > data.length) {
    out.addAll(data, bits.pos, data.length);
    bits.pos = data.length;
    throw const InflateFormatException('truncated stored block');
  }
  out.addAll(data, bits.pos, bits.pos + len);
  bits.pos += len;
}

_Huffman? _fixedLitTable;
_Huffman? _fixedDistTable;

_Huffman _fixedLit() {
  final cached = _fixedLitTable;
  if (cached != null) return cached;
  final l = List<int>.filled(288, 8);
  for (var i = 144; i < 256; i++) {
    l[i] = 9;
  }
  for (var i = 256; i < 280; i++) {
    l[i] = 7;
  }
  return _fixedLitTable = _Huffman(l, 288);
}

_Huffman _fixedDist() =>
    _fixedDistTable ??= _Huffman(List<int>.filled(30, 5), 30);

(_Huffman, _Huffman) _dynamicTables(_Bits bits) {
  final nlen = bits.bits(5) + 257;
  final ndist = bits.bits(5) + 1;
  final ncode = bits.bits(4) + 4;
  if (nlen > 286 || ndist > 30) {
    throw const InflateFormatException('invalid code counts');
  }
  final lengths = List<int>.filled(19, 0);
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
      continue;
    }
    var prev = 0;
    int rep;
    if (sym == 16) {
      if (i == 0) throw const InflateFormatException('invalid repeat');
      prev = all[i - 1];
      rep = 3 + bits.bits(2);
    } else if (sym == 17) {
      rep = 3 + bits.bits(3);
    } else {
      rep = 11 + bits.bits(7);
    }
    if (i + rep > nlen + ndist) {
      throw const InflateFormatException('invalid repeat');
    }
    while (rep-- > 0) {
      all[i++] = prev;
    }
  }
  if (all[256] == 0) {
    throw const InflateFormatException('missing end-of-block code');
  }
  return (
    _Huffman(all.sublist(0, nlen), nlen),
    _Huffman(all.sublist(nlen), ndist),
  );
}

void _block(_Bits b, _Sink out, _Huffman lit, _Huffman dist) {
  while (true) {
    final sym = _decodeSym(b, lit);
    if (sym < 256) {
      out.add(sym);
    } else if (sym == 256) {
      return;
    } else {
      final li = sym - 257;
      if (li >= 29) throw const InflateFormatException('invalid length code');
      final len = _lenBase[li] + b.bits(_lenExtra[li]);
      final ds = _decodeSym(b, dist);
      if (ds >= 30) throw const InflateFormatException('invalid distance code');
      final d = _distBase[ds] + b.bits(_distExtra[ds]);
      if (d > out.length) {
        throw const InflateFormatException('distance too far');
      }
      out.copyBack(d, len);
    }
  }
}
