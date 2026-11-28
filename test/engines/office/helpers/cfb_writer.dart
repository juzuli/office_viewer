import 'dart:typed_data';

const _free = 0xFFFFFFFF;
const _end = 0xFFFFFFFE;
const _fatSect = 0xFFFFFFFD;

/// Tiny CFB (v3, 512-byte sectors) writer for tests: one FAT sector, a chained
/// directory, no stream data. Entries: `(name, type)` with type 1 storage,
/// 2 stream; the Root Entry (type 5) is emitted first.
///
/// [loopDirectory] makes the directory chain point back at itself.
Uint8List buildCfb(List<(String, int)> entries, {bool loopDirectory = false}) {
  final all = <(String, int)>[('Root Entry', 5), ...entries];
  final dirSectors = (all.length + 3) ~/ 4;
  final totalSectors = 1 + dirSectors; // FAT + directory
  final out = ByteData(512 + totalSectors * 512);
  final b = out.buffer.asUint8List();

  b.setRange(0, 8, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);
  out.setUint16(24, 0x003E, Endian.little); // minor
  out.setUint16(26, 3, Endian.little); // major
  out.setUint16(28, 0xFFFE, Endian.little);
  out.setUint16(30, 9, Endian.little); // 512-byte sectors
  out.setUint16(32, 6, Endian.little); // 64-byte mini sectors
  out.setUint32(44, 1, Endian.little); // FAT sectors
  out.setUint32(48, 1, Endian.little); // first directory sector
  out.setUint32(56, 4096, Endian.little); // mini stream cutoff
  out.setUint32(60, _end, Endian.little); // first mini FAT
  out.setUint32(68, _end, Endian.little); // first DIFAT
  for (var i = 0; i < 109; i++) {
    out.setUint32(76 + i * 4, i == 0 ? 0 : _free, Endian.little);
  }

  // Sector 0: FAT.
  const fatBase = 512;
  for (var i = 0; i < 128; i++) {
    out.setUint32(fatBase + i * 4, _free, Endian.little);
  }
  out.setUint32(fatBase, _fatSect, Endian.little);
  for (var i = 0; i < dirSectors; i++) {
    final sid = 1 + i;
    final next = loopDirectory ? sid : (i == dirSectors - 1 ? _end : sid + 1);
    out.setUint32(fatBase + sid * 4, next, Endian.little);
  }

  // Directory sectors.
  const dirEntry = 128;
  for (var i = 0; i < 4 * dirSectors; i++) {
    final base = 512 + 512 + i * dirEntry;
    if (i >= all.length) {
      // unused entry: type 0 (free), name length 0
      continue;
    }
    final (name, type) = all[i];
    final units = name.codeUnits;
    for (var c = 0; c < units.length; c++) {
      out.setUint16(base + c * 2, units[c], Endian.little);
    }
    out.setUint16(base + 64, (units.length + 1) * 2, Endian.little);
    out.setUint8(base + 66, type);
    out.setUint32(base + 68, _free, Endian.little); // left sibling
    out.setUint32(base + 72, _free, Endian.little); // right sibling
    out.setUint32(base + 76, _free, Endian.little); // child
  }
  return Uint8List.fromList(b);
}
