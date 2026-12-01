import 'dart:typed_data';

import '../../../../errors.dart';
import 'records.dart';

/// One BIFF record with the payloads of the `CONTINUE` records that follow it.
class BiffRecord {
  BiffRecord(this.id, this.data, this.continues, this.offset);

  final int id;

  /// The record's own payload (a view into the stream).
  final Uint8List data;

  /// Payloads of the immediately following `CONTINUE` records (views).
  final List<Uint8List> continues;

  /// Offset of the record header in the stream.
  final int offset;

  /// All payload segments: [data] then each continuation.
  List<Uint8List> get segments => [data, ...continues];

  /// [data] and every continuation concatenated (no flag handling: use a
  /// [BiffCursor] for strings that may be split).
  Uint8List get joined {
    if (continues.isEmpty) return data;
    var n = data.length;
    for (final c in continues) {
      n += c.length;
    }
    final out = Uint8List(n);
    out.setRange(0, data.length, data);
    var pos = data.length;
    for (final c in continues) {
      out.setRange(pos, pos + c.length, c);
      pos += c.length;
    }
    return out;
  }
}

/// Walks the records of a BIFF stream.
///
/// Each call to [next] returns a record with its `CONTINUE` payloads
/// attached. A record whose declared length runs past the end of the stream
/// ends the walk and sets [truncated] (the data read so far is still used).
class BiffReader {
  BiffReader(this.stream, [int start = 0]) : _pos = start {
    if (start < 0 || start > stream.length) {
      throw const CorruptDocumentError('Sheet offset is outside the stream.');
    }
  }

  final Uint8List stream;
  int _pos;

  /// True once a record header or payload was cut off by the end of the
  /// stream.
  bool truncated = false;

  /// Offset of the next record header.
  int get position => _pos;

  /// Records returned so far (diagnostics).
  int count = 0;

  (int id, int len)? _header(int at) {
    if (at + 4 > stream.length) return null;
    final id = stream[at] | (stream[at + 1] << 8);
    final len = stream[at + 2] | (stream[at + 3] << 8);
    return (id, len);
  }

  /// The next record, or `null` at the end of the stream.
  BiffRecord? next() {
    final h = _header(_pos);
    if (h == null) {
      if (_pos < stream.length) truncated = true;
      return null;
    }
    final (id, len) = h;
    final start = _pos + 4;
    if (start + len > stream.length) {
      truncated = true;
      _pos = stream.length;
      return null;
    }
    final data = Uint8List.sublistView(stream, start, start + len);
    _pos = start + len;
    final continues = <Uint8List>[];
    if (id != BiffId.continue_) {
      while (true) {
        final c = _header(_pos);
        if (c == null || c.$1 != BiffId.continue_) break;
        final cs = _pos + 4;
        if (cs + c.$2 > stream.length) {
          truncated = true;
          _pos = stream.length;
          break;
        }
        continues.add(Uint8List.sublistView(stream, cs, cs + c.$2));
        _pos = cs + c.$2;
      }
    }
    count++;
    return BiffRecord(id, data, continues, start - 4);
  }
}

/// A read cursor across the payload segments of one record.
///
/// Plain reads (`u8`, `u16`, `skip`...) simply continue into the next
/// segment. [readChars] implements the string rule of [MS-XLS] 2.1.4: when
/// the character data of a string is interrupted by a `CONTINUE` boundary,
/// the next segment starts with a fresh flags byte whose bit 0 says whether
/// the remaining characters are UTF-16 (1) or compressed Latin-1 (0).
class BiffCursor {
  BiffCursor(this._segments);

  factory BiffCursor.of(BiffRecord r) => BiffCursor(r.segments);

  final List<Uint8List> _segments;
  int _seg = 0;
  int _pos = 0;

  /// Bytes left in the current segment.
  int get remainingInSegment => _segments[_seg].length - _pos;

  /// True when no byte is left in any segment.
  bool get atEnd {
    if (remainingInSegment > 0) return false;
    for (var i = _seg + 1; i < _segments.length; i++) {
      if (_segments[i].isNotEmpty) return false;
    }
    return true;
  }

  /// Total bytes left in all segments.
  int get remaining {
    var n = remainingInSegment;
    for (var i = _seg + 1; i < _segments.length; i++) {
      n += _segments[i].length;
    }
    return n;
  }

  /// Moves to the next segment that has bytes. Returns false at the end.
  bool _advance() {
    while (_pos >= _segments[_seg].length) {
      if (_seg + 1 >= _segments.length) return false;
      _seg++;
      _pos = 0;
    }
    return true;
  }

  int u8() {
    if (!_advance()) throw RangeError('read past the end of the record');
    return _segments[_seg][_pos++];
  }

  int u16() {
    final a = u8();
    return a | (u8() << 8);
  }

  int u32() {
    final a = u16();
    return a | (u16() << 16);
  }

  void skip(int n) {
    var left = n;
    while (left > 0) {
      if (!_advance()) throw RangeError('skip past the end of the record');
      final take = left < remainingInSegment ? left : remainingInSegment;
      _pos += take;
      left -= take;
    }
  }

  /// Reads [n] bytes (crossing segments, no flag handling).
  Uint8List bytes(int n) {
    final out = Uint8List(n);
    var got = 0;
    while (got < n) {
      if (!_advance()) throw RangeError('read past the end of the record');
      final seg = _segments[_seg];
      final take = (n - got) < remainingInSegment
          ? (n - got)
          : remainingInSegment;
      out.setRange(got, got + take, seg, _pos);
      _pos += take;
      got += take;
    }
    return out;
  }

  /// Reads [cch] characters of a string whose flags byte (`fHighByte` in bit
  /// 0) was [highByte], re-reading the flags byte at each segment boundary.
  String readChars(int cch, bool highByte) {
    final out = StringBuffer();
    var left = cch;
    var high = highByte;
    while (left > 0) {
      if (remainingInSegment == 0) {
        if (!_advance()) throw RangeError('string runs past the record');
        // A boundary inside the characters: the continuation starts with a
        // new flags byte.
        high = (u8() & 1) != 0;
        if (remainingInSegment == 0) continue;
      }
      final unit = high ? 2 : 1;
      var fit = remainingInSegment ~/ unit;
      if (fit == 0) {
        // A lone trailing byte of a UTF-16 string: drop it and continue in
        // the next segment (damaged file).
        _pos = _segments[_seg].length;
        continue;
      }
      if (fit > left) fit = left;
      final seg = _segments[_seg];
      if (high) {
        final units = Uint16List(fit);
        for (var i = 0; i < fit; i++) {
          units[i] = seg[_pos + i * 2] | (seg[_pos + i * 2 + 1] << 8);
        }
        out.write(String.fromCharCodes(units));
        _pos += fit * 2;
      } else {
        out.write(String.fromCharCodes(seg, _pos, _pos + fit));
        _pos += fit;
      }
      left -= fit;
    }
    return out.toString();
  }

  /// `ShortXLUnicodeString`: 1-byte length, flags byte, characters.
  String shortString() {
    final cch = u8();
    final flags = u8();
    return readChars(cch, (flags & 1) != 0);
  }

  /// `XLUnicodeString`: 2-byte length, flags byte, characters.
  String longString() {
    final cch = u16();
    final flags = u8();
    return readChars(cch, (flags & 1) != 0);
  }
}
