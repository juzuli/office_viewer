import 'dart:typed_data';

import 'fib.dart';
import 'sprm.dart';

/// One section: its CP range and properties ([MS-DOC] 2.8.? `PlcfSed`,
/// 2.9.? `Sepx`).
class SectionInfo {
  SectionInfo(this.startCp, this.endCp, this.props);

  final int startCp;

  /// One past the section mark.
  final int endCp;
  final SectionProps props;
}

/// Reads `PlcfSed`: section boundaries (CPs) and the `Sed` entries whose
/// `fcSepx` points at a `Sepx` (2-byte size + `grpprl`) in the `WordDocument`
/// stream. A section without a `Sepx` (`fcSepx` = 0xFFFFFFFF) has the default
/// properties. [totalCp] caps the last section.
List<SectionInfo> parseSections(
  Uint8List word,
  Uint8List table,
  FcLcb plcfSed, {
  required int totalCp,
  SprmStats? stats,
}) {
  if (plcfSed.lcb < 16 ||
      plcfSed.fc + plcfSed.lcb > table.length ||
      (plcfSed.lcb - 4) % 16 != 0) {
    return [SectionInfo(0, totalCp, SectionProps())];
  }
  final d = ByteData.sublistView(table);
  final wd = ByteData.sublistView(word);
  final n = (plcfSed.lcb - 4) ~/ 16;
  final sedBase = plcfSed.fc + (n + 1) * 4;
  final out = <SectionInfo>[];
  for (var i = 0; i < n; i++) {
    final a = d.getUint32(plcfSed.fc + i * 4, Endian.little);
    var b = d.getUint32(plcfSed.fc + (i + 1) * 4, Endian.little);
    if (b > totalCp) b = totalCp;
    if (b < a) continue;
    final fcSepx = d.getUint32(sedBase + i * 12 + 2, Endian.little);
    final props = SectionProps();
    if (fcSepx != 0xFFFFFFFF && fcSepx + 2 <= word.length) {
      final cb = wd.getUint16(fcSepx, Endian.little);
      final end = fcSepx + 2 + cb;
      if (end <= word.length) {
        applySectionGrpprl(
          props,
          word,
          start: fcSepx + 2,
          end: end,
          stats: stats,
        );
      }
    }
    out.add(SectionInfo(a, b, props));
  }
  if (out.isEmpty) out.add(SectionInfo(0, totalCp, SectionProps()));
  return out;
}
