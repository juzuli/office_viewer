import 'dart:convert';
import 'dart:typed_data';

// Helpers shared by the legacy binary Office readers (XLS, DOC, PPT):
// little-endian cursors and 8-bit code page decoding. Implemented from the
// open specifications ([MS-XLS], [MS-DOC], [MS-PPT]).

/// Windows-1252 characters for the bytes 0x80..0x9F; the rest of the page
/// equals Latin-1. Zero marks the five undefined slots (decoded as U+FFFD).
const List<int> _cp1252High = [
  0x20AC, 0x0000, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, //
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x0000, 0x017D, 0x0000,
  0x0000, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x0000, 0x017E, 0x0178,
];

/// Decodes [bytes] as Windows-1252 (the default 8-bit page of Office files).
String decodeCp1252(List<int> bytes) {
  final out = StringBuffer();
  for (final b in bytes) {
    if (b >= 0x80 && b < 0xA0) {
      final u = _cp1252High[b - 0x80];
      out.writeCharCode(u == 0 ? 0xFFFD : u);
    } else {
      out.writeCharCode(b);
    }
  }
  return out.toString();
}

/// Decodes [bytes] for a Windows code page id as found in the BIFF
/// `CODEPAGE` record or a DOC piece. Supported: 1252 (also the fallback for
/// unknown pages), 28591/ISO-8859-1, 1200 (UTF-16LE) and 65001 (UTF-8). Other
/// single-byte pages fall back to Windows-1252, so non-Latin text in those
/// files may show wrong glyphs.
String decodeCodePage(int codePage, Uint8List bytes) {
  switch (codePage) {
    case 1200:
      return decodeUtf16Le(bytes, 0, bytes.length ~/ 2);
    case 65001:
      return utf8.decode(bytes, allowMalformed: true);
    case 28591:
      return String.fromCharCodes(bytes);
    default:
      return decodeCp1252(bytes);
  }
}

/// Decodes [chars] UTF-16LE code units from [bytes] starting at [start]
/// (truncated at the end of the buffer).
String decodeUtf16Le(Uint8List bytes, int start, int chars) {
  final avail = (bytes.length - start) ~/ 2;
  final n = chars < avail ? chars : avail;
  if (n <= 0) return '';
  final units = Uint16List(n);
  for (var i = 0; i < n; i++) {
    units[i] = bytes[start + i * 2] | (bytes[start + i * 2 + 1] << 8);
  }
  return String.fromCharCodes(units);
}

/// A bounds-checked little-endian cursor over one buffer. Reads past the end
/// throw a [RangeError], which the readers turn into a typed error (or a
/// skipped record).
class LeCursor {
  LeCursor(this.bytes, [this.pos = 0]) : _data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData _data;
  int pos;

  int get remaining => bytes.length - pos;

  int u8() => bytes[pos++];

  int u16() {
    final v = _data.getUint16(pos, Endian.little);
    pos += 2;
    return v;
  }

  int i16() {
    final v = _data.getInt16(pos, Endian.little);
    pos += 2;
    return v;
  }

  int u32() {
    final v = _data.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  int i32() {
    final v = _data.getInt32(pos, Endian.little);
    pos += 4;
    return v;
  }

  double f64() {
    final v = _data.getFloat64(pos, Endian.little);
    pos += 8;
    return v;
  }

  Uint8List take(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw RangeError('read of $n bytes at $pos of ${bytes.length}');
    }
    final v = Uint8List.sublistView(bytes, pos, pos + n);
    pos += n;
    return v;
  }

  void skip(int n) {
    if (n < 0 || pos + n > bytes.length) {
      throw RangeError('skip of $n bytes at $pos of ${bytes.length}');
    }
    pos += n;
  }
}
