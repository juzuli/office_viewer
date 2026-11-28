import 'biff_reader.dart';

/// The result of reading a shared string table.
class SstResult {
  const SstResult(this.strings, this.declaredUnique, {this.truncated = false});

  /// The decoded strings in table order (plain text; formatting runs and
  /// phonetic data are skipped).
  final List<String> strings;

  /// `cstUnique` from the record header.
  final int declaredUnique;

  /// The record ended (or was damaged) before [declaredUnique] strings.
  final bool truncated;
}

/// Reads an `SST` record ([MS-XLS] 2.4.265), including strings split across
/// `CONTINUE` records.
///
/// Each string is `cch` (2), flags (1: bit0 UTF-16, bit2 phonetic data, bit3
/// rich text), `cRun` (2, if rich), `cbExtRst` (4, if phonetic), the
/// characters, `4 * cRun` bytes of formatting runs and `cbExtRst` bytes of
/// phonetic data. A `CONTINUE` boundary inside the characters repeats a flags
/// byte at the start of the continuation; a boundary anywhere else does not.
/// The declared counts are untrusted: reading stops at the data end.
SstResult parseSst(BiffRecord record) {
  final cur = BiffCursor.of(record);
  final strings = <String>[];
  int unique;
  try {
    cur.u32(); // cstTotal
    unique = cur.u32();
  } on RangeError {
    return const SstResult([], 0, truncated: true);
  }
  var truncated = false;
  while (strings.length < unique) {
    if (cur.atEnd) {
      truncated = true;
      break;
    }
    try {
      final cch = cur.u16();
      final flags = cur.u8();
      final rich = (flags & 0x08) != 0;
      final ext = (flags & 0x04) != 0;
      final runs = rich ? cur.u16() : 0;
      final extSize = ext ? cur.u32() : 0;
      final text = cur.readChars(cch, (flags & 1) != 0);
      if (runs > 0) cur.skip(runs * 4);
      if (extSize > 0) cur.skip(extSize);
      strings.add(text);
    } on RangeError {
      truncated = true;
      break;
    }
  }
  return SstResult(strings, unique, truncated: truncated);
}
