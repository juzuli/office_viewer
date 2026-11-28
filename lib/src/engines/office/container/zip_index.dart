import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:meta/meta.dart';

import '../../../errors.dart';
import '../limits.dart';

/// One central-directory record.
class ZipEntryInfo {
  const ZipEntryInfo({
    required this.name,
    required this.method,
    required this.compressedSize,
    required this.size,
    required this.localHeaderOffset,
    required this.crc32,
  });

  /// The name as stored (not normalised).
  final String name;

  /// 0 = stored, 8 = deflate.
  final int method;
  final int compressedSize;

  /// The *declared* uncompressed size.
  final int size;
  final int localHeaderOffset;
  final int crc32;
}

/// A zip file read through its central directory only.
///
/// [ZipIndex.parse] never inflates anything. [read] inflates one entry on
/// demand, after checking the entry's declared size and compression ratio, and
/// stops inflating as soon as the output outgrows the declared size (a lying
/// header cannot balloon memory). The index holds [bytes] (no copy), so it is
/// cheap to rebuild on another isolate from the same buffer.
class ZipIndex {
  ZipIndex._(this.bytes, this.limits, this._entries, this.names);

  /// A zip with no entries, for documents that are not zip based (legacy
  /// binary files): every lookup misses.
  factory ZipIndex.empty({ResourceLimits limits = ResourceLimits.defaults}) =>
      ZipIndex._(Uint8List(0), limits, const {}, const []);

  /// The whole file.
  final Uint8List bytes;
  final ResourceLimits limits;
  final Map<String, ZipEntryInfo> _entries;

  /// Entry names as stored, in central-directory order (files only).
  final List<String> names;

  /// How many zips this isolate parsed (tests: "each zip is parsed once").
  @visibleForTesting
  static int parseCount = 0;

  int get length => _entries.length;

  /// Normalised lookup key: `\` to `/`, no leading `/`, lower case.
  static String normalize(String path) {
    var p = path.replaceAll('\\', '/');
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    return p.toLowerCase();
  }

  /// Parses the central directory of [bytes].
  ///
  /// Throws [CorruptDocumentError] when it is not a zip and
  /// [ResourceLimitError] when [limits] (`maxCompressedBytes`, `maxEntries`,
  /// `maxUncompressedBytes`, `maxCompressionRatio`) are exceeded.
  static ZipIndex parse(
    Uint8List bytes, {
    ResourceLimits limits = ResourceLimits.defaults,
    int? maxBytes,
  }) {
    parseCount++;
    final cap = maxBytes != null && maxBytes < limits.maxCompressedBytes
        ? maxBytes
        : limits.maxCompressedBytes;
    if (bytes.length > cap) {
      throw limitBreach('maxCompressedBytes', bytes.length, cap, 'The package');
    }
    final data = ByteData.sublistView(bytes);
    final eocd = _findEocd(bytes);
    if (eocd < 0) throw const CorruptDocumentError('Invalid ZIP package.');

    var count = data.getUint16(eocd + 10, Endian.little);
    var cdSize = data.getUint32(eocd + 12, Endian.little);
    var cdOffset = data.getUint32(eocd + 16, Endian.little);
    if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
      // ZIP64: the locator sits right before the EOCD.
      final loc = eocd - 20;
      if (loc >= 0 && data.getUint32(loc, Endian.little) == 0x07064b50) {
        final z64 = data.getUint64(loc + 8, Endian.little);
        if (z64 >= 0 &&
            z64 + 56 <= bytes.length &&
            data.getUint32(z64, Endian.little) == 0x06064b50) {
          count = data.getUint64(z64 + 32, Endian.little);
          cdSize = data.getUint64(z64 + 40, Endian.little);
          cdOffset = data.getUint64(z64 + 48, Endian.little);
        }
      }
    }
    if (count > limits.maxEntries) {
      throw limitBreach('maxEntries', count, limits.maxEntries, 'The package');
    }
    if (cdOffset + cdSize > bytes.length) {
      throw const CorruptDocumentError('Invalid ZIP central directory.');
    }

    final entries = <String, ZipEntryInfo>{};
    final names = <String>[];
    var pos = cdOffset;
    var declaredTotal = 0;
    for (var i = 0; i < count; i++) {
      if (pos + 46 > bytes.length ||
          data.getUint32(pos, Endian.little) != 0x02014b50) {
        throw const CorruptDocumentError('Invalid ZIP central directory.');
      }
      final flags = data.getUint16(pos + 8, Endian.little);
      final method = data.getUint16(pos + 10, Endian.little);
      final crc = data.getUint32(pos + 16, Endian.little);
      var csize = data.getUint32(pos + 20, Endian.little);
      var usize = data.getUint32(pos + 24, Endian.little);
      final nameLen = data.getUint16(pos + 28, Endian.little);
      final extraLen = data.getUint16(pos + 30, Endian.little);
      final commentLen = data.getUint16(pos + 32, Endian.little);
      var local = data.getUint32(pos + 42, Endian.little);
      final nameStart = pos + 46;
      final extraStart = nameStart + nameLen;
      if (extraStart + extraLen + commentLen > bytes.length) {
        throw const CorruptDocumentError('Invalid ZIP central directory.');
      }
      if (usize == 0xFFFFFFFF || csize == 0xFFFFFFFF || local == 0xFFFFFFFF) {
        var e = extraStart;
        final extraEnd = extraStart + extraLen;
        while (e + 4 <= extraEnd) {
          final id = data.getUint16(e, Endian.little);
          final sz = data.getUint16(e + 2, Endian.little);
          if (id == 0x0001) {
            var p = e + 4;
            if (usize == 0xFFFFFFFF && p + 8 <= extraEnd) {
              usize = data.getUint64(p, Endian.little);
              p += 8;
            }
            if (csize == 0xFFFFFFFF && p + 8 <= extraEnd) {
              csize = data.getUint64(p, Endian.little);
              p += 8;
            }
            if (local == 0xFFFFFFFF && p + 8 <= extraEnd) {
              local = data.getUint64(p, Endian.little);
            }
            break;
          }
          e += 4 + sz;
        }
      }
      final rawName = Uint8List.sublistView(bytes, nameStart, extraStart);
      final name = flags & 0x800 != 0
          ? utf8.decode(rawName, allowMalformed: true)
          : String.fromCharCodes(rawName);
      pos = extraStart + extraLen + commentLen;

      if (name.endsWith('/')) continue; // directory
      declaredTotal += usize;
      if (declaredTotal > limits.maxUncompressedBytes) {
        throw limitBreach(
          'maxUncompressedBytes',
          declaredTotal,
          limits.maxUncompressedBytes,
          'The uncompressed package',
        );
      }
      final key = normalize(name);
      // First entry wins (as most readers do); duplicates are ignored.
      if (entries.containsKey(key)) continue;
      entries[key] = ZipEntryInfo(
        name: name,
        method: method,
        compressedSize: csize,
        size: usize,
        localHeaderOffset: local,
        crc32: crc,
      );
      names.add(name);
    }
    if (bytes.isNotEmpty &&
        declaredTotal / bytes.length > limits.maxCompressionRatio) {
      throw limitBreach(
        'maxCompressionRatio',
        (declaredTotal / bytes.length).ceil(),
        limits.maxCompressionRatio,
        'The package compression ratio',
      );
    }
    return ZipIndex._(bytes, limits, entries, names);
  }

  bool contains(String path) => _entries.containsKey(normalize(path));

  ZipEntryInfo? info(String path) => _entries[normalize(path)];

  /// Declared uncompressed size of [path], or null.
  int? sizeOf(String path) => info(path)?.size;

  /// Inflates [path] (null when absent).
  ///
  /// Checks, **before inflating**, the entry's declared size against
  /// `maxUncompressedBytes` and its ratio against `maxCompressionRatio`.
  /// Throws [ResourceLimitError] on a breach and [CorruptDocumentError] on
  /// damaged data or a CRC mismatch.
  Uint8List? read(String path) {
    final e = _entries[normalize(path)];
    if (e == null) return null;
    return decodeEntry(e, _rawSlice(e), limits);
  }

  /// The compressed bytes of [path] (a view, no copy) and its record, for
  /// inflating elsewhere (another isolate) with [decodeEntry].
  (ZipEntryInfo, Uint8List)? rawEntry(String path) {
    final e = _entries[normalize(path)];
    if (e == null) return null;
    return (e, _rawSlice(e));
  }

  Uint8List _rawSlice(ZipEntryInfo e) {
    final data = ByteData.sublistView(bytes);
    final lh = e.localHeaderOffset;
    if (lh + 30 > bytes.length ||
        data.getUint32(lh, Endian.little) != 0x04034b50) {
      throw CorruptDocumentError('Bad local header for "${e.name}".');
    }
    final start =
        lh +
        30 +
        data.getUint16(lh + 26, Endian.little) +
        data.getUint16(lh + 28, Endian.little);
    final end = start + e.compressedSize;
    if (end > bytes.length) {
      throw CorruptDocumentError('Truncated zip entry "${e.name}".');
    }
    return Uint8List.sublistView(bytes, start, end);
  }

  /// Guards and inflates one entry from its compressed bytes [raw].
  ///
  /// The declared size and compression ratio are checked **before**
  /// inflating; inflation stops if the output outgrows the declared size.
  static Uint8List decodeEntry(
    ZipEntryInfo e,
    Uint8List raw,
    ResourceLimits limits,
  ) {
    if (e.size > limits.maxUncompressedBytes) {
      throw limitBreach(
        'maxUncompressedBytes',
        e.size,
        limits.maxUncompressedBytes,
        'Zip entry "${e.name}"',
      );
    }
    if (e.compressedSize > 0 &&
        e.size / e.compressedSize > limits.maxCompressionRatio) {
      throw limitBreach(
        'maxCompressionRatio',
        (e.size / e.compressedSize).ceil(),
        limits.maxCompressionRatio,
        'Zip entry "${e.name}" compression ratio',
      );
    }
    final Uint8List out;
    if (e.method == 0) {
      out = raw;
    } else if (e.method == 8) {
      out = _inflate(raw, e);
    } else {
      throw CorruptDocumentError(
        'Unsupported zip compression method ${e.method} for "${e.name}".',
      );
    }
    if (out.length != e.size) {
      throw CorruptDocumentError(
        'Zip entry "${e.name}" has ${out.length} bytes, header says ${e.size}.',
      );
    }
    if (e.crc32 != 0 && getCrc32(out) != e.crc32) {
      throw CorruptDocumentError('CRC mismatch in zip entry "${e.name}".');
    }
    return out;
  }

  static Uint8List _inflate(Uint8List raw, ZipEntryInfo e) {
    final sink = OutputMemoryStream(size: e.size > 0 ? e.size : null);
    try {
      final inflate = Inflate.lazy(InputMemoryStream(raw), output: sink);
      // Block by block, so a stream that outgrows its declared size is
      // stopped instead of filling memory.
      while (inflate.inflateBlock()) {
        if (sink.length > e.size) {
          throw CorruptDocumentError(
            'Zip entry "${e.name}" inflates past its declared size.',
          );
        }
      }
    } on ArchiveException catch (ex) {
      throw CorruptDocumentError('Cannot inflate "${e.name}": ${ex.message}');
    } on RangeError catch (ex) {
      throw CorruptDocumentError('Cannot inflate "${e.name}": $ex');
    }
    return sink.getBytes();
  }

  static int _findEocd(Uint8List b) {
    final min = b.length - 22;
    final lowest = min - 65535 < 0 ? 0 : min - 65535;
    for (var i = min; i >= lowest; i--) {
      if (b[i] == 0x50 &&
          b[i + 1] == 0x4B &&
          b[i + 2] == 0x05 &&
          b[i + 3] == 0x06) {
        return i;
      }
    }
    return -1;
  }
}
