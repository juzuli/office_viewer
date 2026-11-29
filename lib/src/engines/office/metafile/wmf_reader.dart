import 'dart:typed_data';

import '../legacy/legacy_common.dart' show decodeCp1252;
import '../limits.dart';
import 'dib.dart';
import 'metafile.dart';

// Windows Metafile reader, written from [MS-WMF] (Windows Metafile Format).
//
// Records are `RecordSize` (32-bit, in 16-bit words), `RecordFunction`
// (16-bit) and parameters that are mostly 16-bit signed values stored in the
// reverse order of the GDI call (y before x; bottom, right, top, left). The
// object table is resolved here: a new object takes the lowest free slot, so
// the player sees explicit indexes like an EMF's.

/// Reads a WMF (with or without the placeable header). Null when [bytes] is
/// not a readable WMF or breaks a [ResourceLimits] metafile limit; never
/// throws.
Metafile? readWmf(
  Uint8List bytes, {
  ResourceLimits limits = ResourceLimits.defaults,
}) {
  try {
    return _WmfReader(bytes, limits).read();
  } catch (_) {
    return null;
  }
}

/// A parameter block ran short.
class _Short implements Exception {
  const _Short();
}

/// Bounds-checked little-endian reads inside one record's parameters.
class _Params {
  _Params(this.b, this.d, this.pos, this.end);

  final Uint8List b;
  final ByteData d;
  int pos;
  final int end;

  int get remaining => end - pos;

  void _need(int n) {
    if (pos + n > end) throw const _Short();
  }

  int i16() {
    _need(2);
    final v = d.getInt16(pos, Endian.little);
    pos += 2;
    return v;
  }

  int u16() {
    _need(2);
    final v = d.getUint16(pos, Endian.little);
    pos += 2;
    return v;
  }

  int u32() {
    _need(4);
    final v = d.getUint32(pos, Endian.little);
    pos += 4;
    return v;
  }

  int i32() {
    _need(4);
    final v = d.getInt32(pos, Endian.little);
    pos += 4;
    return v;
  }

  int u8() {
    _need(1);
    return b[pos++];
  }

  Uint8List take(int n) {
    if (n < 0) throw const _Short();
    _need(n);
    final v = Uint8List.sublistView(b, pos, pos + n);
    pos += n;
    return v;
  }

  Uint8List rest() => take(remaining < 0 ? 0 : remaining);

  void skip(int n) {
    _need(n);
    pos += n;
  }
}

class _WmfReader {
  _WmfReader(this.b, this.limits) : d = ByteData.sublistView(b);

  final Uint8List b;
  final ByteData d;
  final ResourceLimits limits;

  final List<MfRecord> out = [];
  final Set<String> faces = {};
  final List<MfObject?> table = [];
  MfPalette? palette;
  MfPalette? lastPalette;
  int depth = 0;
  int bytesHeld = 0;

  // Reference window detection: the first window extent, and the window
  // origin in effect before the first drawing record.
  bool drawn = false;
  int? refExtX, refExtY;
  int refOrgX = 0, refOrgY = 0;

  // Extent of drawn coordinates (fallback frame).
  int minX = 1 << 30, minY = 1 << 30, maxX = -(1 << 30), maxY = -(1 << 30);

  Metafile? read() {
    var pos = 0;
    int? bbL, bbT, bbR, bbB;
    var inch = 0;
    if (b.length >= 22 && d.getUint32(0, Endian.little) == 0x9AC6CDD7) {
      bbL = d.getInt16(6, Endian.little);
      bbT = d.getInt16(8, Endian.little);
      bbR = d.getInt16(10, Endian.little);
      bbB = d.getInt16(12, Endian.little);
      inch = d.getUint16(14, Endian.little);
      pos = 22;
    }
    if (pos + 18 > b.length) return null;
    final type = d.getUint16(pos, Endian.little);
    final headerWords = d.getUint16(pos + 2, Endian.little);
    if ((type != 1 && type != 2) || headerWords != 9) return null;
    final declaredObjects = d.getUint16(pos + 10, Endian.little);
    if (declaredObjects > limits.maxMetafileObjects) {
      throw const MetafileLimitBreach('maxMetafileObjects');
    }
    table.addAll(List<MfObject?>.filled(declaredObjects, null));
    pos += 18;

    var truncated = true;
    var count = 0;
    while (pos + 6 <= b.length) {
      final size = d.getUint32(pos, Endian.little);
      final fn = d.getUint16(pos + 4, Endian.little);
      if (fn == 0) {
        truncated = false;
        break;
      }
      if (size < 3) break;
      final end = pos + size * 2;
      if (end > b.length) break;
      if (++count > limits.maxMetafileRecords) {
        throw const MetafileLimitBreach('maxMetafileRecords');
      }
      try {
        _record(fn, size, _Params(b, d, pos + 6, end));
      } on _Short {
        // A record shorter than its parameters: skipped.
      }
      pos = end;
    }

    double ox, oy, ex, ey;
    if (bbL != null && bbR! != bbL && bbB! != bbT!) {
      ox = bbL.toDouble();
      oy = bbT.toDouble();
      ex = (bbR - bbL).toDouble();
      ey = (bbB - bbT).toDouble();
    } else if (refExtX != null && refExtX != 0 && refExtY != 0) {
      ox = refOrgX.toDouble();
      oy = refOrgY.toDouble();
      ex = refExtX!.toDouble();
      ey = refExtY!.toDouble();
    } else if (maxX > minX && maxY > minY) {
      ox = minX.toDouble();
      oy = minY.toDouble();
      ex = (maxX - minX).toDouble();
      ey = (maxY - minY).toDouble();
    } else {
      return null;
    }
    return Metafile(
      format: MetafileFormat.wmf,
      originX: ox,
      originY: oy,
      extentX: ex,
      extentY: ey,
      unitsPerInch: inch > 0 ? inch.toDouble() : null,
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
      final pal = palette ?? lastPalette;
      if (pal == null || idx >= pal.colors.length) return 0;
      return pal.colors[idx];
    }
    return colorRef & 0xFFFFFF;
  }

  void _extent(int x, int y) {
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }

  void _draw(MfRecord r) {
    drawn = true;
    out.add(r);
  }

  void _alloc(MfObject o) {
    var slot = table.indexOf(null);
    if (slot < 0) {
      if (table.length >= limits.maxMetafileObjects) {
        throw const MetafileLimitBreach('maxMetafileObjects');
      }
      table.add(null);
      slot = table.length - 1;
    }
    table[slot] = o;
    out.add(MfCreateObject(slot, o));
  }

  MfObject? _object(int slot) =>
      slot >= 0 && slot < table.length ? table[slot] : null;

  void _checkPoints(int n) {
    if (n > limits.maxMetafilePolyPoints) {
      throw const MetafileLimitBreach('maxMetafilePolyPoints');
    }
  }

  Int32List _points(_Params p, int n) {
    _checkPoints(n);
    final avail = p.remaining ~/ 4;
    final count = n < avail ? n : avail;
    final pts = Int32List(count * 2);
    for (var i = 0; i < count; i++) {
      final x = p.i16(), y = p.i16();
      pts[i * 2] = x;
      pts[i * 2 + 1] = y;
      _extent(x, y);
    }
    bytesHeld += pts.lengthInBytes;
    return pts;
  }

  MfDib? _dib(Uint8List packed, int usage) {
    var dib = splitPackedDib(packed, palIndices: usage == 1);
    if (dib == null) return null;
    if (usage == 1) {
      final pal = palette ?? lastPalette;
      dib = dibWithPalette(dib, pal?.colors ?? Uint32List(0));
      if (dib == null) return null;
    }
    bytesHeld += dib.byteSize;
    return dib;
  }

  /// A device-dependent `Bitmap16` (old BitBlt / pattern brush records) as a
  /// top-down DIB.
  MfDib? _bitmap16(_Params p, {int reserved = 0}) {
    p.i16(); // type
    final w = p.i16();
    final h = p.i16();
    final widthBytes = p.i16();
    p.u8(); // planes
    final bpp = p.u8();
    if (reserved > 0) p.skip(reserved);
    if (w <= 0 || h <= 0 || widthBytes <= 0) return null;
    if (bpp != 1 && bpp != 4 && bpp != 8 && bpp != 24 && bpp != 32) {
      return null;
    }
    final bits = p.rest();
    final stride = ((w * bpp + 31) >> 5) << 2;
    if (widthBytes * h > bits.length) return null;
    final colors = bpp <= 8 ? 1 << bpp : 0;
    final info = Uint8List(40 + colors * 4);
    final id = ByteData.sublistView(info);
    id.setUint32(0, 40, Endian.little);
    id.setInt32(4, w, Endian.little);
    id.setInt32(8, -h, Endian.little);
    id.setUint16(12, 1, Endian.little);
    id.setUint16(14, bpp, Endian.little);
    for (var i = 0; i < colors; i++) {
      // Monochrome: 0 black, 1 white; deeper: a grey ramp.
      final v = colors == 2 ? i * 255 : (i * 255) ~/ (colors - 1);
      info[40 + i * 4] = v;
      info[41 + i * 4] = v;
      info[42 + i * 4] = v;
    }
    final out = Uint8List(stride * h);
    for (var y = 0; y < h; y++) {
      final n = widthBytes < stride ? widthBytes : stride;
      out.setRange(y * stride, y * stride + n, bits, y * widthBytes);
    }
    bytesHeld += info.length + out.length;
    return MfDib(info, out);
  }

  Int32List _regionRects(MfObject? o) => o is MfRegion ? o.rects : Int32List(0);

  // --- records -------------------------------------------------------------

  void _record(int fn, int size, _Params p) {
    switch (fn) {
      case 0x0102: // META_SETBKMODE
        out.add(MfSetValue(MfValue.bkMode, p.u16()));
      case 0x0103: // META_SETMAPMODE
        out.add(MfSetValue(MfValue.mapMode, p.u16()));
      case 0x0104: // META_SETROP2
        out.add(MfSetValue(MfValue.rop2, p.u16()));
      case 0x0106: // META_SETPOLYFILLMODE
        out.add(MfSetValue(MfValue.polyFillMode, p.u16()));
      case 0x0107: // META_SETSTRETCHBLTMODE
        out.add(MfSetValue(MfValue.stretchBltMode, p.u16()));
      case 0x012E: // META_SETTEXTALIGN
        out.add(MfSetValue(MfValue.textAlign, p.u16()));
      case 0x0201: // META_SETBKCOLOR
        out.add(MfSetValue(MfValue.bkColor, _color(p.u32())));
      case 0x0209: // META_SETTEXTCOLOR
        out.add(MfSetValue(MfValue.textColor, _color(p.u32())));
      case 0x020B: // META_SETWINDOWORG
        final y = p.i16(), x = p.i16();
        if (!drawn) {
          refOrgX = x;
          refOrgY = y;
        }
        out.add(MfSetOrgExt(MfOrgExt.windowOrg, x, y));
      case 0x020C: // META_SETWINDOWEXT
        final y = p.i16(), x = p.i16();
        if (refExtX == null && x != 0 && y != 0) {
          refExtX = x;
          refExtY = y;
        }
        out.add(MfSetOrgExt(MfOrgExt.windowExt, x, y));
      case 0x020D: // META_SETVIEWPORTORG
        final y = p.i16(), x = p.i16();
        out.add(MfSetOrgExt(MfOrgExt.viewportOrg, x, y));
      case 0x020E: // META_SETVIEWPORTEXT
        final y = p.i16(), x = p.i16();
        out.add(MfSetOrgExt(MfOrgExt.viewportExt, x, y));
      case 0x020F: // META_OFFSETWINDOWORG
        final y = p.i16(), x = p.i16();
        out.add(MfSetOrgExt(MfOrgExt.offsetWindowOrg, x, y));
      case 0x0211: // META_OFFSETVIEWPORTORG
        final y = p.i16(), x = p.i16();
        out.add(MfSetOrgExt(MfOrgExt.offsetViewportOrg, x, y));
      case 0x0410: // META_SCALEWINDOWEXT
      case 0x0412: // META_SCALEVIEWPORTEXT
        final yDenom = p.i16(), yNum = p.i16();
        final xDenom = p.i16(), xNum = p.i16();
        out.add(
          MfScaleExt(
            viewport: fn == 0x0412,
            xNum: xNum,
            xDenom: xDenom,
            yNum: yNum,
            yDenom: yDenom,
          ),
        );
      case 0x001E: // META_SAVEDC
        if (++depth > limits.maxMetafileSaveDepth) {
          throw const MetafileLimitBreach('maxMetafileSaveDepth');
        }
        out.add(const MfSaveDc());
      case 0x0127: // META_RESTOREDC
        final n = p.i16();
        if (n < 0) {
          depth = depth + n < 0 ? 0 : depth + n;
        } else if (n > 0) {
          depth = n - 1 < depth ? n - 1 : depth;
        }
        out.add(MfRestoreDc(n));

      // Objects.
      case 0x02FA: // META_CREATEPENINDIRECT
        final style = p.u16();
        final w = p.i16();
        p.i16(); // width.y, unused
        final color = _color(p.u32());
        _alloc(MfPen(style: style, width: w.abs().toDouble(), color: color));
      case 0x02FC: // META_CREATEBRUSHINDIRECT
        final style = p.u16();
        final color = _color(p.u32());
        final hatch = p.remaining >= 2 ? p.u16() : 0;
        _alloc(
          MfBrush(
            style: style == Gdi.bsNull || style == Gdi.bsHatched
                ? style
                : Gdi.bsSolid,
            color: color,
            hatch: hatch,
          ),
        );
      case 0x0142: // META_DIBCREATEPATTERNBRUSH
        final style = p.u16();
        final usage = p.u16();
        final dib = _dib(p.rest(), style == Gdi.bsPattern ? 0 : usage);
        if (dib == null) {
          _alloc(const MfBrush(style: Gdi.bsSolid, color: 0x808080));
        } else {
          final mono =
              style == Gdi.bsPattern && parseDibInfo(dib.info)?.bitCount == 1;
          _alloc(MfBrush(style: Gdi.bsDibPattern, pattern: dib, mono: mono));
        }
      case 0x01F9: // META_CREATEPATTERNBRUSH
        // Bitmap16 header, 18 reserved bytes, then the pattern bits.
        final dib = _bitmap16(p, reserved: 18);
        if (dib == null) {
          _alloc(const MfBrush(style: Gdi.bsSolid, color: 0x808080));
        } else {
          final mono = parseDibInfo(dib.info)?.bitCount == 1;
          _alloc(MfBrush(style: Gdi.bsDibPattern, pattern: dib, mono: mono));
        }
      case 0x02FB: // META_CREATEFONTINDIRECT
        _alloc(_font(p));
      case 0x00F7: // META_CREATEPALETTE
        p.u16(); // start (0x0300)
        final n = p.u16();
        final avail = p.remaining ~/ 4;
        final count = n < avail ? n : avail;
        final colors = Uint32List(count);
        for (var i = 0; i < count; i++) {
          final r = p.u8(), g = p.u8(), bl = p.u8();
          p.u8(); // flags
          colors[i] = r | (g << 8) | (bl << 16);
        }
        final pal = MfPalette(colors);
        lastPalette = pal;
        _alloc(pal);
      case 0x06FF: // META_CREATEREGION
        _alloc(_region(p));
      case 0x0037: // META_SETPALENTRIES
        final start = p.u16();
        final n = p.u16();
        final pal = palette ?? lastPalette;
        if (pal != null) {
          final colors = Uint32List.fromList(pal.colors);
          for (var i = 0; i < n && p.remaining >= 4; i++) {
            final r = p.u8(), g = p.u8(), bl = p.u8();
            p.u8();
            if (start + i < colors.length) {
              colors[start + i] = r | (g << 8) | (bl << 16);
            }
          }
          final updated = MfPalette(colors);
          final slot = table.indexOf(pal);
          if (slot >= 0) table[slot] = updated;
          if (identical(palette, pal)) palette = updated;
          if (identical(lastPalette, pal)) lastPalette = updated;
        }
      case 0x012D: // META_SELECTOBJECT
        final slot = p.u16();
        final o = _object(slot);
        if (o is MfRegion) {
          out.add(MfSetClipRegion(Gdi.rgnCopy, o.rects, logical: true));
        } else if (o is MfPalette) {
          palette = o;
        } else {
          out.add(MfSelectObject(slot));
        }
      case 0x0234: // META_SELECTPALETTE
        final o = _object(p.u16());
        if (o is MfPalette) palette = o;
      case 0x01F0: // META_DELETEOBJECT
        final slot = p.u16();
        if (slot < table.length) {
          if (identical(table[slot], palette)) palette = null;
          table[slot] = null;
          out.add(MfDeleteObject(slot));
        }

      // Drawing.
      case 0x0214: // META_MOVETO
        final y = p.i16(), x = p.i16();
        out.add(MfMoveTo(x, y));
      case 0x0213: // META_LINETO
        final y = p.i16(), x = p.i16();
        _extent(x, y);
        _draw(MfLineTo(x, y));
      case 0x0324: // META_POLYGON
      case 0x0325: // META_POLYLINE
        final n = p.i16();
        if (n <= 0) return;
        _draw(
          MfPoly(
            fn == 0x0324 ? MfPolyKind.polygon : MfPolyKind.polyline,
            _points(p, n),
          ),
        );
      case 0x0538: // META_POLYPOLYGON
        final polys = p.u16();
        final counts = Int32List(polys);
        var total = 0;
        for (var i = 0; i < polys; i++) {
          counts[i] = p.u16();
          total += counts[i];
        }
        final pts = _points(p, total);
        if (pts.length ~/ 2 < total) return;
        _draw(MfPolyPoly(closed: true, counts: counts, points: pts));
      case 0x041B: // META_RECTANGLE
      case 0x0418: // META_ELLIPSE
        final bottom = p.i16(), right = p.i16(), top = p.i16(), left = p.i16();
        _extent(left, top);
        _extent(right, bottom);
        _draw(
          MfShape(
            fn == 0x041B ? MfShapeKind.rectangle : MfShapeKind.ellipse,
            left,
            top,
            right,
            bottom,
          ),
        );
      case 0x061C: // META_ROUNDRECT
        final h = p.i16(), w = p.i16();
        final bottom = p.i16(), right = p.i16(), top = p.i16(), left = p.i16();
        _extent(left, top);
        _extent(right, bottom);
        _draw(
          MfShape(
            MfShapeKind.roundRect,
            left,
            top,
            right,
            bottom,
            cornerW: w,
            cornerH: h,
          ),
        );
      case 0x0817: // META_ARC
      case 0x081A: // META_PIE
      case 0x0830: // META_CHORD
        final yEnd = p.i16(), xEnd = p.i16();
        final yStart = p.i16(), xStart = p.i16();
        final bottom = p.i16(), right = p.i16(), top = p.i16(), left = p.i16();
        _extent(left, top);
        _extent(right, bottom);
        _draw(
          MfArc(
            switch (fn) {
              0x0817 => MfArcKind.arc,
              0x081A => MfArcKind.pie,
              _ => MfArcKind.chord,
            },
            left,
            top,
            right,
            bottom,
            xStart,
            yStart,
            xEnd,
            yEnd,
          ),
        );
      case 0x041F: // META_SETPIXEL
        final color = _color(p.u32());
        final y = p.i16(), x = p.i16();
        _extent(x, y);
        _draw(MfSetPixel(x, y, color));
      case 0x0521: // META_TEXTOUT
        final len = p.i16();
        if (len <= 0) return;
        final text = Uint8List.fromList(p.take(len));
        if (len.isOdd) p.skip(1);
        final y = p.i16(), x = p.i16();
        _extent(x, y);
        bytesHeld += text.length;
        _draw(MfText(x: x, y: y, ansi: text));
      case 0x0A32: // META_EXTTEXTOUT
        _extTextOut(p);

      // Clipping.
      case 0x0415: // META_EXCLUDECLIPRECT
      case 0x0416: // META_INTERSECTCLIPRECT
        final bottom = p.i16(), right = p.i16(), top = p.i16(), left = p.i16();
        out.add(MfClipRect(left, top, right, bottom, exclude: fn == 0x0415));
      case 0x0220: // META_OFFSETCLIPRGN
        final y = p.i16(), x = p.i16();
        out.add(MfOffsetClip(x, y));
      case 0x012C: // META_SELECTCLIPREGION
        final o = _object(p.u16());
        out.add(
          MfSetClipRegion(
            Gdi.rgnCopy,
            o is MfRegion ? o.rects : null,
            logical: true,
          ),
        );

      // Regions.
      case 0x0228: // META_FILLREGION
        final rgn = p.u16(), brush = p.u16();
        _draw(
          MfRegionPaint(
            MfRegionOp.fill,
            _regionRects(_object(rgn)),
            brush: brush,
          ),
        );
      case 0x0429: // META_FRAMEREGION
        final rgn = p.u16(), brush = p.u16();
        final h = p.i16(), w = p.i16();
        _draw(
          MfRegionPaint(
            MfRegionOp.frame,
            _regionRects(_object(rgn)),
            brush: brush,
            frameW: w,
            frameH: h,
          ),
        );
      case 0x012B: // META_PAINTREGION
        _draw(MfRegionPaint(MfRegionOp.paint, _regionRects(_object(p.u16()))));
      case 0x012A: // META_INVERTREGION
        _draw(MfRegionPaint(MfRegionOp.invert, _regionRects(_object(p.u16()))));

      // Bitmaps.
      case 0x061D: // META_PATBLT
        final rop = p.u32();
        final h = p.i16(), w = p.i16(), y = p.i16(), x = p.i16();
        _extent(x, y);
        _extent(x + w, y + h);
        _draw(
          MfBlit(
            kind: MfBlitKind.blt,
            rop: rop,
            dstX: x,
            dstY: y,
            dstW: w,
            dstH: h,
          ),
        );
      case 0x0940: // META_DIBBITBLT
      case 0x0922: // META_BITBLT
        final noBitmap = size == (fn >> 8) + 3;
        final rop = p.u32();
        final ySrc = p.i16(), xSrc = p.i16();
        if (noBitmap) p.skip(2);
        final h = p.i16(), w = p.i16(), yDst = p.i16(), xDst = p.i16();
        MfDib? dib;
        if (!noBitmap) {
          dib = fn == 0x0940 ? _dib(p.rest(), 0) : _bitmap16(p);
        }
        _extent(xDst, yDst);
        _extent(xDst + w, yDst + h);
        _draw(
          MfBlit(
            kind: MfBlitKind.blt,
            rop: rop,
            dstX: xDst,
            dstY: yDst,
            dstW: w,
            dstH: h,
            srcX: xSrc,
            srcY: ySrc,
            srcW: w,
            srcH: h,
            dib: dib,
          ),
        );
      case 0x0B41: // META_DIBSTRETCHBLT
      case 0x0B23: // META_STRETCHBLT
        final noBitmap = size == (fn >> 8) + 3;
        final rop = p.u32();
        final srcH = p.i16(), srcW = p.i16(), ySrc = p.i16(), xSrc = p.i16();
        if (noBitmap) p.skip(2);
        final h = p.i16(), w = p.i16(), yDst = p.i16(), xDst = p.i16();
        MfDib? dib;
        if (!noBitmap) {
          dib = fn == 0x0B41 ? _dib(p.rest(), 0) : _bitmap16(p);
        }
        _extent(xDst, yDst);
        _extent(xDst + w, yDst + h);
        _draw(
          MfBlit(
            kind: MfBlitKind.blt,
            rop: rop,
            dstX: xDst,
            dstY: yDst,
            dstW: w,
            dstH: h,
            srcX: xSrc,
            srcY: ySrc,
            srcW: srcW,
            srcH: srcH,
            dib: dib,
          ),
        );
      case 0x0F43: // META_STRETCHDIB
        final rop = p.u32();
        final usage = p.u16();
        final srcH = p.i16(), srcW = p.i16(), ySrc = p.i16(), xSrc = p.i16();
        final h = p.i16(), w = p.i16(), yDst = p.i16(), xDst = p.i16();
        final dib = _dib(p.rest(), usage);
        _extent(xDst, yDst);
        _extent(xDst + w, yDst + h);
        _draw(
          MfBlit(
            kind: MfBlitKind.dibits,
            rop: rop,
            dstX: xDst,
            dstY: yDst,
            dstW: w,
            dstH: h,
            srcX: xSrc,
            srcY: ySrc,
            srcW: srcW,
            srcH: srcH,
            dib: dib,
          ),
        );
      case 0x0D33: // META_SETDIBTODEV
        final usage = p.u16();
        p.u16(); // scan count
        p.u16(); // start scan
        final yDib = p.i16(), xDib = p.i16();
        final h = p.i16(), w = p.i16(), yDst = p.i16(), xDst = p.i16();
        final dib = _dib(p.rest(), usage);
        _extent(xDst, yDst);
        _draw(
          MfBlit(
            kind: MfBlitKind.toDevice,
            rop: 0x00CC0020,
            dstX: xDst,
            dstY: yDst,
            dstW: w,
            dstH: h,
            srcX: xDib,
            srcY: yDib,
            srcW: w,
            srcH: h,
            dib: dib,
          ),
        );

      case 0x0626: // META_ESCAPE (comments, printer escapes): ignored
        break;
      default:
        // Unknown object creators still take a slot, so later indexes stay
        // right.
        final low = fn & 0xFF;
        if (low >= 0xF7 && low <= 0xFF) _alloc(const MfOtherObject());
    }
  }

  MfFont _font(_Params p) {
    final height = p.i16();
    final width = p.i16();
    final esc = p.i16();
    final orient = p.i16();
    final weight = p.i16();
    final italic = p.u8();
    final underline = p.u8();
    final strike = p.u8();
    final charSet = p.u8();
    p.skip(4); // precision, clip precision, quality, pitch and family
    final name = <int>[];
    while (p.remaining > 0 && name.length < 32) {
      final c = p.u8();
      if (c == 0) break;
      name.add(c);
    }
    final face = decodeCp1252(name).trim();
    if (face.isNotEmpty) faces.add(face);
    return MfFont(
      height: height,
      width: width,
      escapement: esc,
      orientation: orient,
      weight: weight,
      italic: italic != 0,
      underline: underline != 0,
      strikeOut: strike != 0,
      charSet: charSet,
      face: face,
    );
  }

  MfRegion _region(_Params p) {
    p.i16(); // nextInChain
    p.i16(); // objectType
    p.i32(); // objectCount
    p.i16(); // regionSize
    final scans = p.i16();
    p.i16(); // maxScan
    final bl = p.i16(), bt = p.i16(), br = p.i16(), bb = p.i16();
    final rects = <int>[];
    try {
      for (var s = 0; s < scans; s++) {
        final count = p.u16();
        final top = p.i16(), bottom = p.i16();
        for (var i = 0; i + 1 < count; i += 2) {
          final l = p.i16(), r = p.i16();
          rects.addAll([l, top, r, bottom]);
        }
        p.u16(); // count2
      }
    } on _Short {
      // Keep the scans that were complete.
    }
    if (rects.isEmpty && br > bl && bb > bt) rects.addAll([bl, bt, br, bb]);
    final list = Int32List.fromList(rects);
    bytesHeld += list.lengthInBytes;
    return MfRegion(list);
  }

  void _extTextOut(_Params p) {
    final y = p.i16(), x = p.i16();
    final len = p.i16();
    final opts = p.u16();
    if (len < 0) return;
    final strBytes = (len + 1) & ~1;
    var hasRect = opts & (Gdi.etoOpaque | Gdi.etoClipped) != 0;
    if (!hasRect) {
      // Some writers store the rectangle anyway; the record size tells.
      final rest = p.remaining;
      hasRect = rest == 8 + strBytes || rest == 8 + strBytes + 2 * len;
    }
    Int32List? rect;
    if (hasRect) {
      final l = p.i16(), t = p.i16(), r = p.i16(), btm = p.i16();
      rect = Int32List.fromList([l, t, r, btm]);
    }
    final text = Uint8List.fromList(p.take(len));
    if (len.isOdd && p.remaining > 0) p.skip(1);
    Int32List? dx;
    if (len > 0 && p.remaining >= len * 2) {
      dx = Int32List(len);
      for (var i = 0; i < len; i++) {
        dx[i] = p.i16();
      }
    }
    _extent(x, y);
    bytesHeld += text.length + (dx?.lengthInBytes ?? 0);
    if (len == 0 && rect == null) return;
    _draw(MfText(x: x, y: y, ansi: text, options: opts, rect: rect, dx: dx));
  }
}
