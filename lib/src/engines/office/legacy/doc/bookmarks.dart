import 'dart:typed_data';

import '../legacy_common.dart';
import 'fib.dart';

/// A bookmark: its name and the CP range it covers.
class Bookmark {
  const Bookmark(this.name, this.startCp, this.endCp);

  final String name;
  final int startCp;
  final int endCp;

  /// Names starting with `_` are Word's hidden bookmarks (`_Toc...`).
  bool get hidden => name.startsWith('_');
}

/// Reads the bookmarks: names from `SttbfBkmk`, start CPs from `PlcfBkf`
/// (whose `BKF.ibkl` selects an end CP in `PlcfBkl`).
List<Bookmark> parseBookmarks(
  Uint8List table,
  FcLcb names,
  FcLcb bkf,
  FcLcb bkl,
) {
  if (names.lcb < 6 || bkf.lcb < 4 || bkl.lcb < 4) return const [];
  if (names.fc + names.lcb > table.length ||
      bkf.fc + bkf.lcb > table.length ||
      bkl.fc + bkl.lcb > table.length) {
    return const [];
  }
  final d = ByteData.sublistView(table);
  // STTB: fExtend (0xFFFF), cData, cbExtra, then cch + UTF-16 per name.
  var pos = names.fc;
  final end = names.fc + names.lcb;
  if (d.getUint16(pos, Endian.little) != 0xFFFF) return const [];
  final count = d.getUint16(pos + 2, Endian.little);
  final cbExtra = d.getUint16(pos + 4, Endian.little);
  pos += 6;
  final list = <String>[];
  for (var i = 0; i < count; i++) {
    if (pos + 2 > end) break;
    final cch = d.getUint16(pos, Endian.little);
    pos += 2;
    if (pos + cch * 2 > end) break;
    list.add(decodeUtf16Le(table, pos, cch));
    pos += cch * 2 + cbExtra;
  }
  final nBkf = (bkf.lcb - 4) ~/ 8;
  // PlcfBkl holds the end CPs (n + 1 of them; some writers add per-entry
  // data after them, which is not needed here).
  final nBkl = nBkf + 1 < bkl.lcb ~/ 4 ? nBkf + 1 : bkl.lcb ~/ 4;
  final startBase = bkf.fc;
  final bkfData = bkf.fc + (nBkf + 1) * 4;
  final out = <Bookmark>[];
  for (var i = 0; i < nBkf && i < list.length; i++) {
    final start = d.getUint32(startBase + i * 4, Endian.little);
    final ibkl = d.getUint16(bkfData + i * 4, Endian.little);
    var endCp = start;
    if (ibkl < nBkl) {
      endCp = d.getUint32(bkl.fc + ibkl * 4, Endian.little);
    }
    out.add(Bookmark(list[i], start, endCp < start ? start : endCp));
  }
  return out;
}
