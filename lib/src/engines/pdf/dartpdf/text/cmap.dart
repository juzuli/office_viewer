import 'dart:typed_data';

import '../lexer.dart';

int _codeOf(Uint8List b) {
  var v = 0;
  for (final x in b) {
    v = v * 256 + x;
  }
  return v;
}

String _utf16Of(Uint8List b) {
  if (b.length == 1) return String.fromCharCode(b[0]);
  final units = <int>[];
  for (var i = 0; i + 1 < b.length; i += 2) {
    units.add((b[i] << 8) | b[i + 1]);
  }
  return String.fromCharCodes(units);
}

final class _Range {
  _Range(this.len, this.lo, this.hi, this.base, this.list, this.cid);
  final int len;
  final int lo;
  final int hi;

  /// Destination text for `lo` (bfrange with a single string).
  final String? base;

  /// Destination texts for an array bfrange.
  final List<String>? list;

  /// First CID of a cidrange.
  final int cid;
}

/// A character-code map: ToUnicode CMaps and embedded encoding CMaps
/// (codespace ranges, `cidchar` / `cidrange`, `bfchar` / `bfrange`).
final class CMap {
  CMap();

  /// Codespace ranges as (length, lo, hi) triples.
  final List<(int, int, int)> codespace = [];
  final Map<int, String> _bfChars = {};
  final List<_Range> _bfRanges = [];
  final Map<int, int> _cidChars = {};
  final List<_Range> _cidRanges = [];
  bool vertical = false;

  static int _key(int len, int code) => len * 4294967296 + code;

  bool get hasUnicode => _bfChars.isNotEmpty || _bfRanges.isNotEmpty;
  bool get hasCid => _cidChars.isNotEmpty || _cidRanges.isNotEmpty;

  final Map<int, String?> _uniCache = {};

  /// Unicode text for [code] of byte length [len], or null.
  String? toUnicode(int code, int len) {
    final k = _key(len, code);
    if (_uniCache.containsKey(k)) return _uniCache[k];
    String? r = _bfChars[k];
    if (r == null) {
      for (final g in _bfRanges) {
        if (g.len == len && code >= g.lo && code <= g.hi) {
          if (g.list != null) {
            final i = code - g.lo;
            r = i < g.list!.length ? g.list![i] : null;
          } else if (g.base != null && g.base!.isNotEmpty) {
            final b = g.base!;
            final last = b.codeUnitAt(b.length - 1) + (code - g.lo);
            r =
                b.substring(0, b.length - 1) +
                String.fromCharCode(last & 0xFFFF);
          }
          break;
        }
      }
    }
    if (_uniCache.length > 20000) _uniCache.clear();
    return _uniCache[k] = r;
  }

  /// CID for [code], or null when the map has no entry.
  int? toCid(int code, int len) {
    final c = _cidChars[_key(len, code)];
    if (c != null) return c;
    for (final g in _cidRanges) {
      if (g.len == len && code >= g.lo && code <= g.hi) {
        return g.cid + (code - g.lo);
      }
    }
    return null;
  }

  /// Reads the next code at [pos]: the first codespace range of length n
  /// (1..4) matching n bytes wins. Returns (code, length).
  (int, int) nextCode(Uint8List s, int pos) {
    if (codespace.isEmpty) {
      return (
        pos + 1 < s.length ? (s[pos] << 8) | s[pos + 1] : s[pos],
        pos + 1 < s.length ? 2 : 1,
      );
    }
    var minLen = 4;
    for (final r in codespace) {
      if (r.$1 < minLen) minLen = r.$1;
    }
    var code = 0;
    for (var n = 1; n <= 4 && pos + n <= s.length; n++) {
      code = code * 256 + s[pos + n - 1];
      for (final r in codespace) {
        if (r.$1 != n) continue;
        if (_inRange(code, r.$2, r.$3, n)) return (code, n);
      }
    }
    final n = (pos + minLen <= s.length) ? minLen : s.length - pos;
    var c = 0;
    for (var i = 0; i < n; i++) {
      c = c * 256 + s[pos + i];
    }
    return (c, n);
  }

  static bool _inRange(int code, int lo, int hi, int n) {
    for (var i = 0; i < n; i++) {
      final shift = (n - 1 - i) * 8;
      final b = (code >> shift) & 0xFF;
      final l = (lo >> shift) & 0xFF;
      final h = (hi >> shift) & 0xFF;
      if (b < l || b > h) return false;
    }
    return true;
  }

  /// Parses a CMap program. Never throws.
  static CMap parse(Uint8List data) {
    final cmap = CMap();
    try {
      _parseInto(cmap, data);
    } on Object {
      // Keep whatever was read.
    }
    return cmap;
  }

  static void _parseInto(CMap cmap, Uint8List data) {
    final lex = Lexer(data);
    final operands = <Object>[];
    var steps = 0;
    while (true) {
      final t = lex.next();
      if (t == Tok.eof) break;
      if (++steps > 4000000) break;
      switch (t) {
        case Tok.hexString:
          operands.add(lex.bytesValue);
        case Tok.string:
          operands.add(lex.bytesValue);
        case Tok.integer:
          operands.add(lex.numValue.toInt());
        case Tok.real:
          operands.add(lex.numValue.toInt());
        case Tok.name:
          operands.add('/${lex.strValue}');
        case Tok.arrayStart:
          final list = <Uint8List>[];
          while (true) {
            final t2 = lex.next();
            if (t2 == Tok.arrayEnd || t2 == Tok.eof) break;
            if (t2 == Tok.hexString || t2 == Tok.string) {
              list.add(lex.bytesValue);
            }
          }
          operands.add(list);
        case Tok.keyword:
          final k = lex.strValue;
          switch (k) {
            case 'endcodespacerange':
              for (var i = 0; i + 1 < operands.length; i += 2) {
                final a = operands[i];
                final b = operands[i + 1];
                if (a is Uint8List &&
                    b is Uint8List &&
                    a.isNotEmpty &&
                    a.length <= 4) {
                  cmap.codespace.add((a.length, _codeOf(a), _codeOf(b)));
                }
              }
            case 'endbfchar':
              for (var i = 0; i + 1 < operands.length; i += 2) {
                final a = operands[i];
                final b = operands[i + 1];
                if (a is Uint8List && b is Uint8List) {
                  cmap._bfChars[_key(a.length, _codeOf(a))] = _utf16Of(b);
                }
              }
            case 'endbfrange':
              for (var i = 0; i + 2 < operands.length; i += 3) {
                final a = operands[i];
                final b = operands[i + 1];
                final c = operands[i + 2];
                if (a is! Uint8List || b is! Uint8List) continue;
                if (cmap._bfRanges.length > 200000) break;
                if (c is Uint8List) {
                  cmap._bfRanges.add(
                    _Range(
                      a.length,
                      _codeOf(a),
                      _codeOf(b),
                      _utf16Of(c),
                      null,
                      0,
                    ),
                  );
                } else if (c is List<Uint8List>) {
                  cmap._bfRanges.add(
                    _Range(a.length, _codeOf(a), _codeOf(b), null, [
                      for (final x in c) _utf16Of(x),
                    ], 0),
                  );
                }
              }
            case 'endcidchar':
              for (var i = 0; i + 1 < operands.length; i += 2) {
                final a = operands[i];
                final b = operands[i + 1];
                if (a is Uint8List && b is int) {
                  cmap._cidChars[_key(a.length, _codeOf(a))] = b;
                }
              }
            case 'endcidrange':
              for (var i = 0; i + 2 < operands.length; i += 3) {
                final a = operands[i];
                final b = operands[i + 1];
                final c = operands[i + 2];
                if (a is Uint8List && b is Uint8List && c is int) {
                  if (cmap._cidRanges.length > 200000) break;
                  cmap._cidRanges.add(
                    _Range(a.length, _codeOf(a), _codeOf(b), null, null, c),
                  );
                }
              }
            case 'def':
              if (operands.length >= 2 &&
                  operands[operands.length - 2] == '/WMode' &&
                  operands.last == 1) {
                cmap.vertical = true;
              }
          }
          if (k.startsWith('end') ||
              k == 'def' ||
              k.startsWith('begin') ||
              k == 'usecmap') {
            operands.clear();
          }
          if (operands.length > 100000) operands.clear();
        default:
          break;
      }
    }
  }
}
