import 'dart:typed_data';

import 'lexer.dart';
import 'objects.dart';

/// Resolves the value of a stream's `/Length` (which may be indirect).
typedef LengthResolver = int? Function(PdfObject length);

/// Builds [PdfObject]s from a [Lexer]. Tolerant: unterminated containers end
/// at the end of input; nesting is bounded by [PdfLimits.maxNesting].
final class PdfParser {
  PdfParser(this.lexer, {this.limits = PdfLimits.defaults, this.decryptString});

  final Lexer lexer;
  final PdfLimits limits;

  /// Applied to every string parsed (file strings are encrypted).
  Uint8List Function(Uint8List)? decryptString;

  /// Whether `N G R` is read as an indirect reference (off for content
  /// streams, where it never occurs and the lookahead would cost time).
  bool allowRefs = true;

  /// Parses one object. A bare keyword is returned as a [PdfKeyword]; end of
  /// input is a [PdfKeyword] with an empty value.
  PdfObject parseObject([int depth = 0]) {
    final t = lexer.next();
    return _fromToken(t, depth);
  }

  bool get atEnd {
    lexer.skipWhite();
    return lexer.pos >= lexer.end;
  }

  PdfObject _fromToken(Tok t, int depth) {
    switch (t) {
      case Tok.eof:
        return const PdfKeyword('');
      case Tok.integer:
        final v = lexer.numValue;
        // Possible indirect reference: "N G R".
        final save = lexer.pos;
        if (allowRefs && v >= 0 && v == v.toInt()) {
          final t2 = lexer.next();
          if (t2 == Tok.integer && lexer.numValue >= 0) {
            final g = lexer.numValue;
            final t3 = lexer.next();
            if (t3 == Tok.keyword && lexer.strValue == 'R') {
              return PdfRef(v.toInt(), g.toInt());
            }
          }
          lexer.pos = save;
        }
        return PdfNum(v, isInt: true);
      case Tok.real:
        return PdfNum(lexer.numValue);
      case Tok.name:
        return PdfName(lexer.strValue);
      case Tok.string:
      case Tok.hexString:
        var b = lexer.bytesValue;
        final d = decryptString;
        if (d != null) b = d(b);
        return PdfString(b, isHex: t == Tok.hexString);
      case Tok.arrayStart:
        return _array(depth + 1);
      case Tok.dictStart:
        return _dict(depth + 1);
      case Tok.arrayEnd:
      case Tok.dictEnd:
        return PdfKeyword(t == Tok.arrayEnd ? ']' : '>>');
      case Tok.keyword:
        switch (lexer.strValue) {
          case 'true':
            return const PdfBool(true);
          case 'false':
            return const PdfBool(false);
          case 'null':
            return PdfNull.instance;
        }
        return PdfKeyword(lexer.strValue);
    }
  }

  PdfArray _array(int depth) {
    if (depth > limits.maxNesting) {
      throw PdfParseException('arrays nested too deeply');
    }
    final items = <PdfObject>[];
    while (true) {
      final before = lexer.pos;
      final t = lexer.next();
      if (t == Tok.eof || t == Tok.arrayEnd) break;
      if (t == Tok.dictEnd) continue;
      final o = _fromToken(t, depth);
      if (o is PdfKeyword) {
        if (_isStructural(o.value)) {
          lexer.pos = before;
          break;
        }
        continue; // junk keyword inside an array
      }
      items.add(o);
      if (items.length > 50000000) {
        throw PdfParseException('array too large');
      }
    }
    return PdfArray(items);
  }

  static bool _isStructural(String k) =>
      k == 'endobj' || k == 'endstream' || k == 'stream' || k == 'obj';

  PdfDict _dict(int depth) {
    if (depth > limits.maxNesting) {
      throw PdfParseException('dictionaries nested too deeply');
    }
    final map = <String, PdfObject>{};
    while (true) {
      final before = lexer.pos;
      final t = lexer.next();
      if (t == Tok.eof || t == Tok.dictEnd) break;
      if (t == Tok.name) {
        final key = lexer.strValue;
        final vBefore = lexer.pos;
        final vt = lexer.next();
        if (vt == Tok.dictEnd || vt == Tok.eof) {
          map[key] = PdfNull.instance;
          break;
        }
        if (vt == Tok.name) {
          // Peek: if this name is followed by something that is a value, it
          // is a value; the common case is a plain name value.
          map[key] = PdfName(lexer.strValue);
          continue;
        }
        final v = _fromToken(vt, depth);
        if (v is PdfKeyword) {
          if (_isStructural(v.value)) {
            lexer.pos = vBefore;
            break;
          }
          continue;
        }
        map[key] = v;
        if (map.length > 20000000) {
          throw PdfParseException('dictionary too large');
        }
      } else if (t == Tok.keyword && _isStructural(lexer.strValue)) {
        lexer.pos = before;
        break;
      }
      // Anything else where a key is expected is skipped.
    }
    return PdfDict(map);
  }

  /// Parses `N G obj ... endobj` at [offset]. Returns null when there is no
  /// such object header there. [resolveLength] resolves indirect `/Length`.
  ({int num, int gen, PdfObject object})? parseIndirectAt(
    int offset, {
    LengthResolver? resolveLength,
    Uint8List Function(Uint8List data, int num, int gen)? decryptStr,
    Uint8List Function(Uint8List)? Function(PdfDict dict, int num, int gen)?
    streamDecryptor,
  }) {
    if (offset < 0 || offset >= lexer.end) return null;
    lexer.pos = offset;
    if (lexer.next() != Tok.integer) return null;
    final num = lexer.numValue.toInt();
    if (lexer.next() != Tok.integer) return null;
    final gen = lexer.numValue.toInt();
    if (lexer.next() != Tok.keyword || lexer.strValue != 'obj') return null;
    final savedDecrypt = decryptString;
    if (decryptStr != null) {
      decryptString = (b) => decryptStr(b, num, gen);
    }
    try {
      final obj = parseObject();
      if (obj is PdfKeyword) {
        // "N G obj endobj": an empty object is null.
        return (num: num, gen: gen, object: PdfNull.instance);
      }
      if (obj is PdfDict) {
        final save = lexer.pos;
        final t = lexer.next();
        if (t == Tok.keyword && lexer.strValue == 'stream') {
          final stream = _readStream(
            obj,
            num,
            gen,
            resolveLength,
            streamDecryptor,
          );
          return (num: num, gen: gen, object: stream);
        }
        lexer.pos = save;
      }
      return (num: num, gen: gen, object: obj);
    } finally {
      decryptString = savedDecrypt;
    }
  }

  PdfStream _readStream(
    PdfDict dict,
    int num,
    int gen,
    LengthResolver? resolveLength,
    Uint8List Function(Uint8List)? Function(PdfDict dict, int num, int gen)?
    streamDecryptor,
  ) {
    final data = lexer.data;
    var p = lexer.pos;
    // The keyword is followed by CRLF or LF (CR alone is tolerated).
    if (p < lexer.end && data[p] == 0x0D) {
      p++;
      if (p < lexer.end && data[p] == 0x0A) p++;
    } else if (p < lexer.end && data[p] == 0x0A) {
      p++;
    } else {
      // Some writers put spaces before the EOL.
      var q = p;
      while (q < lexer.end && (data[q] == 0x20 || data[q] == 0x09)) {
        q++;
      }
      if (q < lexer.end && (data[q] == 0x0D || data[q] == 0x0A)) {
        p = q;
        if (data[p] == 0x0D) {
          p++;
          if (p < lexer.end && data[p] == 0x0A) p++;
        } else {
          p++;
        }
      }
    }
    final start = p;
    int? length;
    final lenObj = dict['Length'];
    if (lenObj != null) {
      if (lenObj is PdfNum) {
        length = lenObj.intValue;
      } else if (resolveLength != null) {
        length = resolveLength(lenObj);
      }
    }
    int? endPos;
    if (length != null && length >= 0 && start + length <= lexer.end) {
      // Verify "endstream" follows.
      var q = start + length;
      while (q < lexer.end && isPdfWhite(data[q])) {
        q++;
      }
      if (_matches(data, q, _endstream)) {
        endPos = start + length;
      }
    }
    if (endPos == null) {
      final idx = _indexOf(data, _endstream, start, lexer.end);
      if (idx < 0) {
        endPos = lexer.end;
        lexer.pos = lexer.end;
      } else {
        var e = idx;
        // Strip one EOL before endstream.
        if (e > start && data[e - 1] == 0x0A) e--;
        if (e > start && data[e - 1] == 0x0D) e--;
        endPos = e;
        lexer.pos = idx + _endstream.length;
      }
    } else {
      var q = endPos;
      while (q < lexer.end && isPdfWhite(data[q])) {
        q++;
      }
      lexer.pos = q + _endstream.length;
    }
    final raw = Uint8List.sublistView(data, start, endPos);
    final dec = streamDecryptor?.call(dict, num, gen);
    return PdfStream(dict, raw, decryptor: dec, objNum: num);
  }

  static final Uint8List _endstream = Uint8List.fromList('endstream'.codeUnits);

  static bool _matches(Uint8List d, int at, Uint8List pat) {
    if (at < 0 || at + pat.length > d.length) return false;
    for (var i = 0; i < pat.length; i++) {
      if (d[at + i] != pat[i]) return false;
    }
    return true;
  }
}

/// Index of [pat] in [d] within `[from, to)`, or -1.
int _indexOf(Uint8List d, Uint8List pat, int from, int to) {
  final first = pat[0];
  final last = to - pat.length;
  for (var i = from; i <= last; i++) {
    if (d[i] != first) continue;
    var ok = true;
    for (var k = 1; k < pat.length; k++) {
      if (d[i + k] != pat[k]) {
        ok = false;
        break;
      }
    }
    if (ok) return i;
  }
  return -1;
}

/// Public helper: first index of [pat] (ASCII) in [d] at or after [from].
int indexOfBytes(Uint8List d, String pat, [int from = 0, int? to]) =>
    _indexOf(d, Uint8List.fromList(pat.codeUnits), from, to ?? d.length);

/// Last index of [pat] (ASCII) in [d] that starts at or before [from].
int lastIndexOfBytes(Uint8List d, String pat, [int? from]) {
  final p = pat.codeUnits;
  var i = (from ?? d.length - p.length);
  if (i > d.length - p.length) i = d.length - p.length;
  for (; i >= 0; i--) {
    var ok = true;
    for (var k = 0; k < p.length; k++) {
      if (d[i + k] != p[k]) {
        ok = false;
        break;
      }
    }
    if (ok) return i;
  }
  return -1;
}
