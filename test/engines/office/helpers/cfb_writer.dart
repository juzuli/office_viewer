import 'dart:typed_data';

const _free = 0xFFFFFFFF;
const _end = 0xFFFFFFFE;
const _fatSect = 0xFFFFFFFD;
const _difSect = 0xFFFFFFFC;

/// A Compound File Binary writer for tests, implemented from [MS-CFB].
///
/// Builds a real container: header, FAT (with extra DIFAT sectors when more
/// than 109 FAT sectors are requested), mini FAT and mini stream for streams
/// under 4096 bytes, and a balanced directory tree.
///
/// [streams] maps a `/`-separated path (`Workbook`, `Storage/Stream`) to its
/// bytes; [storages] lists storages that hold no stream. [version] 4 uses
/// 4096-byte sectors. [extraFatSectors] pads the FAT with additional (all
/// free) FAT sectors, which is how a small file gets a DIFAT chain.
Uint8List buildCfbFile(
  Map<String, Uint8List> streams, {
  List<String> storages = const [],
  int version = 3,
  int extraFatSectors = 0,
  bool loopDirectory = false,
}) {
  final ss = version == 4 ? 4096 : 512;
  final epf = ss ~/ 4; // FAT entries per sector

  // ---- directory model -------------------------------------------------
  final root = _Node('Root Entry', 5);
  _Node dir(String path) {
    var cur = root;
    for (final part in path.split('/')) {
      var next = cur.children.where((c) => c.name == part).firstOrNull;
      if (next == null) {
        next = _Node(part, 1);
        cur.children.add(next);
      }
      cur = next;
    }
    return cur;
  }

  for (final s in storages) {
    dir(s);
  }
  for (final e in streams.entries) {
    final parts = e.key.split('/');
    final parent = parts.length == 1
        ? root
        : dir(parts.sublist(0, parts.length - 1).join('/'));
    parent.children.add(_Node(parts.last, 2, data: e.value));
  }

  // ---- small streams into the mini stream ------------------------------
  final miniData = BytesBuilder();
  final miniFat = <int>[];
  final regular = <_Node>[];
  final all = <_Node>[];
  void collect(_Node n) {
    all.add(n);
    n.children.sort(_siblingOrder);
    for (final c in n.children) {
      collect(c);
    }
  }

  collect(root);
  for (final n in all) {
    if (n.type != 2) continue;
    final d = n.data!;
    if (d.isEmpty) {
      n.start = _end;
    } else if (d.length < 4096) {
      final count = (d.length + 63) ~/ 64;
      n.start = miniFat.length;
      for (var i = 0; i < count; i++) {
        miniFat.add(i == count - 1 ? _end : miniFat.length + 1);
      }
      miniData.add(d);
      final pad = count * 64 - d.length;
      if (pad > 0) miniData.add(Uint8List(pad));
    } else {
      regular.add(n);
    }
  }

  // ---- regular sector allocation ---------------------------------------
  // Order: mini stream, mini FAT, directory, big streams, FAT, DIFAT.
  final alloc = <int>[]; // FAT entries of the data sectors
  final sectors = <Uint8List>[]; // payload of each data sector

  int addChain(Uint8List payload) {
    if (payload.isEmpty) return _end;
    final count = (payload.length + ss - 1) ~/ ss;
    final first = sectors.length;
    for (var i = 0; i < count; i++) {
      final chunk = Uint8List(ss);
      final from = i * ss;
      final to = from + ss > payload.length ? payload.length : from + ss;
      chunk.setRange(0, to - from, payload, from);
      sectors.add(chunk);
      alloc.add(i == count - 1 ? _end : first + i + 1);
    }
    return first;
  }

  final miniBytes = miniData.toBytes();
  final miniStart = addChain(miniBytes);
  root.start = miniStart;
  root.size = miniBytes.length;

  final miniFatBytes = ByteData(((miniFat.length * 4 + ss - 1) ~/ ss) * ss);
  for (var i = 0; i < miniFat.length; i++) {
    miniFatBytes.setUint32(i * 4, miniFat[i], Endian.little);
  }
  // Pad the mini FAT sector with FREE.
  for (var i = miniFat.length; i * 4 < miniFatBytes.lengthInBytes; i++) {
    miniFatBytes.setUint32(i * 4, _free, Endian.little);
  }
  final miniFatStart = miniFat.isEmpty
      ? _end
      : addChain(miniFatBytes.buffer.asUint8List());
  final miniFatSectors = miniFat.isEmpty ? 0 : miniFatBytes.lengthInBytes ~/ ss;

  for (final n in regular) {
    n.start = addChain(n.data!);
  }

  // Directory ids and tree links.
  for (var i = 0; i < all.length; i++) {
    all[i].id = i;
  }
  void link(_Node parent) {
    final kids = parent.children;
    if (kids.isEmpty) return;
    int build(int lo, int hi) {
      if (lo > hi) return _free;
      final mid = (lo + hi) ~/ 2;
      final n = kids[mid];
      n.left = build(lo, mid - 1);
      n.right = build(mid + 1, hi);
      return n.id;
    }

    parent.child = build(0, kids.length - 1);
    for (final k in kids) {
      link(k);
    }
  }

  link(root);

  final dirBytes = ByteData(((all.length * 128 + ss - 1) ~/ ss) * ss);
  for (var i = 0; i < dirBytes.lengthInBytes ~/ 128; i++) {
    final base = i * 128;
    if (i >= all.length) {
      // Unallocated entry: type 0 and NOSTREAM links.
      dirBytes.setUint32(base + 68, _free, Endian.little);
      dirBytes.setUint32(base + 72, _free, Endian.little);
      dirBytes.setUint32(base + 76, _free, Endian.little);
      continue;
    }
    final n = all[i];
    for (var c = 0; c < n.name.length; c++) {
      dirBytes.setUint16(base + c * 2, n.name.codeUnitAt(c), Endian.little);
    }
    dirBytes.setUint16(base + 64, (n.name.length + 1) * 2, Endian.little);
    dirBytes.setUint8(base + 66, n.type);
    dirBytes.setUint8(base + 67, 1); // black
    dirBytes.setUint32(base + 68, n.left, Endian.little);
    dirBytes.setUint32(base + 72, n.right, Endian.little);
    dirBytes.setUint32(base + 76, n.child, Endian.little);
    dirBytes.setUint32(base + 116, n.type == 1 ? 0 : n.start, Endian.little);
    dirBytes.setUint32(
      base + 120,
      n.type == 2 || n.type == 5 ? n.size : 0,
      Endian.little,
    );
  }
  final dirStart = addChain(dirBytes.buffer.asUint8List());
  final dirSectors = dirBytes.lengthInBytes ~/ ss;
  if (loopDirectory) alloc[dirStart] = dirStart;

  // ---- FAT / DIFAT sizing ----------------------------------------------
  var fatCount = 1;
  var difatCount = 0;
  while (true) {
    final total = sectors.length + fatCount + difatCount;
    var f = (total + epf - 1) ~/ epf;
    if (f < extraFatSectors) f = extraFatSectors;
    final d = f > 109 ? (f - 109 + epf - 2) ~/ (epf - 1) : 0;
    if (f == fatCount && d == difatCount) break;
    fatCount = f;
    difatCount = d;
  }
  final totalSectors = sectors.length + fatCount + difatCount;
  final fat = Uint32List(fatCount * epf)..fillRange(0, fatCount * epf, _free);
  for (var i = 0; i < alloc.length; i++) {
    fat[i] = alloc[i];
  }
  final fatIds = [for (var i = 0; i < fatCount; i++) sectors.length + i];
  for (final id in fatIds) {
    fat[id] = _fatSect;
  }
  final difatIds = [
    for (var i = 0; i < difatCount; i++) sectors.length + fatCount + i,
  ];
  for (final id in difatIds) {
    fat[id] = _difSect;
  }

  // ---- header ----------------------------------------------------------
  final out = Uint8List(ss + totalSectors * ss);
  final b = ByteData.sublistView(out);
  out.setRange(0, 8, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);
  b.setUint16(24, 0x003E, Endian.little);
  b.setUint16(26, version, Endian.little);
  b.setUint16(28, 0xFFFE, Endian.little);
  b.setUint16(30, version == 4 ? 12 : 9, Endian.little);
  b.setUint16(32, 6, Endian.little);
  if (version == 4) b.setUint32(40, dirSectors, Endian.little);
  b.setUint32(44, fatCount, Endian.little);
  b.setUint32(48, dirStart, Endian.little);
  b.setUint32(56, 4096, Endian.little);
  b.setUint32(60, miniFatStart, Endian.little);
  b.setUint32(64, miniFatSectors, Endian.little);
  b.setUint32(68, difatIds.isEmpty ? _end : difatIds.first, Endian.little);
  b.setUint32(72, difatCount, Endian.little);
  for (var i = 0; i < 109; i++) {
    b.setUint32(
      76 + i * 4,
      i < fatIds.length ? fatIds[i] : _free,
      Endian.little,
    );
  }

  int offsetOf(int sid) => (sid + 1) * ss;
  for (var i = 0; i < sectors.length; i++) {
    out.setRange(offsetOf(i), offsetOf(i) + ss, sectors[i]);
  }
  for (var f = 0; f < fatCount; f++) {
    for (var i = 0; i < epf; i++) {
      b.setUint32(offsetOf(fatIds[f]) + i * 4, fat[f * epf + i], Endian.little);
    }
  }
  // DIFAT sectors: ids 109.. of the FAT sector list, chained.
  for (var d = 0; d < difatCount; d++) {
    final base = offsetOf(difatIds[d]);
    for (var i = 0; i < epf - 1; i++) {
      final idx = 109 + d * (epf - 1) + i;
      b.setUint32(
        base + i * 4,
        idx < fatIds.length ? fatIds[idx] : _free,
        Endian.little,
      );
    }
    b.setUint32(
      base + (epf - 1) * 4,
      d + 1 < difatCount ? difatIds[d + 1] : _end,
      Endian.little,
    );
  }
  return out;
}

int _siblingOrder(_Node a, _Node b) {
  if (a.name.length != b.name.length) return a.name.length - b.name.length;
  return a.name.toUpperCase().compareTo(b.name.toUpperCase());
}

class _Node {
  _Node(this.name, this.type, {this.data}) : size = data?.length ?? 0;

  final String name;
  final int type; // 1 storage, 2 stream, 5 root
  final Uint8List? data;
  final children = <_Node>[];
  int size;
  int start = _end;
  int id = 0;
  int left = _free, right = _free, child = _free;
}

/// A container whose directory holds the given `(name, type)` entries as
/// empty streams / storages under the root (type 1 storage, 2 stream). Kept
/// for tests that only care about the directory.
///
/// [loopDirectory] makes the directory chain point back at itself.
Uint8List buildCfb(List<(String, int)> entries, {bool loopDirectory = false}) {
  final streams = <String, Uint8List>{};
  final storages = <String>[];
  for (final (name, type) in entries) {
    if (type == 2) {
      streams[name] = Uint8List(0);
    } else {
      storages.add(name);
    }
  }
  return buildCfbFile(
    streams,
    storages: storages,
    loopDirectory: loopDirectory,
  );
}
