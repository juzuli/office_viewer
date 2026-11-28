import 'dart:typed_data';

/// A minimal reader of embedded TrueType fonts: glyph bounding boxes from
/// `glyf` headers and the code → glyph mapping from `cmap`. Used to size
/// glyph boxes like other PDF text extractors do. Never throws.
final class TrueTypeFont {
  TrueTypeFont._(
    this._d,
    this.unitsPerEm,
    this.numGlyphs,
    this._locaOff,
    this._glyfOff,
    this._glyfLen,
    this._longLoca,
    this._cmaps,
  );

  final ByteData _d;
  final int unitsPerEm;
  final int numGlyphs;
  final int _locaOff;
  final int _glyfOff;
  final int _glyfLen;
  final bool _longLoca;
  final List<_CmapSub> _cmaps;

  static TrueTypeFont? parse(Uint8List data) {
    try {
      return _parse(data);
    } on Object {
      return null;
    }
  }

  static TrueTypeFont? _parse(Uint8List data) {
    if (data.length < 12) return null;
    final d = ByteData.sublistView(data);
    final tag = d.getUint32(0);
    if (tag != 0x00010000 && tag != 0x74727565 /* true */ ) return null;
    final n = d.getUint16(4);
    final tables = <String, (int, int)>{};
    for (var i = 0; i < n && 12 + i * 16 + 16 <= data.length; i++) {
      final o = 12 + i * 16;
      final name = String.fromCharCodes(data, o, o + 4);
      tables[name] = (d.getUint32(o + 8), d.getUint32(o + 12));
    }
    final head = tables['head'];
    final maxp = tables['maxp'];
    final loca = tables['loca'];
    final glyf = tables['glyf'];
    if (head == null || maxp == null || loca == null || glyf == null) {
      return null;
    }
    final upem = d.getUint16(head.$1 + 18);
    final longLoca = d.getInt16(head.$1 + 50) != 0;
    final numGlyphs = d.getUint16(maxp.$1 + 4);
    final cmaps = <_CmapSub>[];
    final cmap = tables['cmap'];
    if (cmap != null) {
      final nt = d.getUint16(cmap.$1 + 2);
      for (var i = 0; i < nt && i < 32; i++) {
        final o = cmap.$1 + 4 + i * 8;
        final pid = d.getUint16(o);
        final eid = d.getUint16(o + 2);
        final off = cmap.$1 + d.getUint32(o + 4);
        if (off + 4 <= data.length) {
          cmaps.add(_CmapSub(pid, eid, off, d.getUint16(off)));
        }
      }
    }
    if (upem == 0) return null;
    return TrueTypeFont._(
      d,
      upem,
      numGlyphs,
      loca.$1,
      glyf.$1,
      glyf.$2,
      longLoca,
      cmaps,
    );
  }

  /// `(xMin, yMin, xMax, yMax)` of glyph [gid] in em, or null for empty or
  /// unknown glyphs.
  (double, double, double, double)? inkBox(int gid) {
    try {
      if (gid < 0 || gid >= numGlyphs) return null;
      final int a, b;
      if (_longLoca) {
        a = _d.getUint32(_locaOff + gid * 4);
        b = _d.getUint32(_locaOff + gid * 4 + 4);
      } else {
        a = _d.getUint16(_locaOff + gid * 2) * 2;
        b = _d.getUint16(_locaOff + gid * 2 + 2) * 2;
      }
      if (b <= a || a + 10 > _glyfLen) return null;
      final xMin = _d.getInt16(_glyfOff + a + 2);
      final yMin = _d.getInt16(_glyfOff + a + 4);
      final xMax = _d.getInt16(_glyfOff + a + 6);
      final yMax = _d.getInt16(_glyfOff + a + 8);
      if (yMax <= yMin) return null;
      return (
        xMin / unitsPerEm,
        yMin / unitsPerEm,
        xMax / unitsPerEm,
        yMax / unitsPerEm,
      );
    } on Object {
      return null;
    }
  }

  /// Looks up [code] (a Unicode value or a symbolic code) in the best
  /// available cmap subtable. Returns 0 when not found.
  int glyphFor(int code, {bool symbolic = false}) {
    try {
      if (!symbolic) {
        for (final c in _cmaps) {
          if ((c.pid == 3 && (c.eid == 1 || c.eid == 10)) || c.pid == 0) {
            final g = _lookup(c, code);
            if (g != 0) return g;
          }
        }
      }
      for (final c in _cmaps) {
        if (c.pid == 3 && c.eid == 0) {
          for (final base in const [0xF000, 0, 0xF100, 0xF200]) {
            final g = _lookup(c, base + code);
            if (g != 0) return g;
          }
        }
      }
      for (final c in _cmaps) {
        if (c.pid == 1) {
          final g = _lookup(c, code);
          if (g != 0) return g;
        }
      }
      if (symbolic) {
        for (final c in _cmaps) {
          if (c.pid == 3 && c.eid == 1) {
            final g = _lookup(c, code);
            if (g != 0) return g;
          }
        }
      }
    } on Object {
      return 0;
    }
    return 0;
  }

  int _lookup(_CmapSub c, int code) {
    final d = _d;
    final o = c.offset;
    switch (c.format) {
      case 0:
        if (code < 0 || code > 255) return 0;
        return d.getUint8(o + 6 + code);
      case 4:
        if (code > 0xFFFF) return 0;
        final segX2 = d.getUint16(o + 6);
        final endO = o + 14;
        final startO = endO + segX2 + 2;
        final deltaO = startO + segX2;
        final rangeO = deltaO + segX2;
        for (var i = 0; i < segX2; i += 2) {
          final end = d.getUint16(endO + i);
          if (code > end) continue;
          final start = d.getUint16(startO + i);
          if (code < start) return 0;
          final delta = d.getInt16(deltaO + i);
          final ro = d.getUint16(rangeO + i);
          if (ro == 0) return (code + delta) & 0xFFFF;
          final p = rangeO + i + ro + (code - start) * 2;
          final g = d.getUint16(p);
          return g == 0 ? 0 : (g + delta) & 0xFFFF;
        }
        return 0;
      case 6:
        final first = d.getUint16(o + 6);
        final count = d.getUint16(o + 8);
        if (code < first || code >= first + count) return 0;
        return d.getUint16(o + 10 + (code - first) * 2);
      case 12:
        final ng = d.getUint32(o + 12);
        for (var i = 0; i < ng && i < 100000; i++) {
          final g = o + 16 + i * 12;
          final s = d.getUint32(g);
          final e = d.getUint32(g + 4);
          if (code < s) return 0;
          if (code <= e) return d.getUint32(g + 8) + (code - s);
        }
        return 0;
    }
    return 0;
  }
}

final class _CmapSub {
  _CmapSub(this.pid, this.eid, this.offset, this.format);
  final int pid;
  final int eid;
  final int offset;
  final int format;
}
