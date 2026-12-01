import 'dart:typed_data';

import '../../../../errors.dart';
import 'fib.dart';

/// One text piece (`Pcd`): [cpStart]..[cpEnd) characters stored at byte
/// offset [fcByte] of the `WordDocument` stream, either 8-bit compressed
/// ([compressed], one byte per character) or UTF-16LE.
class Piece {
  const Piece({
    required this.cpStart,
    required this.cpEnd,
    required this.fcByte,
    required this.compressed,
    required this.prm,
  });

  final int cpStart;
  final int cpEnd;

  /// Byte offset of the first character in the `WordDocument` stream.
  final int fcByte;
  final bool compressed;

  /// The raw `Prm` (property modifier) of the piece.
  final int prm;

  int get length => cpEnd - cpStart;

  int get bytesPerChar => compressed ? 1 : 2;

  /// Byte offset past the last character of the piece.
  int get fcEnd => fcByte + length * bytesPerChar;
}

/// The document text ([MS-DOC] 2.4.1 piece table, read from the CLX).
///
/// [text] holds every character of all stories indexed by CP. [pieces] keep
/// the CP -> file offset mapping that the FKPs (which are addressed by file
/// offset) need, and the per-piece property modifiers.
class PieceTable {
  PieceTable._(this.pieces, this.text, this.prcs);

  final List<Piece> pieces;

  /// UTF-16 code units of the whole document text, indexed by CP.
  final Uint16List text;

  /// The `Prc` property arrays (`grpprl`) that a `Prm` can refer to.
  final List<Uint8List> prcs;

  int get length => text.length;

  /// Parses the CLX at [clx] in [table], reading text from [word].
  ///
  /// [maxChars] bounds the text (a file cannot hold more characters than it
  /// has bytes, so overlapping pieces that would multiply the text are
  /// rejected).
  static PieceTable parse(
    Uint8List table,
    FcLcb clx,
    Uint8List word, {
    int? maxChars,
  }) {
    final cap = maxChars ?? word.length;
    if (clx.lcb == 0 || clx.fc + clx.lcb > table.length) {
      throw const CorruptDocumentError(
        'The piece table lies outside the file.',
      );
    }
    final d = ByteData.sublistView(table);
    var pos = clx.fc;
    final end = clx.fc + clx.lcb;
    final prcs = <Uint8List>[];
    int? plcStart;
    var plcLen = 0;
    while (pos < end) {
      final t = table[pos];
      if (t == 0x01) {
        if (pos + 3 > end) break;
        final cb = d.getUint16(pos + 1, Endian.little);
        if (pos + 3 + cb > end) {
          throw const CorruptDocumentError('Damaged piece table (Prc).');
        }
        prcs.add(Uint8List.sublistView(table, pos + 3, pos + 3 + cb));
        pos += 3 + cb;
      } else if (t == 0x02) {
        if (pos + 5 > end) break;
        plcLen = d.getUint32(pos + 1, Endian.little);
        plcStart = pos + 5;
        if (plcStart + plcLen > end) {
          throw const CorruptDocumentError('Damaged piece table (PlcPcd).');
        }
        break;
      } else {
        throw const CorruptDocumentError('Damaged piece table (CLX).');
      }
    }
    if (plcStart == null || plcLen < 4 || (plcLen - 4) % 12 != 0) {
      throw const CorruptDocumentError('The piece table is missing.');
    }
    final n = (plcLen - 4) ~/ 12;
    final pcdBase = plcStart + (n + 1) * 4;
    final cps = <int>[
      for (var i = 0; i <= n; i++) d.getUint32(plcStart + i * 4, Endian.little),
    ];
    for (var i = 0; i < n; i++) {
      if (cps[i + 1] < cps[i]) {
        throw const CorruptDocumentError('Piece table positions go backwards.');
      }
    }
    final total = cps[n];
    if (n > 0 && cps[0] != 0) {
      throw const CorruptDocumentError('The piece table does not start at 0.');
    }
    if (total > cap) {
      throw const CorruptDocumentError(
        'The piece table claims more text than the file holds.',
      );
    }
    final text = Uint16List(total);
    final pieces = <Piece>[];
    for (var i = 0; i < n; i++) {
      final a = cps[i], b = cps[i + 1];
      if (a == b) continue;
      final p = pcdBase + i * 8;
      final fcRaw = d.getUint32(p + 2, Endian.little);
      final prm = d.getUint16(p + 6, Endian.little);
      final compressed = fcRaw & 0x40000000 != 0;
      final fc = fcRaw & 0x3FFFFFFF;
      final byteOffset = compressed ? fc ~/ 2 : fc;
      final piece = Piece(
        cpStart: a,
        cpEnd: b,
        fcByte: byteOffset,
        compressed: compressed,
        prm: prm,
      );
      if (piece.fcEnd > word.length) {
        throw const CorruptDocumentError(
          'A text piece lies outside the WordDocument stream.',
        );
      }
      if (compressed) {
        for (var k = 0; k < piece.length; k++) {
          text[a + k] = _cp1252Unit(word[byteOffset + k]);
        }
      } else {
        for (var k = 0; k < piece.length; k++) {
          final o = byteOffset + k * 2;
          text[a + k] = word[o] | (word[o + 1] << 8);
        }
      }
      pieces.add(piece);
    }
    return PieceTable._(pieces, text, prcs);
  }

  /// Index of the piece that holds [cp], or -1.
  int pieceIndexOf(int cp) {
    var lo = 0, hi = pieces.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final p = pieces[mid];
      if (cp < p.cpStart) {
        hi = mid - 1;
      } else if (cp >= p.cpEnd) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return -1;
  }

  /// The file offset of character [cp], or null when no piece holds it.
  int? fcOf(int cp) {
    final i = pieceIndexOf(cp);
    if (i < 0) return null;
    final p = pieces[i];
    return p.fcByte + (cp - p.cpStart) * p.bytesPerChar;
  }

  /// The text of [startCp]..[endCp) (clamped to the document).
  String slice(int startCp, int endCp) {
    final a = startCp < 0 ? 0 : startCp;
    final b = endCp > text.length ? text.length : endCp;
    if (b <= a) return '';
    return String.fromCharCodes(text, a, b);
  }

  /// The `grpprl` of a piece's `Prm`, or null when it has none the reader
  /// can apply. `prm1` (bit 0 set) indexes the CLX `Prc` array.
  Uint8List? prmGrpprl(Piece piece) {
    final prm = piece.prm;
    if (prm == 0) return null;
    if (prm & 1 != 0) {
      final i = prm >> 1;
      return i < prcs.length ? prcs[i] : null;
    }
    // A prm0 (one sprm with a one byte operand) is not decoded: it is
    // rare and its index table is not needed for the text.
    return null;
  }
}

/// The Unicode value of a compressed (8-bit) character: Windows-1252 for the
/// 0x80-0x9F range, the identity elsewhere ([MS-DOC] 2.4.1 table).
int _cp1252Unit(int b) {
  if (b < 0x80 || b > 0x9F) return b;
  return _high[b - 0x80];
}

const List<int> _high = [
  0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, //
  0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
  0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
];
