import 'dart:typed_data';

import '../../../../format.dart';

/// One directory entry of a Compound File Binary (OLE2) container.
class CfbDirectoryEntry {
  const CfbDirectoryEntry({required this.name, required this.type});

  final String name;

  /// MS-CFB object type: 1 storage, 2 stream, 5 root storage.
  final int type;

  bool get isStream => type == 2;
}

const _endOfChain = 0xFFFFFFFE;
const _maxRegularSector = 0xFFFFFFFA;
const _freeSector = 0xFFFFFFFF;
const _dirEntrySize = 128;
const _headerSize = 512;

/// Hard cap on directory entries read (guards hostile containers).
const _maxDirectoryEntries = 65536;

/// Hard cap on DIFAT sectors followed.
const _maxDifatSectors = 4096;

/// Reads only the directory of a CFB container (header, DIFAT/FAT, directory
/// chain). No stream content is read. Returns `null` when [bytes] is not a
/// well-formed CFB: truncated, bad geometry, out-of-range or looping chains.
///
/// All offsets are bounds-checked and every chain walk is loop-guarded, so
/// hostile input cannot hang or over-read.
List<CfbDirectoryEntry>? readCfbDirectory(Uint8List bytes) {
  try {
    return _read(bytes);
  } on RangeError {
    return null;
  }
}

List<CfbDirectoryEntry>? _read(Uint8List bytes) {
  if (bytes.length < _headerSize) return null;
  const magic = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != magic[i]) return null;
  }
  final data = ByteData.sublistView(bytes);
  final byteOrder = data.getUint16(28, Endian.little);
  if (byteOrder != 0xFFFE) return null;
  final sectorShift = data.getUint16(30, Endian.little);
  // Version 3 uses 512-byte sectors, version 4 uses 4096-byte sectors.
  if (sectorShift != 9 && sectorShift != 12) return null;
  final sectorSize = 1 << sectorShift;
  final totalSectors = (bytes.length - _headerSize) ~/ sectorSize;
  if (totalSectors <= 0) return null;

  final firstDirSector = data.getUint32(48, Endian.little);
  final difatCount = data.getUint32(72, Endian.little);
  final firstDifat = data.getUint32(68, Endian.little);

  int sectorOffset(int sid) => _headerSize + sid * sectorSize;
  bool validSector(int sid) => sid < totalSectors;

  // FAT sector ids: 109 in the header, the rest chained through DIFAT.
  final fatSectors = <int>[];
  for (var i = 0; i < 109; i++) {
    final sid = data.getUint32(76 + i * 4, Endian.little);
    if (sid == _freeSector || sid > _maxRegularSector) continue;
    if (!validSector(sid)) return null;
    fatSectors.add(sid);
  }
  var difat = firstDifat;
  final seenDifat = <int>{};
  final perDifat = sectorSize ~/ 4 - 1;
  var difatSeen = 0;
  while (difat <= _maxRegularSector &&
      difatSeen < difatCount &&
      difatSeen < _maxDifatSectors) {
    if (!validSector(difat) || !seenDifat.add(difat)) return null;
    final base = sectorOffset(difat);
    for (var i = 0; i < perDifat; i++) {
      final sid = data.getUint32(base + i * 4, Endian.little);
      if (sid == _freeSector || sid > _maxRegularSector) continue;
      if (!validSector(sid)) return null;
      fatSectors.add(sid);
    }
    difat = data.getUint32(base + perDifat * 4, Endian.little);
    difatSeen++;
  }
  if (fatSectors.isEmpty) return null;

  final entriesPerFat = sectorSize ~/ 4;
  int? fatNext(int sid) {
    final fatIndex = sid ~/ entriesPerFat;
    if (fatIndex >= fatSectors.length) return null;
    final offset =
        sectorOffset(fatSectors[fatIndex]) + (sid % entriesPerFat) * 4;
    return data.getUint32(offset, Endian.little);
  }

  final entries = <CfbDirectoryEntry>[];
  final seenDir = <int>{};
  var sid = firstDirSector;
  while (sid <= _maxRegularSector) {
    if (!validSector(sid) || !seenDir.add(sid)) return null; // range / loop
    final base = sectorOffset(sid);
    for (var off = 0; off + _dirEntrySize <= sectorSize; off += _dirEntrySize) {
      final e = base + off;
      final type = data.getUint8(e + 66);
      if (type != 1 && type != 2 && type != 5) continue;
      final nameBytes = data.getUint16(e + 64, Endian.little);
      if (nameBytes < 2 || nameBytes > 64 || nameBytes.isOdd) continue;
      final units = <int>[
        for (var i = 0; i < (nameBytes - 2) ~/ 2; i++)
          data.getUint16(e + i * 2, Endian.little),
      ];
      entries.add(
        CfbDirectoryEntry(name: String.fromCharCodes(units), type: type),
      );
      if (entries.length >= _maxDirectoryEntries) return entries;
    }
    final next = fatNext(sid);
    if (next == null) return null;
    if (next == _endOfChain) break;
    sid = next;
  }
  return entries;
}

/// True when the CFB holds the `EncryptionInfo` + `EncryptedPackage` streams of
/// a password-protected OOXML file ([MS-OFFCRYPTO]).
bool cfbHasEncryptedPackage(List<CfbDirectoryEntry> entries) {
  var info = false;
  var package = false;
  for (final e in entries) {
    if (!e.isStream) continue;
    final n = e.name.toLowerCase();
    if (n == 'encryptioninfo') info = true;
    if (n == 'encryptedpackage') package = true;
  }
  return info && package;
}

/// Which legacy binary Office format (Word 97-2003, Excel, PowerPoint) the
/// CFB directory describes, or null when it is none of them.
OfficeFormat? cfbLegacyFormat(List<CfbDirectoryEntry> entries) {
  for (final e in entries) {
    if (!e.isStream) continue;
    switch (e.name) {
      case 'WordDocument':
        return OfficeFormat.doc;
      case 'Workbook':
      case 'Book':
        return OfficeFormat.xls;
      case 'PowerPoint Document':
        return OfficeFormat.ppt;
    }
  }
  return null;
}
