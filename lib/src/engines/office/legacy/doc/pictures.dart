import 'dart:typed_data';

import '../odraw/odraw_blip.dart';
import '../odraw/odraw_records.dart';

/// An inline picture read from the `Data` stream.
class DocPicture {
  const DocPicture({
    required this.widthPt,
    required this.heightPt,
    this.bytes,
    this.extension,
    this.kind = 'bitmap',
  });

  final double widthPt;
  final double heightPt;

  /// The image file (PNG, JPEG, BMP, EMF or WMF) when it can be drawn.
  final Uint8List? bytes;

  /// `png`, `jpg`, `bmp`, `emf` or `wmf`, matching [bytes].
  final String? extension;

  /// `bitmap` or `metafile` (EMF/WMF with [bytes]; PICT without), or
  /// `unknown` for placeholders.
  final String kind;
}

/// Reads the `PICFAndOfficeArtData` at [fc] of the `Data` stream
/// ([MS-DOC] 2.9.192 `PICF`): the picture size, then the OfficeArt records
/// ([MS-ODRAW]) with the BLIP. Only the pieces a picture needs are parsed
/// here (`OfficeArtFBSE`, BLIP records); the general OfficeArt reader belongs
/// to the PowerPoint reader.
///
/// Returns null when the data is not a picture. EMF and WMF pictures come
/// back with their (inflated) bytes; a PICT picture as a placeholder
/// ([DocPicture.kind] `metafile`, no bytes) with its size.
DocPicture? readPicture(Uint8List data, int fc, {int maxBytes = 64 << 20}) {
  if (fc < 0 || fc + 68 > data.length) return null;
  final d = ByteData.sublistView(data);
  final lcb = d.getUint32(fc, Endian.little);
  final cbHeader = d.getUint16(fc + 4, Endian.little);
  if (cbHeader < 68 || lcb < cbHeader || fc + lcb > data.length) return null;
  final mm = d.getUint16(fc + 6, Endian.little);
  final dxaGoal = d.getInt16(fc + 28, Endian.little);
  final dyaGoal = d.getInt16(fc + 30, Endian.little);
  var mx = d.getUint16(fc + 32, Endian.little);
  var my = d.getUint16(fc + 34, Endian.little);
  if (mx == 0) mx = 1000;
  if (my == 0) my = 1000;
  var w = dxaGoal * mx / 1000 / 20;
  var h = dyaGoal * my / 1000 / 20;
  if (w <= 0 || h <= 0 || w > 20000 || h > 20000) {
    w = 0;
    h = 0;
  }
  var pos = fc + cbHeader;
  final end = fc + lcb;
  if (mm == 0x0066 && pos < end) {
    pos += 1 + data[pos]; // picture file name
  }
  final blip = _findBlip(data, pos, end, maxBytes);
  if (blip == null) {
    return DocPicture(widthPt: w, heightPt: h, kind: 'unknown');
  }
  if (blip.bytes == null) {
    return DocPicture(widthPt: w, heightPt: h, kind: blip.kind);
  }
  return DocPicture(
    widthPt: w,
    heightPt: h,
    bytes: blip.bytes,
    extension: blip.extension,
    kind: blip.kind,
  );
}

class _Blip {
  _Blip(this.bytes, this.extension, this.kind);

  final Uint8List? bytes;
  final String? extension;
  final String kind;
}

_Blip? _findBlip(Uint8List data, int start, int end, int maxBytes) {
  final d = ByteData.sublistView(data);
  var pos = start;
  var guard = 0;
  while (pos + 8 <= end && guard++ < 256) {
    final verInst = d.getUint16(pos, Endian.little);
    final type = d.getUint16(pos + 2, Endian.little);
    final len = d.getUint32(pos + 4, Endian.little);
    final body = pos + 8;
    if (len > end - body) return null;
    final isContainer = verInst & 0xF == 0xF;
    if (type == 0xF001 && isContainer) {
      // OfficeArtBStoreContainer: its children follow.
      final inner = _findBlip(data, body, body + len, maxBytes);
      if (inner != null) return inner;
    } else if (type == 0xF007) {
      // OfficeArtFBSE: 36 header bytes, the name, then the embedded BLIP.
      if (len >= 36) {
        final cbName = data[body + 33];
        final blipAt = body + 36 + cbName;
        if (blipAt + 8 <= body + len) {
          final b = _parseBlip(data, blipAt, body + len, maxBytes);
          if (b != null) return b;
        }
      }
    } else if (type >= 0xF018 && type <= 0xF117) {
      final b = _parseBlip(data, pos, body + len, maxBytes);
      if (b != null) return b;
    }
    // Containers other than the BStore (the shape's SpContainer, ...) and
    // unknown records are skipped whole.
    pos = body + len;
  }
  return null;
}

_Blip? _parseBlip(Uint8List data, int pos, int end, int maxBytes) {
  if (pos + 8 > end) return null;
  final d = ByteData.sublistView(data);
  final inst = d.getUint16(pos, Endian.little) >> 4;
  final type = d.getUint16(pos + 2, Endian.little);
  final len = d.getUint32(pos + 4, Endian.little);
  final body = pos + 8;
  if (len > end - body) return null;
  final bodyEnd = body + len;
  // An odd `recInstance` means a second 16 byte UID follows the first.
  final uidBytes = (inst & 1 != 0) ? 32 : 16;
  switch (type) {
    case 0xF01A: // EMF
    case 0xF01B: // WMF
      // The shared BLIP reader inflates a compressed metafile.
      final rec = OdRecords.at(data, pos, end);
      final blip = rec == null ? null : readBlip(rec, maxBytes: maxBytes);
      if (blip == null) return _Blip(null, null, 'metafile');
      return _Blip(blip.data, blip.format.extension, 'metafile');
    case 0xF01C: // PICT
      return _Blip(null, null, 'metafile');
    case 0xF01D: // JPEG
    case 0xF02A: // JPEG (CMYK)
    case 0xF01E: // PNG
      final at = body + uidBytes + 1; // + the tag byte
      if (at >= bodyEnd || bodyEnd - at > maxBytes) return null;
      final bytes = Uint8List.sublistView(data, at, bodyEnd);
      return _Blip(bytes, type == 0xF01E ? 'png' : 'jpg', 'bitmap');
    case 0xF01F: // DIB
      final at = body + uidBytes + 1;
      if (at >= bodyEnd || bodyEnd - at > maxBytes) return null;
      final bmp = _dibToBmp(Uint8List.sublistView(data, at, bodyEnd));
      return bmp == null ? null : _Blip(bmp, 'bmp', 'bitmap');
    case 0xF029: // TIFF
      return _Blip(null, null, 'unknown');
    default:
      return null;
  }
}

/// Wraps a DIB (a `BITMAPINFOHEADER` plus pixels) in a BMP file header.
Uint8List? _dibToBmp(Uint8List dib) {
  if (dib.length < 40) return null;
  final d = ByteData.sublistView(dib);
  final size = d.getUint32(0, Endian.little);
  if (size < 40 || size > dib.length) return null;
  final bits = d.getUint16(14, Endian.little);
  final compression = d.getUint32(16, Endian.little);
  var clrUsed = d.getUint32(32, Endian.little);
  var extra = 0;
  if (bits <= 8) {
    if (clrUsed == 0) clrUsed = 1 << bits;
    if (clrUsed > 256) return null;
    extra = clrUsed * 4;
  } else if (compression == 3 && size == 40) {
    extra = 12; // BI_BITFIELDS masks
  }
  final offset = 14 + size + extra;
  final out = Uint8List(14 + dib.length);
  final o = ByteData.sublistView(out);
  out[0] = 0x42;
  out[1] = 0x4D;
  o.setUint32(2, out.length, Endian.little);
  o.setUint32(10, offset, Endian.little);
  out.setRange(14, out.length, dib);
  return out;
}
