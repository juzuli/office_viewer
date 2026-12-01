import 'dart:typed_data';

import '../../../../support/inflate.dart';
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

/// Inflates a zlib (or raw deflate) stream. Corrupt or truncated input yields
/// the bytes decoded so far instead of throwing; only [PdfLimitException]
/// (output cap) propagates. The decoder is the package's shared one
/// (`support/inflate.dart`), used here in its lenient mode.
Uint8List inflate(Uint8List data, {int maxBytes = 256 * 1024 * 1024}) {
  try {
    return zlibDecode(data, maxBytes: maxBytes, strict: false);
  } on InflateLimitException {
    throw PdfLimitException('decoded stream exceeds $maxBytes bytes');
  }
}
