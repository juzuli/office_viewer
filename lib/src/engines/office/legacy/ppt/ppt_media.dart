import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

import '../../container/zip_index.dart';
import '../../limits.dart';

/// Packs [files] (path to bytes) into an uncompressed zip.
///
/// The PPTX pipeline reads pictures lazily through a [ZipIndex]; a legacy
/// presentation has none, so its BLIPs are wrapped in an in-memory zip of
/// `ppt/media/imageN.ext` parts that the unchanged `ImageStore` resolves.
/// Entries are stored, never deflated.
Uint8List buildStoredZip(Map<String, Uint8List> files) {
  final out = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  var offset = 0;
  void u16(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
  void u32(BytesBuilder b, int v) =>
      b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
  for (final e in files.entries) {
    final name = utf8.encode(e.key);
    final data = e.value;
    final crc = getCrc32(data);
    // Local file header.
    u32(out, 0x04034b50);
    u16(out, 20);
    u16(out, 0x0800);
    u16(out, 0);
    u16(out, 0);
    u16(out, 0x21);
    u32(out, crc);
    u32(out, data.length);
    u32(out, data.length);
    u16(out, name.length);
    u16(out, 0);
    out.add(name);
    out.add(data);
    // Central directory record.
    u32(central, 0x02014b50);
    u16(central, 20);
    u16(central, 20);
    u16(central, 0x0800);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0x21);
    u32(central, crc);
    u32(central, data.length);
    u32(central, data.length);
    u16(central, name.length);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u32(central, 0);
    u32(central, offset);
    central.add(name);
    offset += 30 + name.length + data.length;
  }
  final cd = central.takeBytes();
  out.add(cd);
  u32(out, 0x06054b50);
  u16(out, 0);
  u16(out, 0);
  u16(out, files.length);
  u16(out, files.length);
  u32(out, cd.length);
  u32(out, offset);
  u16(out, 0);
  return out.takeBytes();
}

/// A [ZipIndex] over [files], or an empty one when there are none.
ZipIndex mediaZipIndex(
  Map<String, Uint8List> files, {
  ResourceLimits limits = ResourceLimits.defaults,
}) {
  if (files.isEmpty) return ZipIndex.empty(limits: limits);
  return ZipIndex.parse(buildStoredZip(files), limits: limits);
}
