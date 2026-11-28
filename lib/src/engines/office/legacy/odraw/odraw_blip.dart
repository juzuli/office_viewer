import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../legacy_common.dart';
import 'odraw_records.dart';

/// Picture formats a BLIP can carry ([MS-ODRAW] 2.2.23 - 2.2.31).
enum OdBlipFormat {
  emf('emf'),
  wmf('wmf'),
  pict('pict'),
  jpeg('jpg'),
  png('png'),
  dib('bmp'),
  tiff('tif'),
  unknown('bin');

  const OdBlipFormat(this.extension);

  /// File extension used for the extracted part (a DIB becomes a `.bmp`).
  final String extension;

  /// Flutter cannot decode these; the painter draws a placeholder.
  bool get isPlaceholder =>
      this == emf || this == wmf || this == pict || this == tiff;
}

/// One picture. [data] is ready to hand to an image decoder (a DIB gets a
/// bitmap file header; compressed metafiles are inflated).
class OdBlip {
  const OdBlip({required this.format, required this.data, this.uid});

  final OdBlipFormat format;
  final Uint8List data;

  /// The 16-byte picture UID as hex.
  final String? uid;
}

/// One `OfficeArtFBSE` entry of the BStore.
class OdBse {
  const OdBse({
    required this.uid,
    required this.size,
    required this.refCount,
    required this.delayOffset,
    this.blip,
  });

  final String uid;

  /// Size of the BLIP record in the delay stream, as declared.
  final int size;
  final int refCount;

  /// Offset of the BLIP in the delay stream (`Pictures`), or `0xFFFFFFFF`.
  final int delayOffset;

  /// The BLIP when it is embedded in the FBSE, or was read from the delay
  /// stream.
  final OdBlip? blip;
}

/// The picture table of a drawing group. Index with the 1-based `pib`
/// property.
class OdBlipStore {
  const OdBlipStore(this.entries);

  static const OdBlipStore empty = OdBlipStore([]);

  final List<OdBse> entries;

  /// The BLIP for a 1-based [pib], or null.
  OdBlip? operator [](int pib) =>
      pib >= 1 && pib <= entries.length ? entries[pib - 1].blip : null;

  /// Reads the `OfficeArtBStoreContainer` [store]. BLIPs not embedded in their
  /// FBSE are read from [delayStream] (the `Pictures` stream) at `foDelay`.
  /// A BLIP that cannot be read leaves a null slot (the index still counts).
  static OdBlipStore read(
    OdRecord store,
    Uint8List? delayStream, {
    int maxBlipBytes = 64 << 20,
    int maxEntries = 100000,
  }) {
    final out = <OdBse>[];
    for (final rec in store.children) {
      if (out.length >= maxEntries) break;
      if (rec.type == OdType.bse) {
        out.add(_readBse(rec, delayStream, maxBlipBytes));
      } else if (rec.type >= OdType.blipEmf &&
          rec.type <= OdType.blipJpegCmyk) {
        // A BLIP stored directly in the container (no FBSE).
        out.add(
          OdBse(
            uid: '',
            size: rec.length,
            refCount: 1,
            delayOffset: 0xFFFFFFFF,
            blip: readBlip(rec, maxBytes: maxBlipBytes),
          ),
        );
      }
    }
    return OdBlipStore(out);
  }

  static OdBse _readBse(OdRecord rec, Uint8List? delay, int maxBytes) {
    final d = rec.data;
    if (d.length < 36) {
      return const OdBse(
        uid: '',
        size: 0,
        refCount: 0,
        delayOffset: 0xFFFFFFFF,
      );
    }
    final c = LeCursor(d);
    c.skip(2); // btWin32, btMacOS
    final uid = _hex(c.take(16));
    c.skip(2); // tag
    final size = c.u32();
    final refCount = c.u32();
    final fo = c.u32();
    c.skip(1); // unused1
    final cbName = c.u8();
    c.skip(2);
    OdBlip? blip;
    final embeddedAt = 36 + cbName;
    if (embeddedAt + 8 <= d.length) {
      final r = OdRecords.at(d, embeddedAt, d.length);
      if (r != null && _isBlipType(r.type)) {
        blip = readBlip(r, maxBytes: maxBytes);
      }
    } else if (delay != null && fo != 0xFFFFFFFF && fo + 8 <= delay.length) {
      final r = OdRecords.at(delay, fo, delay.length);
      if (r != null && _isBlipType(r.type)) {
        blip = readBlip(r, maxBytes: maxBytes);
      }
    }
    return OdBse(
      uid: uid,
      size: size,
      refCount: refCount,
      delayOffset: fo,
      blip: blip,
    );
  }

  static bool _isBlipType(int t) =>
      t >= OdType.blipEmf && t <= OdType.blipJpegCmyk;
}

/// Decodes one BLIP record, or null when it is malformed or too large.
OdBlip? readBlip(OdRecord rec, {int maxBytes = 64 << 20}) {
  final d = rec.data;
  // Odd instances carry a second UID.
  final twoUids = rec.inst & 1 == 1;
  final uidLen = twoUids ? 32 : 16;
  if (d.length < 16) return null;
  final uid = _hex(Uint8List.sublistView(d, 0, 16));
  switch (rec.type) {
    case OdType.blipEmf:
    case OdType.blipWmf:
    case OdType.blipPict:
      if (d.length < uidLen + 34) return null;
      final c = LeCursor(d, uidLen);
      final cbSize = c.u32(); // uncompressed size
      c.skip(16 + 8); // bounds, size in EMU
      final cbSave = c.u32();
      final compression = c.u8();
      c.skip(1); // filter
      final end = c.pos + cbSave;
      final body = Uint8List.sublistView(
        d,
        c.pos,
        end > d.length ? d.length : end,
      );
      final format = switch (rec.type) {
        OdType.blipEmf => OdBlipFormat.emf,
        OdType.blipWmf => OdBlipFormat.wmf,
        _ => OdBlipFormat.pict,
      };
      if (compression == 0) {
        if (cbSize > maxBytes) return null;
        try {
          final out = const ZLibDecoder().decodeBytes(body);
          if (out.length > maxBytes || out.length != cbSize) return null;
          return OdBlip(
            format: format,
            data: Uint8List.fromList(out),
            uid: uid,
          );
        } catch (_) {
          return null;
        }
      }
      return OdBlip(format: format, data: body, uid: uid);
    case OdType.blipJpeg:
    case OdType.blipJpegCmyk:
    case OdType.blipPng:
    case OdType.blipDib:
    case OdType.blipTiff:
      if (d.length < uidLen + 1) return null;
      final body = Uint8List.sublistView(d, uidLen + 1);
      if (body.length > maxBytes) return null;
      return switch (rec.type) {
        OdType.blipPng => OdBlip(
          format: OdBlipFormat.png,
          data: body,
          uid: uid,
        ),
        OdType.blipDib => _dib(body, uid),
        OdType.blipTiff => OdBlip(
          format: OdBlipFormat.tiff,
          data: body,
          uid: uid,
        ),
        _ => OdBlip(format: OdBlipFormat.jpeg, data: body, uid: uid),
      };
  }
  return null;
}

/// Wraps a headerless DIB in a `BITMAPFILEHEADER` so a decoder accepts it.
OdBlip? _dib(Uint8List dib, String uid) {
  if (dib.length < 40) return null;
  final bd = ByteData.sublistView(dib);
  final headerSize = bd.getUint32(0, Endian.little);
  if (headerSize < 12 || headerSize > dib.length) return null;
  final bitCount = headerSize >= 16 ? bd.getUint16(14, Endian.little) : 0;
  final compression = headerSize >= 20 ? bd.getUint32(16, Endian.little) : 0;
  final clrUsed = headerSize >= 36 ? bd.getUint32(32, Endian.little) : 0;
  var palette = clrUsed != 0
      ? clrUsed
      : (bitCount > 0 && bitCount <= 8 ? 1 << bitCount : 0);
  if (palette > 256) palette = 256;
  var offBits = 14 + headerSize + palette * 4;
  if (compression == 3 && headerSize == 40) offBits += 12; // BI_BITFIELDS
  final out = Uint8List(14 + dib.length);
  final ob = ByteData.sublistView(out);
  out[0] = 0x42;
  out[1] = 0x4D;
  ob.setUint32(2, out.length, Endian.little);
  ob.setUint32(10, offBits, Endian.little);
  out.setRange(14, out.length, dib);
  return OdBlip(format: OdBlipFormat.dib, data: out, uid: uid);
}

String _hex(Uint8List b) {
  final sb = StringBuffer();
  for (final v in b) {
    sb.write(v.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}
