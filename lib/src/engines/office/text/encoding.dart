import 'dart:convert';
import 'dart:typed_data';

import '../legacy/legacy_common.dart';

/// The text encodings the CSV and TXT readers tell apart.
enum TextEncoding {
  utf8('UTF-8'),
  utf16le('UTF-16LE'),
  utf16be('UTF-16BE'),
  windows1252('Windows-1252');

  const TextEncoding(this.label);

  final String label;
}

/// Decoded text and how it was decoded.
class DecodedText {
  const DecodedText(this.text, this.encoding, {this.hadBom = false});

  final String text;
  final TextEncoding encoding;

  /// A byte order mark was present (and is not part of [text]).
  final bool hadBom;
}

/// Decides the encoding of [bytes] and decodes them. Never throws.
///
/// Order of the checks:
///
/// 1. A byte order mark: UTF-8 (`EF BB BF`), UTF-16LE (`FF FE`) or UTF-16BE
///    (`FE FF`). The BOM is dropped.
/// 2. UTF-16 **without** a BOM: the head holds NUL bytes at every other
///    position (the high bytes of Latin text), and almost none at the others.
/// 3. Valid UTF-8 (ASCII included).
/// 4. Windows-1252, which decodes every byte, so it is the fallback.
DecodedText decodeText(Uint8List bytes) {
  final n = bytes.length;
  if (n >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
    return DecodedText(
      _utf8(Uint8List.sublistView(bytes, 3), strict: false) ?? '',
      TextEncoding.utf8,
      hadBom: true,
    );
  }
  if (n >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return DecodedText(
      _utf16(bytes, 2, littleEndian: true),
      TextEncoding.utf16le,
      hadBom: true,
    );
  }
  if (n >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return DecodedText(
      _utf16(bytes, 2, littleEndian: false),
      TextEncoding.utf16be,
      hadBom: true,
    );
  }
  final guess = sniffUtf16WithoutBom(bytes);
  if (guess != null) {
    return DecodedText(
      _utf16(bytes, 0, littleEndian: guess == TextEncoding.utf16le),
      guess,
    );
  }
  final strict = _utf8(bytes, strict: true);
  if (strict != null) return DecodedText(strict, TextEncoding.utf8);
  return DecodedText(decodeCp1252(bytes), TextEncoding.windows1252);
}

/// UTF-16LE or BE when the head of [bytes] looks like BOM-less UTF-16 text.
///
/// Latin text in UTF-16 alternates a character byte with a zero byte, so one
/// parity of the head is mostly zero and the other has none. Needs at least
/// eight bytes and 30% zero bytes at one parity.
TextEncoding? sniffUtf16WithoutBom(Uint8List bytes) {
  final n = bytes.length < 4096 ? bytes.length : 4096;
  final pairs = n ~/ 2;
  if (pairs < 4) return null;
  var evenZero = 0, oddZero = 0;
  for (var i = 0; i + 1 < n; i += 2) {
    if (bytes[i] == 0) evenZero++;
    if (bytes[i + 1] == 0) oddZero++;
  }
  // Little-endian ASCII: character, 0, character, 0 ... (odd positions zero).
  if (oddZero * 10 >= pairs * 3 && evenZero * 20 <= pairs) {
    return TextEncoding.utf16le;
  }
  if (evenZero * 10 >= pairs * 3 && oddZero * 20 <= pairs) {
    return TextEncoding.utf16be;
  }
  return null;
}

/// Decodes as UTF-8. With [strict] an invalid sequence gives null (callers
/// fall back); otherwise it becomes U+FFFD.
String? _utf8(Uint8List bytes, {required bool strict}) {
  try {
    return utf8.decode(bytes, allowMalformed: !strict);
  } on FormatException {
    return null;
  }
}

String _utf16(Uint8List bytes, int start, {required bool littleEndian}) {
  final units = (bytes.length - start) ~/ 2;
  final out = Uint16List(units);
  for (var i = 0; i < units; i++) {
    final a = bytes[start + i * 2], b = bytes[start + i * 2 + 1];
    out[i] = littleEndian ? (a | (b << 8)) : ((a << 8) | b);
  }
  return String.fromCharCodes(out);
}
