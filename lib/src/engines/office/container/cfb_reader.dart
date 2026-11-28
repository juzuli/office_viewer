import 'dart:typed_data';

import '../../../errors.dart';
import '../../../support/web_safe_int.dart';
import '../limits.dart';

/// Compound File Binary (CFB, "OLE2") reader, implemented from [MS-CFB].
///
/// Shared by the legacy Office readers (XLS, DOC, PPT) and by the encrypted
/// OOXML check. A [CfbReader] holds the file bytes (no copy) plus three small
/// tables, all built and validated up front:
///
/// * the **FAT** (sector chains), gathered from the 109 header DIFAT slots and
///   any extra DIFAT sectors;
/// * the **directory**, flattened out of its red-black tree into
///   [entries] with case-insensitive path lookup ([find]);
/// * the mini FAT and mini stream, loaded on first use of a small stream.
///
/// Every sector id, chain and size from the file is untrusted: ids are range
/// checked, chain walks are bounded by the number of sectors in the file (so
/// a loop cannot spin), stream sizes are bounded by the file size and
/// directory sizes by [ResourceLimits.maxCfbEntries]. Failures are
/// [CorruptDocumentError] (damaged file) or [ResourceLimitError] (a cap was
/// exceeded); nothing else is thrown for bad input.
///
/// ```dart
/// final cfb = CfbReader.parse(bytes);
/// final workbook = cfb.find('Workbook');
/// if (workbook != null) {
///   final data = cfb.read(workbook, maxBytes: 64 << 20);
/// }
/// ```
///
/// Streams are read whole (`read` returns a fresh [Uint8List]); the reader
/// itself is immutable after [parse] apart from its lazy mini-stream cache, so
/// it is safe to keep for the duration of one open.
class CfbReader {
  CfbReader._(
    this._bytes,
    this._header,
    this._sectors,
    this._fat,
    this.entries,
    this._byPath,
    this._children,
  );

  final Uint8List _bytes;
  final _CfbHeader _header;

  /// Number of sectors in the file (the last one may be short).
  final int _sectors;
  final Uint32List _fat;
  final Map<String, CfbEntry> _byPath;
  final Map<int, List<CfbEntry>> _children;

  /// Every reachable directory entry in tree order, root first.
  final List<CfbEntry> entries;

  Uint32List? _miniFat;
  Uint8List? _miniStream;

  /// `3` (512-byte sectors) or `4` (4096-byte sectors).
  int get majorVersion => _header.majorVersion;

  /// Sector size in bytes (512 or 4096).
  int get sectorSize => _header.sectorSize;

  /// Streams smaller than this live in the mini stream.
  int get miniStreamCutoff => _header.cutoff;

  /// The root storage (`Root Entry`).
  CfbEntry get root => entries.first;

  /// The CFB magic number.
  static const List<int> signature = [
    0xD0,
    0xCF,
    0x11,
    0xE0,
    0xA1,
    0xB1,
    0x1A,
    0xE1,
  ];

  /// Whether [head] starts with the CFB signature.
  static bool hasSignature(Uint8List head) {
    if (head.length < 8) return false;
    for (var i = 0; i < 8; i++) {
      if (head[i] != signature[i]) return false;
    }
    return true;
  }

  /// Parses and validates the container structure of [bytes].
  ///
  /// Throws [CorruptDocumentError] when it is not a well-formed CFB (bad
  /// signature or geometry, truncated or out-of-range sectors, looping
  /// chains or directory) and [ResourceLimitError] when it holds more than
  /// [ResourceLimits.maxCfbEntries] directory entries.
  static CfbReader parse(
    Uint8List bytes, {
    ResourceLimits limits = ResourceLimits.defaults,
  }) {
    try {
      return _parse(bytes, limits);
    } on RangeError catch (e, st) {
      // Defence in depth: every access is bounds checked on purpose, but a
      // missed one must still surface as a typed error.
      throw CorruptDocumentError(
        'Malformed compound file.',
        cause: e,
        stackTrace: st,
      );
    }
  }

  /// [parse], or `null` when [bytes] is not a readable CFB. A
  /// [ResourceLimitError] is still thrown.
  static CfbReader? tryParse(
    Uint8List bytes, {
    ResourceLimits limits = ResourceLimits.defaults,
  }) {
    try {
      return parse(bytes, limits: limits);
    } on CorruptDocumentError {
      return null;
    }
  }

  /// The entry at [path] (`/`-separated, relative to the root storage,
  /// case-insensitive), or `null`. `''` is the root.
  ///
  /// ```dart
  /// cfb.find('WordDocument');
  /// cfb.find('ObjectPool/_1234/Ole10Native');
  /// ```
  CfbEntry? find(String path) => _byPath[_normalizePath(path)];

  /// The direct children of a storage (or the root), in directory-tree order
  /// (shorter names first, then case-insensitive alphabetical, per [MS-CFB]).
  List<CfbEntry> children(CfbEntry storage) =>
      _children[storage.id] ?? const <CfbEntry>[];

  /// Reads the whole stream of [entry].
  ///
  /// [maxBytes] rejects streams declared larger than that with a
  /// [ResourceLimitError] *before* anything is read. A stream larger than the
  /// file itself is [CorruptDocumentError].
  Uint8List read(CfbEntry entry, {int? maxBytes}) {
    if (!entry.isStream) {
      throw ArgumentError.value(entry.path, 'entry', 'is not a stream');
    }
    final size = entry.size;
    if (maxBytes != null && size > maxBytes) {
      throw limitBreach(
        'maxBytes',
        size,
        maxBytes,
        'CFB stream "${entry.name}"',
      );
    }
    if (size > _bytes.length) {
      throw CorruptDocumentError(
        'CFB stream "${entry.name}" is larger than the file '
        '($size > ${_bytes.length}).',
      );
    }
    if (size == 0) return Uint8List(0);
    try {
      return size < _header.cutoff
          ? _readMini(entry.startSector, size, entry.name)
          : _readRegular(entry.startSector, size, entry.name);
    } on RangeError catch (e, st) {
      throw CorruptDocumentError(
        'CFB stream "${entry.name}" is unreadable.',
        cause: e,
        stackTrace: st,
      );
    }
  }

  /// [find] then [read]; `null` when there is no such stream.
  Uint8List? readStream(String path, {int? maxBytes}) {
    final e = find(path);
    if (e == null || !e.isStream) return null;
    return read(e, maxBytes: maxBytes);
  }

  /// What this container holds, judged by its root stream and storage names.
  CfbKind get kind => _classify(this);

  // ---- parsing --------------------------------------------------------

  static CfbReader _parse(Uint8List bytes, ResourceLimits limits) {
    final h = _CfbHeader.read(bytes);
    final ss = h.sectorSize;
    // The last sector may be short (some writers omit trailing padding); it
    // reads as zero-filled.
    final sectorCount = bytes.length <= ss
        ? 0
        : (bytes.length - ss + ss - 1) ~/ ss;
    if (sectorCount == 0) {
      throw const CorruptDocumentError('Compound file has no sectors.');
    }
    final data = ByteData.sublistView(bytes);
    int offsetOf(int sid) => (sid + 1) * ss;
    bool valid(int sid) => sid >= 0 && sid < sectorCount;

    // 1. FAT sector ids: 109 header slots, then the DIFAT chain.
    final fatSectors = <int>[];
    void addFat(int sid) {
      if (sid == _free || sid > _maxRegular) return;
      if (!valid(sid)) {
        throw CorruptDocumentError('FAT sector $sid is out of range.');
      }
      fatSectors.add(sid);
    }

    for (var i = 0; i < 109; i++) {
      addFat(data.getUint32(76 + i * 4, Endian.little));
    }
    var difat = h.firstDifat;
    final perDifat = ss ~/ 4 - 1;
    final seenDifat = <int>{};
    var difatRead = 0;
    while (difat <= _maxRegular && difatRead < h.difatCount) {
      if (!valid(difat)) {
        throw CorruptDocumentError('DIFAT sector $difat is out of range.');
      }
      if (!seenDifat.add(difat)) {
        throw const CorruptDocumentError('DIFAT chain loops.');
      }
      final base = offsetOf(difat);
      for (var i = 0; i < perDifat; i++) {
        addFat(_u32(data, base + i * 4));
      }
      difat = _u32(data, base + perDifat * 4);
      difatRead++;
    }
    if (fatSectors.isEmpty) {
      throw const CorruptDocumentError('Compound file has no FAT.');
    }
    if (fatSectors.length > sectorCount) {
      throw const CorruptDocumentError('More FAT sectors than sectors.');
    }

    // 2. The FAT itself.
    final perFat = ss ~/ 4;
    final fat = Uint32List(fatSectors.length * perFat);
    for (var f = 0; f < fatSectors.length; f++) {
      final base = offsetOf(fatSectors[f]);
      for (var i = 0; i < perFat; i++) {
        fat[f * perFat + i] = _u32(data, base + i * 4);
      }
    }

    // 3. Directory sectors.
    final dirChain = _walk(fat, h.firstDirSector, sectorCount, 'directory');
    final dirBytes = Uint8List(dirChain.length * ss);
    for (var i = 0; i < dirChain.length; i++) {
      _copySector(bytes, offsetOf(dirChain[i]), ss, dirBytes, i * ss);
    }
    final flat = _readDirectory(dirBytes, limits);
    final built = _flatten(flat, h.majorVersion == 4);

    return CfbReader._(
      bytes,
      h,
      sectorCount,
      fat,
      built.entries,
      built.byPath,
      built.children,
    );
  }

  /// Follows a chain from [start], at most [maxLen] links.
  static List<int> _walk(Uint32List fat, int start, int maxLen, String what) {
    final out = <int>[];
    var sid = start;
    while (sid != _endOfChain) {
      if (sid > _maxRegular || sid >= maxLen) {
        throw CorruptDocumentError('Bad sector $sid in the $what chain.');
      }
      if (out.length >= maxLen) {
        throw CorruptDocumentError('The $what chain loops.');
      }
      out.add(sid);
      if (sid >= fat.length) {
        throw CorruptDocumentError('Sector $sid is outside the FAT.');
      }
      sid = fat[sid];
    }
    return out;
  }

  static void _copySector(
    Uint8List src,
    int srcOffset,
    int ss,
    Uint8List dst,
    int dstOffset,
  ) {
    if (srcOffset >= src.length) return; // reads as zeros
    final end = srcOffset + ss > src.length ? src.length : srcOffset + ss;
    dst.setRange(dstOffset, dstOffset + (end - srcOffset), src, srcOffset);
  }

  static List<_RawEntry?> _readDirectory(Uint8List dir, ResourceLimits limits) {
    final count = dir.length ~/ 128;
    final data = ByteData.sublistView(dir);
    final out = List<_RawEntry?>.filled(count, null);
    var used = 0;
    for (var i = 0; i < count; i++) {
      final base = i * 128;
      final type = dir[base + 66];
      if (type == 0) continue; // unallocated
      if (type != 1 && type != 2 && type != 5) {
        throw CorruptDocumentError('Directory entry $i has type $type.');
      }
      used++;
      if (used > limits.maxCfbEntries) {
        throw limitBreach(
          'maxCfbEntries',
          used,
          limits.maxCfbEntries,
          'The compound file directory',
        );
      }
      final nameLen = data.getUint16(base + 64, Endian.little);
      if (nameLen < 2 || nameLen > 64) {
        throw CorruptDocumentError('Directory entry $i has a bad name size.');
      }
      final units = <int>[];
      for (var c = 0; c < (nameLen - 2) ~/ 2; c++) {
        final u = data.getUint16(base + c * 2, Endian.little);
        if (u == 0) break;
        units.add(u);
      }
      final lo = data.getUint32(base + 120, Endian.little);
      out[i] = _RawEntry(
        name: String.fromCharCodes(units),
        type: type,
        left: data.getUint32(base + 68, Endian.little),
        right: data.getUint32(base + 72, Endian.little),
        child: data.getUint32(base + 76, Endian.little),
        start: data.getUint32(base + 116, Endian.little),
        size: lo,
        sizeHigh: data.getUint32(base + 124, Endian.little),
      );
    }
    final root = out.isEmpty ? null : out[0];
    if (root == null || root.type != 5) {
      throw const CorruptDocumentError('Compound file has no root entry.');
    }
    return out;
  }

  static _Built _flatten(List<_RawEntry?> raw, bool v4) {
    final entries = <CfbEntry>[];
    final byPath = <String, CfbEntry>{};
    final children = <int, List<CfbEntry>>{};
    final visited = <int>{0};

    CfbEntry make(int id, String parentPath) {
      final r = raw[id]!;
      final path = parentPath.isEmpty ? r.name : '$parentPath/${r.name}';
      final e = CfbEntry._(
        id: id,
        name: r.name,
        path: id == 0 ? '' : path,
        type: r.type == 5
            ? CfbEntryType.root
            : r.type == 1
            ? CfbEntryType.storage
            : CfbEntryType.stream,
        // Version 3 files ignore the high half of the size; in version 4 a
        // size beyond 2^31 can never fit in the file, so it reads as corrupt.
        size: v4 && r.sizeHigh != 0 ? maxSafeInteger : r.size,
        startSector: r.start,
      );
      entries.add(e);
      byPath.putIfAbsent(_normalizePath(e.path), () => e);
      return e;
    }

    // Iterative: a storage's siblings are walked in-order (left, node,
    // right) and its children are pushed as a new level, so depth is bounded
    // by the entry count and nothing recurses.
    make(0, '');
    final work = <(int storageId, String path)>[(0, '')];
    while (work.isNotEmpty) {
      final (storageId, parentPath) = work.removeLast();
      final childId = raw[storageId]!.child;
      if (childId == _noStream) continue;
      final siblings = <int>[];
      final stack = <int>[];
      var cur = childId;
      while (cur != _noStream || stack.isNotEmpty) {
        while (cur != _noStream) {
          if (cur >= raw.length || raw[cur] == null) {
            throw CorruptDocumentError('Directory link to entry $cur is bad.');
          }
          if (!visited.add(cur)) {
            throw const CorruptDocumentError('Directory tree loops.');
          }
          stack.add(cur);
          cur = raw[cur]!.left;
        }
        final id = stack.removeLast();
        siblings.add(id);
        cur = raw[id]!.right;
      }
      final list = <CfbEntry>[];
      for (final id in siblings) {
        final e = make(id, parentPath);
        list.add(e);
        if (e.type == CfbEntryType.storage) {
          work.add((id, e.path));
        }
      }
      children[storageId] = list;
    }

    // Containers whose root has no child link at all but do hold entries
    // (hand-built or damaged writers): attach every entry to the root so
    // streams can still be found by name.
    if (raw[0]!.child == _noStream) {
      final flatList = <CfbEntry>[];
      for (var i = 1; i < raw.length; i++) {
        if (raw[i] != null && visited.add(i)) {
          final e = make(i, '');
          flatList.add(e);
        }
      }
      if (flatList.isNotEmpty) children[0] = flatList;
    }

    return _Built(entries, byPath, children);
  }

  // ---- stream access --------------------------------------------------

  Uint8List _readRegular(int start, int size, String name) {
    final ss = _header.sectorSize;
    final need = (size + ss - 1) ~/ ss;
    final out = Uint8List(size);
    var sid = start;
    var n = 0;
    final seen = Uint8List(_sectors);
    while (n < need) {
      if (sid > _maxRegular || sid >= _sectors || sid >= _fat.length) {
        throw CorruptDocumentError(
          'CFB stream "$name" runs into a bad sector ($sid).',
        );
      }
      if (seen[sid] != 0) {
        throw CorruptDocumentError('CFB stream "$name" has a looping chain.');
      }
      seen[sid] = 1;
      final dst = n * ss;
      final len = size - dst < ss ? size - dst : ss;
      final off = (sid + 1) * ss;
      if (off + len > _bytes.length) {
        // Short last sector: the available part, zero-filled after.
        final avail = _bytes.length - off;
        if (avail > 0) out.setRange(dst, dst + avail, _bytes, off);
      } else {
        out.setRange(dst, dst + len, _bytes, off);
      }
      n++;
      sid = _fat[sid];
    }
    if (n < need) {
      throw CorruptDocumentError('CFB stream "$name" is truncated.');
    }
    return out;
  }

  Uint8List _readMini(int start, int size, String name) {
    final mini = _loadMini();
    final miniFat = _miniFat!;
    const ms = 64;
    final miniCount = mini.length ~/ ms;
    final need = (size + ms - 1) ~/ ms;
    final out = Uint8List(size);
    var sid = start;
    var n = 0;
    final seen = Uint8List(miniCount);
    while (n < need) {
      if (sid > _maxRegular || sid >= miniCount || sid >= miniFat.length) {
        throw CorruptDocumentError(
          'CFB stream "$name" runs into a bad mini sector ($sid).',
        );
      }
      if (seen[sid] != 0) {
        throw CorruptDocumentError('CFB stream "$name" has a looping chain.');
      }
      seen[sid] = 1;
      final dst = n * ms;
      final len = size - dst < ms ? size - dst : ms;
      out.setRange(dst, dst + len, mini, sid * ms);
      n++;
      sid = miniFat[sid];
    }
    return out;
  }

  Uint8List _loadMini() {
    final cached = _miniStream;
    if (cached != null) return cached;
    final rootEntry = root;
    // Mini FAT.
    final ss = _header.sectorSize;
    Uint32List miniFat;
    if (_header.firstMiniFat == _endOfChain || _header.miniFatCount == 0) {
      miniFat = Uint32List(0);
    } else {
      final chain = _walk(_fat, _header.firstMiniFat, _sectors, 'mini FAT');
      miniFat = Uint32List(chain.length * (ss ~/ 4));
      final data = ByteData.sublistView(_bytes);
      for (var c = 0; c < chain.length; c++) {
        final base = (chain[c] + 1) * ss;
        for (var i = 0; i < ss ~/ 4; i++) {
          final o = base + i * 4;
          if (o + 4 <= _bytes.length) {
            miniFat[c * (ss ~/ 4) + i] = data.getUint32(o, Endian.little);
          } else {
            miniFat[c * (ss ~/ 4) + i] = _free;
          }
        }
      }
    }
    // Mini stream container: the root entry's regular chain.
    final size = rootEntry.size;
    if (size > _bytes.length) {
      throw CorruptDocumentError(
        'The mini stream is larger than the file ($size > ${_bytes.length}).',
      );
    }
    final mini = size == 0
        ? Uint8List(0)
        : _readRegular(rootEntry.startSector, size, 'mini stream');
    _miniFat = miniFat;
    return _miniStream = mini;
  }

  // ---- helpers --------------------------------------------------------

  static int _u32(ByteData d, int offset) {
    if (offset < 0 || offset + 4 > d.lengthInBytes) {
      // A short final sector: missing bytes read as FREE.
      return _free;
    }
    return d.getUint32(offset, Endian.little);
  }

  static String _normalizePath(String path) {
    var p = path;
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    if (p == 'Root Entry') return '';
    return p.toUpperCase();
  }
}

const int _free = 0xFFFFFFFF;
const int _endOfChain = 0xFFFFFFFE;
const int _maxRegular = 0xFFFFFFFA;
const int _noStream = 0xFFFFFFFF;

class _CfbHeader {
  _CfbHeader({
    required this.majorVersion,
    required this.sectorSize,
    required this.firstDirSector,
    required this.cutoff,
    required this.firstMiniFat,
    required this.miniFatCount,
    required this.firstDifat,
    required this.difatCount,
  });

  final int majorVersion;
  final int sectorSize;
  final int firstDirSector;
  final int cutoff;
  final int firstMiniFat;
  final int miniFatCount;
  final int firstDifat;
  final int difatCount;

  static _CfbHeader read(Uint8List bytes) {
    if (bytes.length < 512) {
      throw const CorruptDocumentError('Compound file header is truncated.');
    }
    if (!CfbReader.hasSignature(bytes)) {
      throw const CorruptDocumentError('Not a compound file (bad signature).');
    }
    final d = ByteData.sublistView(bytes);
    final major = d.getUint16(26, Endian.little);
    if (d.getUint16(28, Endian.little) != 0xFFFE) {
      throw const CorruptDocumentError('Compound file byte order is bad.');
    }
    final shift = d.getUint16(30, Endian.little);
    // [MS-CFB]: version 3 uses 512-byte sectors, version 4 uses 4096-byte.
    // Geometry is taken from the shift; the pair must be consistent.
    if (!((major == 3 && shift == 9) || (major == 4 && shift == 12))) {
      throw CorruptDocumentError(
        'Unsupported compound file geometry (v$major, shift $shift).',
      );
    }
    if (d.getUint16(32, Endian.little) != 6) {
      throw const CorruptDocumentError('Mini sector size is not 64 bytes.');
    }
    if (bytes.length < (1 << shift)) {
      throw const CorruptDocumentError('Compound file header is truncated.');
    }
    var cutoff = d.getUint32(56, Endian.little);
    if (cutoff == 0 || cutoff > (1 << 20)) cutoff = 4096;
    return _CfbHeader(
      majorVersion: major,
      sectorSize: 1 << shift,
      firstDirSector: d.getUint32(48, Endian.little),
      cutoff: cutoff,
      firstMiniFat: d.getUint32(60, Endian.little),
      miniFatCount: d.getUint32(64, Endian.little),
      firstDifat: d.getUint32(68, Endian.little),
      difatCount: d.getUint32(72, Endian.little),
    );
  }
}

class _RawEntry {
  _RawEntry({
    required this.name,
    required this.type,
    required this.left,
    required this.right,
    required this.child,
    required this.start,
    required this.size,
    required this.sizeHigh,
  });

  final String name;
  final int type;
  final int left, right, child;
  final int start;
  final int size;
  final int sizeHigh;
}

class _Built {
  _Built(this.entries, this.byPath, this.children);
  final List<CfbEntry> entries;
  final Map<String, CfbEntry> byPath;
  final Map<int, List<CfbEntry>> children;
}

/// The object type of a directory entry.
enum CfbEntryType { root, storage, stream }

/// One directory entry of a [CfbReader]: a storage (folder) or a stream
/// (file).
class CfbEntry {
  CfbEntry._({
    required this.id,
    required this.name,
    required this.path,
    required this.type,
    required this.size,
    required this.startSector,
  });

  /// Index in the directory array (0 is the root).
  final int id;

  /// The entry name as stored (case preserved, e.g. `\u0005SummaryInformation`).
  final String name;

  /// `/`-separated path from the root storage (`''` for the root itself).
  final String path;

  final CfbEntryType type;

  /// First sector of the stream (FAT or mini FAT chain).
  final int startSector;

  /// Stream size in bytes (for a storage: 0 or unused).
  final int size;

  bool get isStream => type == CfbEntryType.stream;
  bool get isStorage =>
      type == CfbEntryType.storage || type == CfbEntryType.root;

  @override
  String toString() => 'CfbEntry($path, $type, $size bytes)';
}

/// What a Compound File Binary container holds.
enum CfbKind {
  /// Password-protected OOXML ([MS-OFFCRYPTO]): `EncryptionInfo` plus
  /// `EncryptedPackage`.
  encryptedOoxml,

  /// Information Rights Management / DRM protected package
  /// (`\u0006DataSpaces` with a DRM transform, and no `EncryptionInfo`).
  rightsManaged,

  /// Word 97-2003 (`WordDocument` stream).
  word97,

  /// Excel (`Workbook` stream, or `Book` for Excel 5/95). Whether it is
  /// BIFF8 (97-2003) or older is decided by the XLS reader.
  excel97,

  /// PowerPoint 97-2003 (`PowerPoint Document` stream).
  powerPoint97,

  /// A valid container that is none of the above.
  unknown,
}

/// Classifies [bytes] as a [CfbKind] by the root entry names. Returns
/// [CfbKind.unknown] when [bytes] is not a readable compound file.
CfbKind sniffCfb(Uint8List bytes, {ResourceLimits? limits}) {
  try {
    return CfbReader.parse(
      bytes,
      limits: limits ?? ResourceLimits.defaults,
    ).kind;
  } on OfficeError {
    return CfbKind.unknown;
  }
}

CfbKind _classify(CfbReader cfb) {
  CfbEntry? top(String name) {
    final e = cfb.find(name);
    return e;
  }

  final hasInfo = top('EncryptionInfo')?.isStream ?? false;
  final hasPackage = top('EncryptedPackage')?.isStream ?? false;
  final dataSpaces = top('\u0006DataSpaces');
  if (dataSpaces != null && dataSpaces.isStorage) {
    // IRM packages carry a DRM transform; password encryption uses the
    // StrongEncryptionDataSpace transform.
    final drm =
        cfb.find('\u0006DataSpaces/TransformInfo/DRMEncryptedTransform') !=
            null ||
        cfb.find('\u0006DataSpaces/DataSpaceInfo/DRMDataSpace') != null;
    if (drm) return CfbKind.rightsManaged;
    if (!hasInfo) return CfbKind.rightsManaged;
  }
  if (hasInfo && hasPackage) return CfbKind.encryptedOoxml;
  if (top('WordDocument')?.isStream ?? false) return CfbKind.word97;
  if ((top('Workbook')?.isStream ?? false) ||
      (top('Book')?.isStream ?? false)) {
    return CfbKind.excel97;
  }
  if (top('PowerPoint Document')?.isStream ?? false) {
    return CfbKind.powerPoint97;
  }
  return CfbKind.unknown;
}
