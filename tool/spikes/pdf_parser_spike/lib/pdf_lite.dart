// Spike (c): minimal pure-Dart PDF structure reader.
//
// Reads trailer + xref (classic tables, xref streams with Flate and PNG
// predictors, hybrid /XRefStm, /Prev chains), object streams, the page tree
// (inherited MediaBox/Rotate) and reports page count, MediaBox and rotation.
// If the xref path fails it falls back to a whole-file scan ("repair").
// No decryption: encrypted files whose page tree is plaintext still work.
//
// Throwaway code: favours brevity over completeness.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

class PdfName {
  const PdfName(this.value);
  final String value;
  @override
  String toString() => '/$value';
  @override
  bool operator ==(Object o) => o is PdfName && o.value == value;
  @override
  int get hashCode => value.hashCode;
}

class PdfRef {
  const PdfRef(this.num, this.gen);
  final int num;
  final int gen;
  @override
  String toString() => '$num $gen R';
}

class PdfStr {
  PdfStr(this.bytes);
  final Uint8List bytes;
}

class PdfKeyword {
  const PdfKeyword(this.value);
  final String value;
}

typedef PdfDict = Map<String, Object?>;

class PdfStream {
  PdfStream(this.dict, this.raw);
  final PdfDict dict;
  final Uint8List raw;
}

class PdfParseError implements Exception {
  PdfParseError(this.message);
  final String message;
  @override
  String toString() => 'PdfParseError: $message';
}

class _NeedsRepair implements Exception {
  _NeedsRepair(this.why);
  final String why;
}

bool _isWs(int c) =>
    c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;
bool _isDelim(int c) =>
    c == 0x28 ||
    c == 0x29 ||
    c == 0x3C ||
    c == 0x3E ||
    c == 0x5B ||
    c == 0x5D ||
    c == 0x7B ||
    c == 0x7D ||
    c == 0x2F ||
    c == 0x25;
bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

class Lexer {
  Lexer(this.b, [this.pos = 0]);
  final Uint8List b;
  int pos;

  bool get eof => pos >= b.length;

  void skipWs() {
    while (pos < b.length) {
      final c = b[pos];
      if (_isWs(c)) {
        pos++;
      } else if (c == 0x25) {
        while (pos < b.length && b[pos] != 10 && b[pos] != 13) {
          pos++;
        }
      } else {
        break;
      }
    }
  }

  /// Reads one object (numbers followed by `G R` become [PdfRef]).
  Object? readObject({bool allowRef = true}) {
    skipWs();
    if (eof) throw PdfParseError('unexpected EOF');
    final c = b[pos];
    if (c == 0x2F) return _name();
    if (c == 0x28) return _literalString();
    if (c == 0x3C) {
      if (pos + 1 < b.length && b[pos + 1] == 0x3C) return _dict();
      return _hexString();
    }
    if (c == 0x5B) return _array();
    if (_isDigit(c) || c == 0x2B || c == 0x2D || c == 0x2E) {
      final n = _number();
      if (allowRef && n is int && n >= 0) {
        final save = pos;
        skipWs();
        if (pos < b.length && _isDigit(b[pos])) {
          final g = _number();
          skipWs();
          if (g is int &&
              pos < b.length &&
              b[pos] == 0x52 &&
              (pos + 1 >= b.length ||
                  _isWs(b[pos + 1]) ||
                  _isDelim(b[pos + 1]))) {
            pos++;
            return PdfRef(n, g);
          }
        }
        pos = save;
      }
      return n;
    }
    if (c == 0x3E && pos + 1 < b.length && b[pos + 1] == 0x3E) {
      pos += 2;
      return const PdfKeyword('>>');
    }
    if (c == 0x5D) {
      pos++;
      return const PdfKeyword(']');
    }
    final start = pos;
    while (pos < b.length && !_isWs(b[pos]) && !_isDelim(b[pos])) {
      pos++;
    }
    if (pos == start) {
      pos++;
      return PdfKeyword(String.fromCharCode(c));
    }
    final w = latin1.decode(b.sublist(start, pos));
    return switch (w) {
      'true' => true,
      'false' => false,
      'null' => null,
      _ => PdfKeyword(w),
    };
  }

  num _number() {
    final start = pos;
    if (b[pos] == 0x2B || b[pos] == 0x2D) pos++;
    var real = false;
    while (pos < b.length &&
        (_isDigit(b[pos]) || b[pos] == 0x2E || b[pos] == 0x2D)) {
      if (b[pos] == 0x2E) real = true;
      pos++;
    }
    var s = latin1.decode(b.sublist(start, pos));
    if (s.contains('-') && s.lastIndexOf('-') > 0) {
      s = s.substring(0, s.indexOf('-', 1)); // "0.0-5" style garbage
    }
    if (real) return double.tryParse(s) ?? 0.0;
    return int.tryParse(s) ?? (double.tryParse(s)?.toInt() ?? 0);
  }

  PdfName _name() {
    pos++;
    final out = <int>[];
    while (pos < b.length && !_isWs(b[pos]) && !_isDelim(b[pos])) {
      if (b[pos] == 0x23 && pos + 2 < b.length) {
        final v = int.tryParse(
          latin1.decode(b.sublist(pos + 1, pos + 3)),
          radix: 16,
        );
        if (v != null) {
          out.add(v);
          pos += 3;
          continue;
        }
      }
      out.add(b[pos++]);
    }
    return PdfName(latin1.decode(out));
  }

  PdfStr _literalString() {
    pos++;
    var depth = 1;
    final out = <int>[];
    while (pos < b.length && depth > 0) {
      final c = b[pos++];
      if (c == 0x5C) {
        if (pos >= b.length) break;
        final e = b[pos++];
        switch (e) {
          case 0x6E:
            out.add(10);
          case 0x72:
            out.add(13);
          case 0x74:
            out.add(9);
          case 0x62:
            out.add(8);
          case 0x66:
            out.add(12);
          case 10:
            break;
          case 13:
            if (pos < b.length && b[pos] == 10) pos++;
          default:
            if (e >= 0x30 && e <= 0x37) {
              var v = e - 0x30;
              for (
                var i = 0;
                i < 2 && pos < b.length && b[pos] >= 0x30 && b[pos] <= 0x37;
                i++
              ) {
                v = v * 8 + (b[pos++] - 0x30);
              }
              out.add(v & 255);
            } else {
              out.add(e);
            }
        }
      } else if (c == 0x28) {
        depth++;
        out.add(c);
      } else if (c == 0x29) {
        depth--;
        if (depth > 0) out.add(c);
      } else {
        out.add(c);
      }
    }
    return PdfStr(Uint8List.fromList(out));
  }

  PdfStr _hexString() {
    pos++;
    final digits = <int>[];
    while (pos < b.length && b[pos] != 0x3E) {
      final v = int.tryParse(String.fromCharCode(b[pos]), radix: 16);
      if (v != null) digits.add(v);
      pos++;
    }
    pos++;
    if (digits.length.isOdd) digits.add(0);
    return PdfStr(
      Uint8List.fromList([
        for (var i = 0; i < digits.length; i += 2)
          digits[i] * 16 + digits[i + 1],
      ]),
    );
  }

  List<Object?> _array() {
    pos++;
    final out = <Object?>[];
    while (true) {
      skipWs();
      if (eof) throw PdfParseError('unterminated array');
      if (b[pos] == 0x5D) {
        pos++;
        return out;
      }
      final o = readObject();
      if (o is PdfKeyword) {
        if (o.value == ']') return out;
        throw PdfParseError('keyword ${o.value} in array');
      }
      out.add(o);
    }
  }

  PdfDict _dict() {
    pos += 2;
    final out = <String, Object?>{};
    while (true) {
      skipWs();
      if (eof) throw PdfParseError('unterminated dict');
      if (b[pos] == 0x3E && pos + 1 < b.length && b[pos + 1] == 0x3E) {
        pos += 2;
        return out;
      }
      final k = readObject(allowRef: false);
      if (k is! PdfName) throw PdfParseError('dict key is not a name: $k');
      final v = readObject();
      if (v is PdfKeyword) {
        if (v.value == '>>') {
          out[k.value] = null;
          return out;
        }
        throw PdfParseError('keyword ${v.value} as dict value');
      }
      out[k.value] = v;
    }
  }
}

class XrefEntry {
  XrefEntry(this.type, this.a, this.b);
  final int type; // 0 free, 1 offset, 2 in object stream
  final int a; // offset | objstm number
  final int b; // gen | index in objstm
}

class PageInfo {
  PageInfo(this.mediaBox, this.rotation);
  final List<double> mediaBox; // normalised x0 y0 x1 y1
  final int rotation; // 0, 90, 180, 270
}

class PdfSummary {
  PdfSummary(this.pages, this.encrypted, this.repaired, this.notes);
  final List<PageInfo> pages;
  final bool encrypted;
  final bool repaired;
  final List<String> notes;
}

class PdfLite {
  PdfLite._(this.data, this.base);

  /// Parses [bytes] and returns the page summary. Throws [PdfParseError].
  static PdfSummary summarize(Uint8List bytes) {
    final base = _headerOffset(bytes);
    final pdf = PdfLite._(bytes, base);
    try {
      pdf._loadXrefChain();
      final pages = pdf._pages();
      if (pages.isEmpty) throw _NeedsRepair('no pages through xref');
      return PdfSummary(pages, pdf._encrypted, false, pdf.notes);
    } on _NeedsRepair catch (e) {
      pdf.notes.add('repair: ${e.why}');
    } on PdfParseError catch (e) {
      pdf.notes.add('repair: ${e.message}');
    } on Object catch (e) {
      // Casts / range errors on damaged input: same recovery path.
      pdf.notes.add('repair: ${e.runtimeType}');
    }
    final fresh = PdfLite._(bytes, base)..notes.addAll(pdf.notes);
    try {
      fresh._reconstruct();
      final pages = fresh._pages();
      if (pages.isEmpty) throw PdfParseError('no pages after repair');
      return PdfSummary(pages, fresh._encrypted, true, fresh.notes);
    } on PdfParseError {
      rethrow;
    } on Object catch (e) {
      throw PdfParseError('unrecoverable (${e.runtimeType})');
    }
  }

  final Uint8List data;
  final int base;
  final List<String> notes = [];
  final Map<int, XrefEntry> _xref = {};
  final Map<int, Object?> _cache = {};
  final Map<int, Map<int, Object?>> _objStms = {};
  PdfDict _trailer = {};
  bool _encrypted = false;

  static int _headerOffset(Uint8List b) {
    final limit = b.length < 1024 ? b.length : 1024;
    for (var i = 0; i + 5 <= limit; i++) {
      if (b[i] == 0x25 &&
          b[i + 1] == 0x50 &&
          b[i + 2] == 0x44 &&
          b[i + 3] == 0x46 &&
          b[i + 4] == 0x2D) {
        return i;
      }
    }
    return 0;
  }

  // ------------------------------------------------------------------ xref
  int _findStartXref() {
    final from = data.length > 2048 ? data.length - 2048 : 0;
    final tail = latin1.decode(data.sublist(from));
    final i = tail.lastIndexOf('startxref');
    if (i < 0) throw _NeedsRepair('no startxref');
    final lx = Lexer(data, from + i + 9);
    final v = lx.readObject(allowRef: false);
    if (v is! int) throw _NeedsRepair('bad startxref');
    return v;
  }

  void _loadXrefChain() {
    var pos = _findStartXref();
    final seen = <int>{};
    var first = true;
    while (true) {
      if (!seen.add(pos)) throw _NeedsRepair('xref /Prev loop');
      final trailer = _readXrefSection(base + pos);
      if (first) {
        _trailer = trailer;
        first = false;
      }
      final xs = trailer['XRefStm'];
      if (xs is int) {
        _readXrefSection(
          base + xs,
        ); // hybrid: stream entries sit between table and /Prev
      }
      final prev = trailer['Prev'];
      if (prev is int) {
        pos = prev;
      } else if (prev is double) {
        pos = prev.toInt();
      } else {
        break;
      }
    }
    if (_trailer['Root'] is! PdfRef) throw _NeedsRepair('trailer has no /Root');
    _encrypted = _trailer['Encrypt'] != null;
  }

  PdfDict _readXrefSection(int at) {
    if (at < 0 || at >= data.length) {
      throw _NeedsRepair('xref offset out of range');
    }
    final lx = Lexer(data, at);
    lx.skipWs();
    if (lx.pos + 4 <= data.length &&
        latin1.decode(data.sublist(lx.pos, lx.pos + 4)) == 'xref') {
      lx.pos += 4;
      while (true) {
        final t = lx.readObject(allowRef: false);
        if (t is PdfKeyword && t.value == 'trailer') break;
        if (t is! int) throw _NeedsRepair('bad xref subsection');
        final count = lx.readObject(allowRef: false);
        if (count is! int) throw _NeedsRepair('bad xref count');
        for (var i = 0; i < count; i++) {
          final off = lx.readObject(allowRef: false);
          final gen = lx.readObject(allowRef: false);
          final kind = lx.readObject(allowRef: false);
          if (off is! int || gen is! int || kind is! PdfKeyword) {
            throw _NeedsRepair('bad xref entry');
          }
          _xref.putIfAbsent(
            t + i,
            () => kind.value == 'n'
                ? XrefEntry(1, off, gen)
                : XrefEntry(0, 0, gen),
          );
        }
      }
      final tr = lx.readObject();
      if (tr is! PdfDict) throw _NeedsRepair('bad trailer');
      return tr;
    }
    // Xref stream: "N G obj << /Type /XRef ... >> stream".
    final obj = _readIndirectAt(at, expectNum: null);
    if (obj is! PdfStream || (obj.dict['Type'] as PdfName?)?.value != 'XRef') {
      throw _NeedsRepair('startxref does not point at an xref table or stream');
    }
    final d = obj.dict;
    final w = (d['W'] as List).cast<int>();
    final size = d['Size'] as int;
    final index = d['Index'] != null
        ? (d['Index'] as List).cast<int>()
        : [0, size];
    final bytes = _decodeStream(obj);
    final rowLen = w[0] + w[1] + w[2];
    var p = 0;
    int field(int width, int dflt) {
      if (width == 0) return dflt;
      var v = 0;
      for (var i = 0; i < width; i++) {
        v = (v << 8) | bytes[p++];
      }
      return v;
    }

    for (var s = 0; s + 1 < index.length; s += 2) {
      for (var i = 0; i < index[s + 1]; i++) {
        if (p + rowLen > bytes.length) {
          throw _NeedsRepair('xref stream too short');
        }
        final t = field(w[0], 1);
        final a = field(w[1], 0);
        final b = field(w[2], 0);
        _xref.putIfAbsent(
          index[s] + i,
          () => XrefEntry(t == 1 ? 1 : (t == 2 ? 2 : 0), a, b),
        );
      }
    }
    return d;
  }

  // --------------------------------------------------------------- objects
  Object? _readIndirectAt(int at, {int? expectNum}) {
    final lx = Lexer(data, at);
    final n = lx.readObject(allowRef: false);
    final g = lx.readObject(allowRef: false);
    final k = lx.readObject(allowRef: false);
    if (n is! int || g is! int || k is! PdfKeyword || k.value != 'obj') {
      throw _NeedsRepair('no "N G obj" at $at');
    }
    if (expectNum != null && n != expectNum) {
      throw _NeedsRepair('object number mismatch at $at: $n != $expectNum');
    }
    final v = lx.readObject();
    if (v is PdfDict) {
      final save = lx.pos;
      lx.skipWs();
      if (lx.pos + 6 <= data.length &&
          latin1.decode(data.sublist(lx.pos, lx.pos + 6)) == 'stream') {
        lx.pos += 6;
        if (lx.pos < data.length && data[lx.pos] == 13) lx.pos++;
        if (lx.pos < data.length && data[lx.pos] == 10) lx.pos++;
        final start = lx.pos;
        var len = v['Length'];
        if (len is PdfRef) len = _resolve(len);
        var end = -1;
        if (len is int && start + len <= data.length) {
          // Trust /Length only when "endstream" follows.
          final probe = Lexer(data, start + len)..skipWs();
          if (probe.pos + 9 <= data.length &&
              latin1.decode(data.sublist(probe.pos, probe.pos + 9)) ==
                  'endstream') {
            end = start + len;
          }
        }
        if (end < 0) {
          end = _indexOf(latin1.encode('endstream'), start);
          if (end < 0) throw _NeedsRepair('unterminated stream');
          if (end > start && data[end - 1] == 10) end--;
          if (end > start && data[end - 1] == 13) end--;
        }
        return PdfStream(v, Uint8List.sublistView(data, start, end));
      }
      lx.pos = save;
    }
    return v;
  }

  int _indexOf(List<int> pat, int from) {
    outer:
    for (var i = from; i + pat.length <= data.length; i++) {
      for (var j = 0; j < pat.length; j++) {
        if (data[i + j] != pat[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  Object? _resolve(Object? v, [int depth = 0]) {
    if (v is! PdfRef) return v;
    if (depth > 32) throw PdfParseError('reference chain too deep');
    if (_cache.containsKey(v.num)) return _resolve(_cache[v.num], depth + 1);
    final e = _xref[v.num];
    Object? o;
    if (e == null || e.type == 0) {
      o = null;
    } else if (e.type == 1) {
      o = _readIndirectAt(base + e.a, expectNum: v.num);
    } else {
      o = _fromObjStm(e.a, v.num);
    }
    _cache[v.num] = o;
    return _resolve(o, depth + 1);
  }

  Object? _fromObjStm(int stmNum, int objNum) {
    final members = _objStms.putIfAbsent(stmNum, () {
      final s = _resolve(PdfRef(stmNum, 0));
      if (s is! PdfStream) throw _NeedsRepair('object stream $stmNum missing');
      final bytes = _decodeStream(s);
      final n = s.dict['N'] as int;
      final first = s.dict['First'] as int;
      final lx = Lexer(bytes);
      final pairs = <(int, int)>[];
      for (var i = 0; i < n; i++) {
        final a = lx.readObject(allowRef: false);
        final b = lx.readObject(allowRef: false);
        if (a is! int || b is! int) {
          throw _NeedsRepair('bad object stream header');
        }
        pairs.add((a, b));
      }
      final out = <int, Object?>{};
      for (final (num, off) in pairs) {
        out[num] = Lexer(bytes, first + off).readObject();
      }
      return out;
    });
    if (!members.containsKey(objNum)) {
      throw _NeedsRepair('object $objNum not in stream $stmNum');
    }
    return members[objNum];
  }

  Uint8List _decodeStream(PdfStream s) {
    var data = s.raw;
    final f = _resolve(s.dict['Filter']);
    final filters = f == null ? <Object?>[] : (f is List ? f : [f]);
    final dp = _resolve(s.dict['DecodeParms'] ?? s.dict['DP']);
    final parms = dp is List ? dp : [dp];
    for (var i = 0; i < filters.length; i++) {
      final name = (_resolve(filters[i]) as PdfName).value;
      if (name != 'FlateDecode' && name != 'Fl') {
        throw PdfParseError('unsupported filter $name');
      }
      data = Uint8List.fromList(const ZLibDecoder().decodeBytes(data));
      final p = i < parms.length ? _resolve(parms[i]) : null;
      if (p is PdfDict) data = _predictor(data, p);
    }
    return data;
  }

  Uint8List _predictor(Uint8List d, PdfDict p) {
    final pred = (_resolve(p['Predictor']) as int?) ?? 1;
    if (pred < 10) return d;
    final colors = (_resolve(p['Colors']) as int?) ?? 1;
    final bpc = (_resolve(p['BitsPerComponent']) as int?) ?? 8;
    final cols = (_resolve(p['Columns']) as int?) ?? 1;
    final bpp = (colors * bpc + 7) ~/ 8;
    final rowLen = (colors * bpc * cols + 7) ~/ 8;
    final rows = d.length ~/ (rowLen + 1);
    final out = Uint8List(rows * rowLen);
    var prev = Uint8List(rowLen);
    for (var r = 0; r < rows; r++) {
      final ft = d[r * (rowLen + 1)];
      final src = Uint8List.sublistView(
        d,
        r * (rowLen + 1) + 1,
        (r + 1) * (rowLen + 1),
      );
      final cur = Uint8List(rowLen);
      for (var i = 0; i < rowLen; i++) {
        final a = i >= bpp ? cur[i - bpp] : 0;
        final b = prev[i];
        final c = i >= bpp ? prev[i - bpp] : 0;
        final x = src[i];
        cur[i] = switch (ft) {
          0 => x,
          1 => (x + a) & 255,
          2 => (x + b) & 255,
          3 => (x + ((a + b) >> 1)) & 255,
          4 => (x + _paeth(a, b, c)) & 255,
          _ => throw PdfParseError('bad PNG filter $ft'),
        };
      }
      out.setRange(r * rowLen, (r + 1) * rowLen, cur);
      prev = cur;
    }
    return out;
  }

  static int _paeth(int a, int b, int c) {
    final p = a + b - c;
    final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
    if (pa <= pb && pa <= pc) return a;
    return pb <= pc ? b : c;
  }

  // -------------------------------------------------------------- repair
  void _reconstruct() {
    _xref.clear();
    _cache.clear();
    _objStms.clear();
    final text = latin1.decode(data);
    final objRe = RegExp(r'(?:^|[\r\n\s>\]])(\d{1,10})\s+(\d{1,5})\s+obj\b');
    final starts = <int, int>{};
    for (final m in objRe.allMatches(text)) {
      final numStart =
          m.start + (m.group(0)!.length - m.group(0)!.trimLeft().length);
      starts[int.parse(m.group(1)!)] = numStart - base;
    }
    starts.forEach((n, off) => _xref[n] = XrefEntry(1, off, 0));
    // Trailer dictionaries (classic) and XRef stream dictionaries: last Root wins.
    PdfDict best = {};
    for (final m in RegExp('trailer').allMatches(text)) {
      try {
        final o = Lexer(data, m.end).readObject();
        if (o is PdfDict && o['Root'] != null) best = {...best, ...o};
      } catch (_) {}
    }
    final objstms = <int>[];
    for (final e
        in starts.entries.toList()
          ..sort((a, b) => a.value.compareTo(b.value))) {
      try {
        final o = _readIndirectAt(base + e.value, expectNum: e.key);
        if (o is PdfStream) {
          final t = (o.dict['Type'] as PdfName?)?.value;
          if (t == 'XRef' && o.dict['Root'] != null) {
            best = {...best, ...o.dict};
          }
          if (t == 'ObjStm') objstms.add(e.key);
        }
        _cache[e.key] = o;
      } catch (_) {
        _cache.remove(e.key);
      }
    }
    // Members of object streams (only where no top-level object exists).
    for (final sn in objstms) {
      try {
        final s = _cache[sn] as PdfStream;
        final bytes = _decodeStream(s);
        final n = s.dict['N'] as int;
        final lx = Lexer(bytes);
        for (var i = 0; i < n; i++) {
          final a = lx.readObject(allowRef: false) as int;
          lx.readObject(allowRef: false);
          if (!starts.containsKey(a)) _xref[a] = XrefEntry(2, sn, i);
        }
      } catch (_) {}
    }
    _cache.clear(); // re-resolve lazily so ObjStm members and streams resolve uniformly
    if (best['Root'] is! PdfRef) {
      // Last resort: find a /Type /Catalog dictionary.
      for (final n in _xref.keys.toList()..sort()) {
        try {
          final o = _resolve(PdfRef(n, 0));
          if (o is PdfDict && (o['Type'] as PdfName?)?.value == 'Catalog') {
            best['Root'] = PdfRef(n, 0);
          }
        } catch (_) {}
      }
    }
    if (best['Root'] is! PdfRef) {
      throw PdfParseError('repair: no catalog found');
    }
    _trailer = best;
    _encrypted = best['Encrypt'] != null;
  }

  // ------------------------------------------------------------ page tree
  List<double>? _box(Object? v) {
    v = _resolve(v);
    if (v is! List || v.length < 4) return null;
    final out = <double>[];
    for (var i = 0; i < 4; i++) {
      final n = _resolve(v[i]);
      if (n is! num) return null;
      out.add(n.toDouble());
    }
    return [
      out[0] < out[2] ? out[0] : out[2],
      out[1] < out[3] ? out[1] : out[3],
      out[0] > out[2] ? out[0] : out[2],
      out[1] > out[3] ? out[1] : out[3],
    ];
  }

  List<PageInfo> _pages() {
    final root = _resolve(_trailer['Root']);
    if (root is! PdfDict) throw _NeedsRepair('/Root is not a dictionary');
    final out = <PageInfo>[];
    final seen = <int>{};
    void walk(Object? ref, List<double>? box, int rot, int depth) {
      if (depth > 64) throw PdfParseError('page tree too deep');
      if (ref is PdfRef && !seen.add(ref.num)) return;
      final node = _resolve(ref);
      if (node is! PdfDict) return;
      final myBox = _box(node['MediaBox']) ?? box;
      final r = _resolve(node['Rotate']);
      final myRot = r is num ? r.toInt() : rot;
      final kids = _resolve(node['Kids']);
      if (kids is List) {
        for (final k in kids) {
          walk(k, myBox, myRot, depth + 1);
        }
      } else {
        out.add(
          PageInfo(
            myBox ?? const [0, 0, 612, 792],
            ((myRot % 360) + 360) % 360,
          ),
        );
      }
    }

    walk(root['Pages'], null, 0, 0);
    return out;
  }
}
