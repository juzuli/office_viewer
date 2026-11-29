import 'dart:typed_data';

import '../legacy/legacy_common.dart' show decodeUtf16Le;
import '../limits.dart';
import 'dib.dart';
import 'metafile.dart';

// Enhanced Metafile reader, written from [MS-EMF] (Enhanced Metafile
// Format).
//
// Every record is `Type` (32-bit), `Size` (32-bit, bytes, a multiple of 4)
// and a body; offsets inside a record (strings, bitmaps) are relative to the
// record start. EMF+ records inside `EMR_COMMENT` are not interpreted: a
// "dual" EMF+ file still carries GDI records, which are read. A file that is
// EMF+ only (comments and no GDI drawing) reads as null.

/// Reads an EMF. Null when [bytes] is not a readable EMF or breaks a
/// [ResourceLimits] metafile limit; never throws.
Metafile? readEmf(
  Uint8List bytes, {
  ResourceLimits limits = ResourceLimits.defaults,
}) {
  try {
    return _EmfReader(bytes, limits).read();
  } catch (_) {
    return null;
  }
}

class _Short implements Exception {
  const _Short();
}

/// Bounds-checked reads at offsets relative to one record's start.
class _Rec {
  _Rec(this.b, this.d, this.start, this.end);

  final Uint8List b;
  final ByteData d;
  final int start;
  final int end;

  int get size => end - start;

  void _need(int off, int n) {
    if (off < 0 || start + off + n > end) throw const _Short();
  }

  int u8(int off) {
    _need(off, 1);
    return b[start + off];
  }

  int u16(int off) {
    _need(off, 2);
    return d.getUint16(start + off, Endian.little);
  }

  int u32(int off) {
    _need(off, 4);
    return d.getUint32(start + off, Endian.little);
  }

  int i32(int off) {
    _need(off, 4);
    return d.getInt32(start + off, Endian.little);
  }

  int i16(int off) {
    _need(off, 2);
    return d.getInt16(start + off, Endian.little);
  }

  double f32(int off) {
    _need(off, 4);
    final v = d.getFloat32(start + off, Endian.little);
    return v.isFinite ? v : 0;
  }

  Uint8List bytes(int off, int n) {
    if (n < 0) throw const _Short();
    _need(off, n);
    return Uint8List.sublistView(b, start + off, start + off + n);
  }
}

class _EmfReader {
  _EmfReader(this.b, this.limits) : d = ByteData.sublistView(b);

  final Uint8List b;
  final ByteData d;
  final ResourceLimits limits;

  final List<MfRecord> out = [];
  final Set<String> faces = {};
  final Map<int, MfObject> objects = {};
  MfPalette? palette;
  int depth = 0;
  int bytesHeld = 0;
  int drawCount = 0;
  bool emfPlus = false;

  Metafile? read() {
    if (b.length < 88) return null;
    if (d.getUint32(0, Endian.little) != 1) return null;
    final headerSize = d.getUint32(4, Endian.little);
    if (headerSize < 88 || headerSize > b.length || headerSize % 4 != 0) {
      return null;
    }
    if (d.getUint32(40, Endian.little) != 0x464D4520) return null;
    final bl = d.getInt32(8, Endian.little), bt = d.getInt32(12, Endian.little);
    final br = d.getInt32(16, Endian.little),
        bb = d.getInt32(20, Endian.little);
    final fl = d.getInt32(24, Endian.little),
        ft = d.getInt32(28, Endian.little);
    final fr = d.getInt32(32, Endian.little),
        fb = d.getInt32(36, Endian.little);
    final handles = d.getUint16(56, Endian.little);
    if (handles > limits.maxMetafileObjects) {
      throw const MetafileLimitBreach('maxMetafileObjects');
    }
    final devW = d.getInt32(72, Endian.little);
    final devH = d.getInt32(76, Endian.little);
    final mmW = d.getInt32(80, Endian.little);
    final mmH = d.getInt32(84, Endian.little);
    var pxPerMmX = devW > 0 && mmW > 0 ? devW / mmW : 96 / 25.4;
    var pxPerMmY = devH > 0 && mmH > 0 ? devH / mmH : 96 / 25.4;
    // The fixed header ends where the description or pixel format starts;
    // only then do the extensions' fields exist.
    var fixedSize = headerSize;
    final nDesc = d.getUint32(60, Endian.little);
    final offDesc = d.getUint32(64, Endian.little);
    if (nDesc > 0 && offDesc >= 88 && offDesc < fixedSize) fixedSize = offDesc;
    if (fixedSize >= 100) {
      final cbPixelFormat = d.getUint32(88, Endian.little);
      final offPixelFormat = d.getUint32(92, Endian.little);
      if (cbPixelFormat > 0 &&
          offPixelFormat >= 100 &&
          offPixelFormat < fixedSize) {
        fixedSize = offPixelFormat;
      }
    }
    if (fixedSize >= 108) {
      // Header extension 2: the reference size in micrometres (more precise
      // than millimetres).
      final umW = d.getInt32(100, Endian.little);
      final umH = d.getInt32(104, Endian.little);
      if (devW > 0 && umW > 0) pxPerMmX = devW / (umW / 1000);
      if (devH > 0 && umH > 0) pxPerMmY = devH / (umH / 1000);
    }

    var pos = headerSize;
    var truncated = true;
    var count = 0;
    while (pos + 8 <= b.length) {
      final type = d.getUint32(pos, Endian.little);
      final size = d.getUint32(pos + 4, Endian.little);
      if (size < 8 || size % 4 != 0 || pos + size > b.length) break;
      if (type == 14) {
        truncated = false;
        break;
      }
      if (++count > limits.maxMetafileRecords) {
        throw const MetafileLimitBreach('maxMetafileRecords');
      }
      try {
        _record(type, _Rec(b, d, pos, pos + size));
      } on _Short {
        // A record shorter than its fields: skipped.
      }
      pos += size;
    }
    if (emfPlus && drawCount == 0) return null;

    double ox, oy, ex, ey;
    final x0 = (fl < fr ? fl : fr) / 100 * pxPerMmX;
    final x1 = (fl < fr ? fr : fl) / 100 * pxPerMmX;
    final y0 = (ft < fb ? ft : fb) / 100 * pxPerMmY;
    final y1 = (ft < fb ? fb : ft) / 100 * pxPerMmY;
    if (x1 - x0 >= 1 && y1 - y0 >= 1) {
      ox = x0;
      oy = y0;
      ex = x1 - x0;
      ey = y1 - y0;
    } else if (br >= bl && bb >= bt && (br > bl || bb > bt)) {
      ox = bl.toDouble();
      oy = bt.toDouble();
      ex = (br - bl + 1).toDouble();
      ey = (bb - bt + 1).toDouble();
    } else {
      return null;
    }
    return Metafile(
      format: MetafileFormat.emf,
      originX: ox,
      originY: oy,
      extentX: ex,
      extentY: ey,
      pxPerMmX: pxPerMmX,
      pxPerMmY: pxPerMmY,
      records: out,
      faces: faces,
      truncated: truncated,
      byteSize: bytesHeld + out.length * 48,
    );
  }

  // --- helpers -------------------------------------------------------------

  int _color(int colorRef) {
    final flag = (colorRef >> 24) & 0xFF;
    if (flag == 1) {
      final idx = colorRef & 0xFFFF;
      final pal = palette;
      if (pal == null || idx >= pal.colors.length) return 0;
      return pal.colors[idx];
    }
    return colorRef & 0xFFFFFF;
  }

  /// A model object index from an EMF `ihObject`.
  static int _index(int ih) =>
      ih & Gdi.stockFlag != 0 ? Gdi.stockIndex(ih & 0x7FFFFFFF) : ih;

  void _draw(MfRecord r) {
    drawCount++;
    out.add(r);
  }

  void _create(int ih, MfObject o) {
    if (ih <= 0 || ih >= limits.maxMetafileObjects) {
      if (ih >= limits.maxMetafileObjects) {
        throw const MetafileLimitBreach('maxMetafileObjects');
      }
      return;
    }
    objects[ih] = o;
    out.add(MfCreateObject(ih, o));
  }

  void _checkPoints(int n) {
    if (n > limits.maxMetafilePolyPoints) {
      throw const MetafileLimitBreach('maxMetafilePolyPoints');
    }
  }

  Int32List _points(_Rec r, int at, int n, {required bool short}) {
    _checkPoints(n);
    final each = short ? 4 : 8;
    final avail = (r.size - at) ~/ each;
    final count = n < avail ? n : avail;
    final pts = Int32List(count * 2);
    for (var i = 0; i < count; i++) {
      final o = at + i * each;
      if (short) {
        pts[i * 2] = r.i16(o);
        pts[i * 2 + 1] = r.i16(o + 2);
      } else {
        pts[i * 2] = r.i32(o);
        pts[i * 2 + 1] = r.i32(o + 4);
      }
    }
    bytesHeld += pts.lengthInBytes;
    return pts;
  }

  /// The DIB at `offBmi/cbBmi/offBits/cbBits` of a record.
  MfDib? _dib(
    _Rec r,
    int offBmi,
    int cbBmi,
    int offBits,
    int cbBits,
    int usage,
  ) {
    if (cbBmi < 12 || offBmi <= 0) return null;
    final info = Uint8List.fromList(r.bytes(offBmi, cbBmi));
    final bits = cbBits > 0 && offBits > 0
        ? Uint8List.fromList(r.bytes(offBits, cbBits))
        : Uint8List(0);
    var dib = MfDib(info, bits);
    if (usage == 1) {
      dib = dibWithPalette(dib, palette?.colors ?? Uint32List(0)) ?? dib;
    }
    bytesHeld += dib.byteSize;
    return dib;
  }

  Int32List? _rgnData(_Rec r, int at, int size) {
    if (size < 32) return null;
    final headerSize = r.u32(at);
    final n = r.u32(at + 8);
    final first = at + (headerSize >= 32 ? headerSize : 32);
    final avail = (at + size - first) ~/ 16;
    final count = n < avail ? n : avail;
    if (count < 0) return null;
    _checkPoints(count * 2);
    final rects = Int32List(count * 4);
    for (var i = 0; i < count * 4; i++) {
      rects[i] = r.i32(first + i * 4);
    }
    bytesHeld += rects.lengthInBytes;
    return rects;
  }

  String? _utf16(_Rec r, int off, int chars) {
    if (chars <= 0) return '';
    if (off <= 0) return null;
    r._need(off, chars * 2);
    return decodeUtf16Le(b, r.start + off, chars);
  }

  Int32List? _dx(_Rec r, int offDx, int chars, int options) {
    if (offDx <= 0 || chars <= 0) return null;
    final n = options & Gdi.etoPdy != 0 ? chars * 2 : chars;
    if (offDx + n * 4 > r.size) return null;
    final dx = Int32List(n);
    for (var i = 0; i < n; i++) {
      dx[i] = r.i32(offDx + i * 4);
    }
    bytesHeld += dx.lengthInBytes;
    return dx;
  }

  /// An `EmrText` at [at]; [wide] for UTF-16 strings.
  MfText? _emrText(_Rec r, int at, {required bool wide}) {
    final x = r.i32(at), y = r.i32(at + 4);
    final chars = r.u32(at + 8);
    final offString = r.u32(at + 12);
    final options = r.u32(at + 16);
    Int32List? rect;
    var offDxAt = at + 36;
    if (options & Gdi.etoNoRect != 0) {
      offDxAt = at + 20;
    } else {
      rect = Int32List.fromList([
        r.i32(at + 20),
        r.i32(at + 24),
        r.i32(at + 28),
        r.i32(at + 32),
      ]);
    }
    final offDx = r.u32(offDxAt);
    if (chars > 1 << 20) return null;
    String? text;
    Uint8List? ansi;
    if (wide) {
      text = _utf16(r, offString, chars);
      if (text == null) return null;
    } else {
      if (chars > 0) {
        ansi = Uint8List.fromList(r.bytes(offString, chars));
      } else {
        ansi = Uint8List(0);
      }
    }
    bytesHeld += chars * 2;
    return MfText(
      x: x,
      y: y,
      text: text,
      ansi: ansi,
      options: options,
      rect: rect,
      dx: _dx(r, offDx, chars, options),
    );
  }

  // --- records -------------------------------------------------------------

  void _record(int type, _Rec r) {
    switch (type) {
      case 2: // EMR_POLYBEZIER
      case 3: // EMR_POLYGON
      case 4: // EMR_POLYLINE
      case 5: // EMR_POLYBEZIERTO
      case 6: // EMR_POLYLINETO
      case 85: // EMR_POLYBEZIER16
      case 86: // EMR_POLYGON16
      case 87: // EMR_POLYLINE16
      case 88: // EMR_POLYBEZIERTO16
      case 89: // EMR_POLYLINETO16
        final short = type >= 85;
        final n = r.u32(24);
        final kind = switch (short ? type - 83 : type) {
          2 => MfPolyKind.polyBezier,
          3 => MfPolyKind.polygon,
          4 => MfPolyKind.polyline,
          5 => MfPolyKind.polyBezierTo,
          _ => MfPolyKind.polylineTo,
        };
        _draw(MfPoly(kind, _points(r, 28, n, short: short)));
      case 7: // EMR_POLYPOLYLINE
      case 8: // EMR_POLYPOLYGON
      case 90: // EMR_POLYPOLYLINE16
      case 91: // EMR_POLYPOLYGON16
        final short = type >= 90;
        final polys = r.u32(24);
        final total = r.u32(28);
        _checkPoints(total);
        _checkPoints(polys);
        if (32 + polys * 4 > r.size) return;
        final counts = Int32List(polys);
        var sum = 0;
        for (var i = 0; i < polys; i++) {
          counts[i] = r.u32(32 + i * 4);
          sum += counts[i];
        }
        if (sum > total) return;
        final pts = _points(r, 32 + polys * 4, sum, short: short);
        if (pts.length ~/ 2 < sum) return;
        _draw(
          MfPolyPoly(
            closed: type == 8 || type == 91,
            counts: counts,
            points: pts,
          ),
        );
      case 56: // EMR_POLYDRAW
      case 92: // EMR_POLYDRAW16
        final short = type == 92;
        final n = r.u32(24);
        final pts = _points(r, 28, n, short: short);
        final typesAt = 28 + n * (short ? 4 : 8);
        final types = Uint8List.fromList(r.bytes(typesAt, pts.length ~/ 2));
        _draw(MfPolyDraw(pts, types));
      case 9: // EMR_SETWINDOWEXTEX
        out.add(MfSetOrgExt(MfOrgExt.windowExt, r.i32(8), r.i32(12)));
      case 10: // EMR_SETWINDOWORGEX
        out.add(MfSetOrgExt(MfOrgExt.windowOrg, r.i32(8), r.i32(12)));
      case 11: // EMR_SETVIEWPORTEXTEX
        out.add(MfSetOrgExt(MfOrgExt.viewportExt, r.i32(8), r.i32(12)));
      case 12: // EMR_SETVIEWPORTORGEX
        out.add(MfSetOrgExt(MfOrgExt.viewportOrg, r.i32(8), r.i32(12)));
      case 13: // EMR_SETBRUSHORGEX
        out.add(MfSetBrushOrg(r.i32(8), r.i32(12)));
      case 15: // EMR_SETPIXELV
        _draw(MfSetPixel(r.i32(8), r.i32(12), _color(r.u32(16))));
      case 17: // EMR_SETMAPMODE
        out.add(MfSetValue(MfValue.mapMode, r.u32(8)));
      case 18: // EMR_SETBKMODE
        out.add(MfSetValue(MfValue.bkMode, r.u32(8)));
      case 19: // EMR_SETPOLYFILLMODE
        out.add(MfSetValue(MfValue.polyFillMode, r.u32(8)));
      case 20: // EMR_SETROP2
        out.add(MfSetValue(MfValue.rop2, r.u32(8)));
      case 21: // EMR_SETSTRETCHBLTMODE
        out.add(MfSetValue(MfValue.stretchBltMode, r.u32(8)));
      case 22: // EMR_SETTEXTALIGN
        out.add(MfSetValue(MfValue.textAlign, r.u32(8)));
      case 24: // EMR_SETTEXTCOLOR
        out.add(MfSetValue(MfValue.textColor, _color(r.u32(8))));
      case 25: // EMR_SETBKCOLOR
        out.add(MfSetValue(MfValue.bkColor, _color(r.u32(8))));
      case 26: // EMR_OFFSETCLIPRGN
        out.add(MfOffsetClip(r.i32(8), r.i32(12)));
      case 27: // EMR_MOVETOEX
        out.add(MfMoveTo(r.i32(8), r.i32(12)));
      case 29: // EMR_EXCLUDECLIPRECT
      case 30: // EMR_INTERSECTCLIPRECT
        out.add(
          MfClipRect(
            r.i32(8),
            r.i32(12),
            r.i32(16),
            r.i32(20),
            exclude: type == 29,
          ),
        );
      case 31: // EMR_SCALEVIEWPORTEXTEX
      case 32: // EMR_SCALEWINDOWEXTEX
        out.add(
          MfScaleExt(
            viewport: type == 31,
            xNum: r.i32(8),
            xDenom: r.i32(12),
            yNum: r.i32(16),
            yDenom: r.i32(20),
          ),
        );
      case 33: // EMR_SAVEDC
        if (++depth > limits.maxMetafileSaveDepth) {
          throw const MetafileLimitBreach('maxMetafileSaveDepth');
        }
        out.add(const MfSaveDc());
      case 34: // EMR_RESTOREDC
        final n = r.i32(8);
        if (n < 0) {
          depth = depth + n < 0 ? 0 : depth + n;
        } else if (n > 0) {
          depth = n - 1 < depth ? n - 1 : depth;
        }
        out.add(MfRestoreDc(n));
      case 35: // EMR_SETWORLDTRANSFORM
      case 36: // EMR_MODIFYWORLDTRANSFORM
        final mode = type == 35 ? 4 : r.u32(32);
        out.add(
          MfWorldTransform(
            switch (mode) {
              1 => MfXformMode.identity,
              2 => MfXformMode.leftMultiply,
              3 => MfXformMode.rightMultiply,
              _ => MfXformMode.set,
            },
            r.f32(8),
            r.f32(12),
            r.f32(16),
            r.f32(20),
            r.f32(24),
            r.f32(28),
          ),
        );
      case 37: // EMR_SELECTOBJECT
        out.add(MfSelectObject(_index(r.u32(8))));
      case 40: // EMR_DELETEOBJECT
        final ih = r.u32(8);
        if (identical(objects[ih], palette)) palette = null;
        objects.remove(ih);
        out.add(MfDeleteObject(_index(ih)));
      case 38: // EMR_CREATEPEN
        _create(
          r.u32(8),
          MfPen(
            style: r.u32(12),
            width: r.i32(16).abs().toDouble(),
            color: _color(r.u32(24)),
          ),
        );
      case 95: // EMR_EXTCREATEPEN
        final style = r.u32(28);
        final width = r.u32(32);
        final brushStyle = r.u32(36);
        final n = r.u32(48);
        Int32List? entries;
        if ((style & Gdi.psStyleMask) == Gdi.psUserStyle &&
            n > 0 &&
            52 + n * 4 <= r.size) {
          _checkPoints(n);
          entries = Int32List(n);
          for (var i = 0; i < n; i++) {
            entries[i] = r.u32(52 + i * 4);
          }
        }
        // A null or hollow brush style makes an invisible pen.
        final s = brushStyle == Gdi.bsNull
            ? (style & ~Gdi.psStyleMask) | Gdi.psNull
            : style;
        _create(
          r.u32(8),
          MfPen(
            style: s,
            width: width.toDouble(),
            color: _color(r.u32(40)),
            styleEntries: entries,
            cosmetic: style & Gdi.psGeometric == 0,
          ),
        );
      case 39: // EMR_CREATEBRUSHINDIRECT
        final style = r.u32(12);
        _create(
          r.u32(8),
          MfBrush(
            style: style == Gdi.bsNull || style == Gdi.bsHatched
                ? style
                : Gdi.bsSolid,
            color: _color(r.u32(16)),
            hatch: r.u32(20),
          ),
        );
      case 93: // EMR_CREATEMONOBRUSH
      case 94: // EMR_CREATEDIBPATTERNBRUSHPT
        final dib = _dib(
          r,
          r.u32(16),
          r.u32(20),
          r.u32(24),
          r.u32(28),
          r.u32(12),
        );
        _create(
          r.u32(8),
          dib == null
              ? const MfBrush(style: Gdi.bsSolid, color: 0x808080)
              : MfBrush(
                  style: Gdi.bsDibPatternPt,
                  pattern: dib,
                  mono: type == 93,
                ),
        );
      case 82: // EMR_EXTCREATEFONTINDIRECTW
        final face = decodeUtf16Le(
          b,
          r.start + 40,
          r.size >= 104 ? 32 : ((r.size - 40) ~/ 2),
        );
        final nul = face.indexOf('\u0000');
        final name = (nul < 0 ? face : face.substring(0, nul)).trim();
        if (name.isNotEmpty) faces.add(name);
        _create(
          r.u32(8),
          MfFont(
            height: r.i32(12),
            width: r.i32(16),
            escapement: r.i32(20),
            orientation: r.i32(24),
            weight: r.i32(28),
            italic: r.u8(32) != 0,
            underline: r.u8(33) != 0,
            strikeOut: r.u8(34) != 0,
            charSet: r.u8(35),
            face: name,
          ),
        );
      case 49: // EMR_CREATEPALETTE
        final n = r.u16(14);
        final avail = (r.size - 16) ~/ 4;
        final count = n < avail ? n : avail;
        final colors = Uint32List(count);
        for (var i = 0; i < count; i++) {
          colors[i] =
              r.u8(16 + i * 4) |
              (r.u8(17 + i * 4) << 8) |
              (r.u8(18 + i * 4) << 16);
        }
        _create(r.u32(8), MfPalette(colors));
      case 48: // EMR_SELECTPALETTE
        final o = objects[r.u32(8)];
        if (o is MfPalette) palette = o;
      case 50: // EMR_SETPALETTEENTRIES
        final ih = r.u32(8);
        final o = objects[ih];
        if (o is MfPalette) {
          final start = r.u32(12), n = r.u32(16);
          final colors = Uint32List.fromList(o.colors);
          for (var i = 0; i < n && 20 + i * 4 + 3 < r.size; i++) {
            if (start + i < colors.length) {
              colors[start + i] =
                  r.u8(20 + i * 4) |
                  (r.u8(21 + i * 4) << 8) |
                  (r.u8(22 + i * 4) << 16);
            }
          }
          final updated = MfPalette(colors);
          objects[ih] = updated;
          if (identical(palette, o)) palette = updated;
        }
      case 41: // EMR_ANGLEARC
        _draw(
          MfAngleArc(
            r.i32(8),
            r.i32(12),
            r.u32(16).toDouble(),
            r.f32(20),
            r.f32(24),
          ),
        );
      case 42: // EMR_ELLIPSE
      case 43: // EMR_RECTANGLE
        _draw(
          MfShape(
            type == 42 ? MfShapeKind.ellipse : MfShapeKind.rectangle,
            r.i32(8),
            r.i32(12),
            r.i32(16),
            r.i32(20),
          ),
        );
      case 44: // EMR_ROUNDRECT
        _draw(
          MfShape(
            MfShapeKind.roundRect,
            r.i32(8),
            r.i32(12),
            r.i32(16),
            r.i32(20),
            cornerW: r.i32(24),
            cornerH: r.i32(28),
          ),
        );
      case 45: // EMR_ARC
      case 46: // EMR_CHORD
      case 47: // EMR_PIE
      case 55: // EMR_ARCTO
        _draw(
          MfArc(
            switch (type) {
              45 => MfArcKind.arc,
              46 => MfArcKind.chord,
              47 => MfArcKind.pie,
              _ => MfArcKind.arcTo,
            },
            r.i32(8),
            r.i32(12),
            r.i32(16),
            r.i32(20),
            r.i32(24),
            r.i32(28),
            r.i32(32),
            r.i32(36),
          ),
        );
      case 54: // EMR_LINETO
        _draw(MfLineTo(r.i32(8), r.i32(12)));
      case 57: // EMR_SETARCDIRECTION
        out.add(MfSetValue(MfValue.arcDirection, r.u32(8)));
      case 58: // EMR_SETMITERLIMIT
        var v = r.u32(8);
        if (v > 1000) {
          // Some writers store a float here.
          final f = r.f32(8);
          v = f > 0 && f < 1000 ? f.round() : 10;
        }
        out.add(MfSetValue(MfValue.miterLimit, v));
      case 59: // EMR_BEGINPATH
        out.add(const MfPathRecord(MfPathOp.begin));
      case 60: // EMR_ENDPATH
        out.add(const MfPathRecord(MfPathOp.end));
      case 61: // EMR_CLOSEFIGURE
        out.add(const MfPathRecord(MfPathOp.closeFigure));
      case 62: // EMR_FILLPATH
        _draw(const MfPathRecord(MfPathOp.fill));
      case 63: // EMR_STROKEANDFILLPATH
        _draw(const MfPathRecord(MfPathOp.strokeAndFill));
      case 64: // EMR_STROKEPATH
        _draw(const MfPathRecord(MfPathOp.stroke));
      case 65: // EMR_FLATTENPATH
        out.add(const MfPathRecord(MfPathOp.flatten));
      case 66: // EMR_WIDENPATH
        out.add(const MfPathRecord(MfPathOp.widen));
      case 67: // EMR_SELECTCLIPPATH
        out.add(MfSelectClipPath(r.u32(8)));
      case 68: // EMR_ABORTPATH
        out.add(const MfPathRecord(MfPathOp.abort));
      case 70: // EMR_COMMENT
        if (r.size >= 16 && r.u32(12) == 0x2B464D45) emfPlus = true;
      case 71: // EMR_FILLRGN
        final rects = _rgnData(r, 32, r.u32(24));
        if (rects != null) {
          _draw(
            MfRegionPaint(MfRegionOp.fill, rects, brush: _index(r.u32(28))),
          );
        }
      case 72: // EMR_FRAMERGN
        final rects = _rgnData(r, 40, r.u32(24));
        if (rects != null) {
          _draw(
            MfRegionPaint(
              MfRegionOp.frame,
              rects,
              brush: _index(r.u32(28)),
              frameW: r.i32(32),
              frameH: r.i32(36),
            ),
          );
        }
      case 73: // EMR_INVERTRGN
      case 74: // EMR_PAINTRGN
        final rects = _rgnData(r, 28, r.u32(24));
        if (rects != null) {
          _draw(
            MfRegionPaint(
              type == 73 ? MfRegionOp.invert : MfRegionOp.paint,
              rects,
            ),
          );
        }
      case 75: // EMR_EXTSELECTCLIPRGN
        final size = r.u32(8);
        final mode = r.u32(12);
        final rects = size > 0 ? _rgnData(r, 16, size) : null;
        out.add(MfSetClipRegion(mode, rects, logical: false));
      case 76: // EMR_BITBLT
      case 77: // EMR_STRETCHBLT
      case 114: // EMR_ALPHABLEND
      case 116: // EMR_TRANSPARENTBLT
        final cbBmi = r.u32(88);
        final dib = cbBmi == 0
            ? null
            : _dib(r, r.u32(84), cbBmi, r.u32(92), r.u32(96), r.u32(80));
        final cx = r.i32(32), cy = r.i32(36);
        final stretched = type != 76;
        final kind = switch (type) {
          114 => MfBlitKind.alphaBlend,
          116 => MfBlitKind.transparent,
          _ => MfBlitKind.blt,
        };
        final rop = r.u32(40);
        _draw(
          MfBlit(
            kind: kind,
            rop: kind == MfBlitKind.blt ? rop : 0x00CC0020,
            dstX: r.i32(24),
            dstY: r.i32(28),
            dstW: cx,
            dstH: cy,
            srcX: r.i32(44),
            srcY: r.i32(48),
            srcW: stretched && r.size >= 108 ? r.i32(100) : cx,
            srcH: stretched && r.size >= 108 ? r.i32(104) : cy,
            dib: dib,
            extra: switch (kind) {
              // SourceConstantAlpha | AlphaFormat << 8.
              MfBlitKind.alphaBlend =>
                ((rop >> 16) & 0xFF) | (((rop >> 24) & 0xFF) << 8),
              MfBlitKind.transparent => _color(rop),
              _ => 0,
            },
          ),
        );
      case 78: // EMR_MASKBLT
        final dib = _dib(
          r,
          r.u32(84),
          r.u32(88),
          r.u32(92),
          r.u32(96),
          r.u32(80),
        );
        final mask = r.size >= 128
            ? _dib(
                r,
                r.u32(112),
                r.u32(116),
                r.u32(120),
                r.u32(124),
                r.u32(108),
              )
            : null;
        final cx = r.i32(32), cy = r.i32(36);
        _draw(
          MfBlit(
            kind: mask == null ? MfBlitKind.blt : MfBlitKind.mask,
            rop: r.u32(40),
            dstX: r.i32(24),
            dstY: r.i32(28),
            dstW: cx,
            dstH: cy,
            srcX: r.i32(44),
            srcY: r.i32(48),
            srcW: cx,
            srcH: cy,
            dib: dib,
            mask: mask,
          ),
        );
      case 80: // EMR_SETDIBITSTODEVICE
        final dib = _dib(
          r,
          r.u32(48),
          r.u32(52),
          r.u32(56),
          r.u32(60),
          r.u32(64),
        );
        if (dib == null) return;
        final cx = r.i32(40), cy = r.i32(44);
        _draw(
          MfBlit(
            kind: MfBlitKind.toDevice,
            rop: 0x00CC0020,
            dstX: r.i32(24),
            dstY: r.i32(28),
            dstW: cx,
            dstH: cy,
            srcX: r.i32(32),
            srcY: r.i32(36),
            srcW: cx,
            srcH: cy,
            dib: dib,
          ),
        );
      case 81: // EMR_STRETCHDIBITS
        final dib = _dib(
          r,
          r.u32(48),
          r.u32(52),
          r.u32(56),
          r.u32(60),
          r.u32(64),
        );
        _draw(
          MfBlit(
            kind: MfBlitKind.dibits,
            rop: r.u32(68),
            dstX: r.i32(24),
            dstY: r.i32(28),
            dstW: r.i32(72),
            dstH: r.i32(76),
            srcX: r.i32(32),
            srcY: r.i32(36),
            srcW: r.i32(40),
            srcH: r.i32(44),
            dib: dib,
          ),
        );
      case 83: // EMR_EXTTEXTOUTA
      case 84: // EMR_EXTTEXTOUTW
        final t = _emrText(r, 36, wide: type == 84);
        if (t != null) _draw(t);
      case 96: // EMR_POLYTEXTOUTA
      case 97: // EMR_POLYTEXTOUTW
        // Only the first string is drawn.
        if (r.u32(36) > 0) {
          final t = _emrText(r, 40, wide: type == 97);
          if (t != null) _draw(t);
        }
      case 108: // EMR_SMALLTEXTOUT
        final x = r.i32(8), y = r.i32(12);
        final chars = r.u32(16);
        final options = r.u32(20);
        if (chars > 1 << 20) return;
        var at = 36;
        Int32List? rect;
        if (options & Gdi.etoNoRect == 0) {
          rect = Int32List.fromList([
            r.i32(36),
            r.i32(40),
            r.i32(44),
            r.i32(48),
          ]);
          at = 52;
        }
        if (options & Gdi.etoSmallChars != 0) {
          _draw(
            MfText(
              x: x,
              y: y,
              ansi: Uint8List.fromList(r.bytes(at, chars)),
              options: options,
              rect: rect,
            ),
          );
        } else {
          final text = _utf16(r, at, chars);
          if (text != null) {
            _draw(MfText(x: x, y: y, text: text, options: options, rect: rect));
          }
        }
      case 118: // EMR_GRADIENTFILL
        final nVer = r.u32(24), nTri = r.u32(28), mode = r.u32(32);
        _checkPoints(nVer);
        _checkPoints(nTri * 3);
        final per = mode == 2 ? 3 : 2;
        if (36 + nVer * 16 + nTri * per * 4 > r.size) return;
        final vertices = Int32List(nVer * 6);
        for (var i = 0; i < nVer; i++) {
          final o = 36 + i * 16;
          vertices[i * 6] = r.i32(o);
          vertices[i * 6 + 1] = r.i32(o + 4);
          vertices[i * 6 + 2] = r.u16(o + 8);
          vertices[i * 6 + 3] = r.u16(o + 10);
          vertices[i * 6 + 4] = r.u16(o + 12);
          vertices[i * 6 + 5] = r.u16(o + 14);
        }
        final indices = Int32List(nTri * per);
        final at = 36 + nVer * 16;
        // Rectangles are two u32 indexes; triangles three.
        for (var i = 0; i < nTri * per; i++) {
          indices[i] = r.u32(at + i * 4);
        }
        bytesHeld += vertices.lengthInBytes + indices.lengthInBytes;
        _draw(MfGradientFill(mode, vertices, indices));
      default:
        // Palettes realised, colour spaces, ICM, OpenGL, escapes, PLGBLT,
        // flood fills and other records are skipped by their size.
        break;
    }
  }
}
