import 'dart:convert';
import 'dart:typed_data';

/// Token kinds produced by [Lexer].
enum Tok {
  eof,
  integer,
  real,
  name,
  string,
  hexString,
  arrayStart,
  arrayEnd,
  dictStart,
  dictEnd,
  keyword,
}

bool isPdfWhite(int c) =>
    c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0x0C || c == 0;

bool isPdfDelim(int c) =>
    c == 0x28 || // (
    c == 0x29 || // )
    c == 0x3C || // <
    c == 0x3E || // >
    c == 0x5B || // [
    c == 0x5D || // ]
    c == 0x7B || // {
    c == 0x7D || // }
    c == 0x2F || // /
    c == 0x25; // %

bool isPdfRegular(int c) => !isPdfWhite(c) && !isPdfDelim(c);

int _hexVal(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  if (c >= 0x41 && c <= 0x46) return c - 0x41 + 10;
  if (c >= 0x61 && c <= 0x66) return c - 0x61 + 10;
  return -1;
}

/// A tolerant tokenizer over PDF syntax. It never throws: malformed input
/// yields best-effort tokens and finally [Tok.eof].
///
/// The token is exposed through mutable fields to avoid allocation: after
/// [next], read [type] and the matching value field.
final class Lexer {
  Lexer(this.data, [this.pos = 0]) : end = data.length;

  /// Reads [data] up to [end] (exclusive).
  Lexer.range(this.data, this.pos, this.end);

  final Uint8List data;
  int pos;
  final int end;

  Tok type = Tok.eof;
  num numValue = 0;
  String strValue = '';
  Uint8List bytesValue = _empty;

  /// Offset of the first byte of the current token.
  int tokenStart = 0;

  static final Uint8List _empty = Uint8List(0);

  void skipWhite() {
    while (pos < end) {
      final c = data[pos];
      if (isPdfWhite(c)) {
        pos++;
      } else if (c == 0x25) {
        // comment to end of line
        while (pos < end && data[pos] != 0x0A && data[pos] != 0x0D) {
          pos++;
        }
      } else {
        break;
      }
    }
  }

  /// Reads the next token and returns its kind.
  Tok next() {
    skipWhite();
    tokenStart = pos;
    if (pos >= end) return type = Tok.eof;
    final c = data[pos];
    switch (c) {
      case 0x2F: // /
        pos++;
        return _readName();
      case 0x28: // (
        pos++;
        return _readLiteralString();
      case 0x3C: // <
        if (pos + 1 < end && data[pos + 1] == 0x3C) {
          pos += 2;
          return type = Tok.dictStart;
        }
        pos++;
        return _readHexString();
      case 0x3E: // >
        if (pos + 1 < end && data[pos + 1] == 0x3E) {
          pos += 2;
          return type = Tok.dictEnd;
        }
        pos++;
        return next(); // stray '>'
      case 0x5B:
        pos++;
        return type = Tok.arrayStart;
      case 0x5D:
        pos++;
        return type = Tok.arrayEnd;
      case 0x29: // stray ')'
      case 0x7B: // { }
      case 0x7D:
        pos++;
        strValue = String.fromCharCode(c);
        return type = Tok.keyword;
    }
    return _readRegular();
  }

  Tok _readRegular() {
    final start = pos;
    while (pos < end && isPdfRegular(data[pos])) {
      pos++;
    }
    final c0 = data[start];
    final isNumStart =
        (c0 >= 0x30 && c0 <= 0x39) || c0 == 0x2B || c0 == 0x2D || c0 == 0x2E;
    if (isNumStart && _parseNumber(start, pos)) {
      return type;
    }
    strValue = String.fromCharCodes(data, start, pos);
    return type = Tok.keyword;
  }

  /// Parses data[s..e) as a number, tolerating the usual producer bugs
  /// (`--5`, `5-`, `1.2.3`, `.`). Returns false if it is not numeric.
  bool _parseNumber(int s, int e) {
    var i = s;
    var neg = false;
    // Leading signs: any '-' makes it negative (tolerate "--5").
    while (i < e && (data[i] == 0x2B || data[i] == 0x2D)) {
      if (data[i] == 0x2D) neg = true;
      i++;
    }
    var intPart = 0;
    var digits = 0;
    var isReal = false;
    var overflow = false;
    double dbl = 0;
    while (i < e) {
      final d = data[i];
      if (d >= 0x30 && d <= 0x39) {
        if (!overflow) {
          if (intPart > 0x7FFFFFFFFFFFFFF) {
            overflow = true;
            dbl = intPart.toDouble();
            dbl = dbl * 10 + (d - 0x30);
          } else {
            intPart = intPart * 10 + (d - 0x30);
          }
        } else {
          dbl = dbl * 10 + (d - 0x30);
        }
        digits++;
        i++;
      } else {
        break;
      }
    }
    var fracDigits = 0;
    double frac = 0;
    if (i < e && data[i] == 0x2E) {
      isReal = true;
      i++;
      double scale = 0.1;
      while (i < e) {
        final d = data[i];
        if (d >= 0x30 && d <= 0x39) {
          if (fracDigits < 17) {
            frac += (d - 0x30) * scale;
            scale /= 10;
          }
          fracDigits++;
          digits++;
          i++;
        } else {
          break;
        }
      }
    }
    if (digits == 0) return false;
    // Trailing junk such as "1.2.3" or "5-" : accept the leading number only
    // when what follows is '-' / '.' digits; otherwise it is a keyword.
    if (i < e) {
      final d = data[i];
      final tolerated = d == 0x2D || d == 0x2E || (d >= 0x30 && d <= 0x39);
      if (!tolerated) return false;
    }
    if (isReal || overflow) {
      final base = overflow ? dbl : intPart.toDouble();
      final v = base + frac;
      numValue = neg ? -v : v;
      type = isReal ? Tok.real : Tok.integer;
      if (overflow && !isReal) {
        numValue = neg ? -v : v;
      }
    } else {
      numValue = neg ? -intPart : intPart;
      type = Tok.integer;
    }
    return true;
  }

  Tok _readName() {
    final start = pos;
    var hasEscape = false;
    var hasHigh = false;
    while (pos < end && isPdfRegular(data[pos])) {
      final c = data[pos];
      if (c == 0x23) hasEscape = true;
      if (c >= 0x80) hasHigh = true;
      pos++;
    }
    if (!hasEscape && !hasHigh) {
      strValue = String.fromCharCodes(data, start, pos);
      return type = Tok.name;
    }
    final out = <int>[];
    var i = start;
    while (i < pos) {
      final c = data[i];
      if (c == 0x23 && i + 2 < pos) {
        final h = _hexVal(data[i + 1]);
        final l = _hexVal(data[i + 2]);
        if (h >= 0 && l >= 0) {
          out.add(h * 16 + l);
          i += 3;
          continue;
        }
      }
      out.add(c);
      i++;
    }
    var ascii = true;
    for (final b in out) {
      if (b >= 0x80) {
        ascii = false;
        break;
      }
    }
    strValue = ascii
        ? String.fromCharCodes(out)
        : utf8.decode(out, allowMalformed: true);
    return type = Tok.name;
  }

  Tok _readLiteralString() {
    final out = BytesBuilder(copy: false);
    final buf = <int>[];
    var depth = 1;
    while (pos < end) {
      var c = data[pos++];
      if (c == 0x5C) {
        // backslash
        if (pos >= end) break;
        c = data[pos++];
        switch (c) {
          case 0x6E:
            buf.add(0x0A);
          case 0x72:
            buf.add(0x0D);
          case 0x74:
            buf.add(0x09);
          case 0x62:
            buf.add(0x08);
          case 0x66:
            buf.add(0x0C);
          case 0x0D:
            if (pos < end && data[pos] == 0x0A) pos++;
          case 0x0A:
            break;
          default:
            if (c >= 0x30 && c <= 0x37) {
              var v = c - 0x30;
              for (var k = 0; k < 2 && pos < end; k++) {
                final d = data[pos];
                if (d >= 0x30 && d <= 0x37) {
                  v = v * 8 + (d - 0x30);
                  pos++;
                } else {
                  break;
                }
              }
              buf.add(v & 0xFF);
            } else {
              buf.add(c);
            }
        }
      } else if (c == 0x28) {
        depth++;
        buf.add(c);
      } else if (c == 0x29) {
        depth--;
        if (depth == 0) break;
        buf.add(c);
      } else if (c == 0x0D) {
        // EOL normalisation: CR and CRLF become LF.
        if (pos < end && data[pos] == 0x0A) pos++;
        buf.add(0x0A);
      } else {
        buf.add(c);
      }
      if (buf.length >= 4096) {
        out.add(buf);
        buf.clear();
      }
    }
    if (buf.isNotEmpty) out.add(buf);
    bytesValue = out.takeBytes();
    return type = Tok.string;
  }

  Tok _readHexString() {
    final out = <int>[];
    var hi = -1;
    while (pos < end) {
      final c = data[pos++];
      if (c == 0x3E) break;
      final v = _hexVal(c);
      if (v < 0) continue;
      if (hi < 0) {
        hi = v;
      } else {
        out.add(hi * 16 + v);
        hi = -1;
      }
    }
    if (hi >= 0) out.add(hi * 16);
    bytesValue = Uint8List.fromList(out);
    return type = Tok.hexString;
  }
}
