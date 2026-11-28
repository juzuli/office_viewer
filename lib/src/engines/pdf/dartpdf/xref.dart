import 'dart:typed_data';

import 'filters/decode.dart';
import 'lexer.dart';
import 'objects.dart';
import 'parser.dart';

/// One cross-reference entry.
final class XRefEntry {
  const XRefEntry.free(this.gen) : type = 0, a = 0, index = 0;
  const XRefEntry.inUse(int offset, this.gen) : type = 1, a = offset, index = 0;

  /// An object stored in object stream [stream] at position [index].
  const XRefEntry.compressed(int stream, this.index)
    : type = 2,
      a = stream,
      gen = 0;

  /// 0 = free, 1 = in use at byte offset [a], 2 = compressed in stream [a].
  final int type;
  final int a;
  final int gen;
  final int index;
  int get offset => a;
  int get stream => a;
}

/// One parsed xref section: its entries and its trailer dictionary.
final class XRefSection {
  XRefSection(this.entries, this.trailer);
  final Map<int, XRefEntry> entries;
  final PdfDict trailer;
}

/// Reads the xref section (classic table or xref stream) at [offset].
/// Throws [PdfParseException] when it is not one.
XRefSection readXRefSection(Uint8List bytes, int offset, PdfLimits limits) {
  if (offset < 0 || offset >= bytes.length) {
    throw PdfParseException('xref offset out of range');
  }
  final lexer = Lexer(bytes, offset);
  final t = lexer.next();
  if (t == Tok.keyword && lexer.strValue == 'xref') {
    return _readTable(bytes, lexer, limits);
  }
  if (t == Tok.integer) {
    final parser = PdfParser(Lexer(bytes), limits: limits);
    final r = parser.parseIndirectAt(offset);
    if (r != null && r.object is PdfStream) {
      return _readXRefStream(r.object as PdfStream, limits);
    }
  }
  throw PdfParseException('no xref at offset $offset');
}

XRefSection _readTable(Uint8List bytes, Lexer lexer, PdfLimits limits) {
  final entries = <int, XRefEntry>{};
  while (true) {
    final save = lexer.pos;
    final t = lexer.next();
    if (t == Tok.keyword && lexer.strValue == 'trailer') break;
    if (t != Tok.integer) {
      lexer.pos = save;
      throw PdfParseException('bad xref subsection');
    }
    var start = lexer.numValue.toInt();
    if (lexer.next() != Tok.integer) {
      throw PdfParseException('bad xref subsection count');
    }
    final count = lexer.numValue.toInt();
    if (count < 0 || start < 0 || start + count > limits.maxPdfObjects) {
      throw PdfParseException('xref subsection too large');
    }
    for (var i = 0; i < count; i++) {
      final s2 = lexer.pos;
      if (lexer.next() != Tok.integer) {
        lexer.pos = s2;
        break;
      }
      final off = lexer.numValue.toInt();
      if (lexer.next() != Tok.integer) break;
      final gen = lexer.numValue.toInt();
      if (lexer.next() != Tok.keyword) break;
      final kind = lexer.strValue;
      // Some writers start the first subsection at 1 but list object 0.
      if (i == 0 && start == 1 && kind == 'f' && gen == 65535) start = 0;
      final num = start + i;
      if (kind == 'n') {
        entries[num] = XRefEntry.inUse(off, gen);
      } else if (kind == 'f') {
        entries[num] = XRefEntry.free(gen);
      }
    }
  }
  final parser = PdfParser(lexer, limits: limits);
  final trailer = parser.parseObject();
  if (trailer is! PdfDict) throw PdfParseException('bad trailer');
  return XRefSection(entries, trailer);
}

XRefSection _readXRefStream(PdfStream s, PdfLimits limits) {
  final d = s.dict;
  PdfObject? type = d['Type'];
  if (type is! PdfName || type.value != 'XRef') {
    throw PdfParseException('not an xref stream');
  }
  PdfObject direct(PdfObject? o) => o ?? PdfNull.instance;
  final wObj = direct(d['W']);
  if (wObj is! PdfArray || wObj.items.length < 3) {
    throw PdfParseException('bad /W in xref stream');
  }
  final w = [
    for (var i = 0; i < 3; i++)
      (wObj.items[i] is PdfNum) ? (wObj.items[i] as PdfNum).intValue : 0,
  ];
  if (w.any((e) => e < 0 || e > 8)) throw PdfParseException('bad /W');
  final size = d['Size'] is PdfNum ? (d['Size'] as PdfNum).intValue : 0;
  var index = <int>[0, size];
  final idx = d['Index'];
  if (idx is PdfArray) {
    index = [
      for (final o in idx.items)
        if (o is PdfNum) o.intValue,
    ];
  }
  final data = decodeStream(
    s,
    (o) => o ?? PdfNull.instance,
    limits: limits,
  ).bytes;
  final entries = <int, XRefEntry>{};
  final rowLen = w[0] + w[1] + w[2];
  if (rowLen == 0) throw PdfParseException('empty xref rows');
  var p = 0;
  int field(int width, int def) {
    if (width == 0) return def;
    var v = 0;
    for (var i = 0; i < width; i++) {
      v = v * 256 + data[p++];
    }
    return v;
  }

  for (var k = 0; k + 1 < index.length; k += 2) {
    final start = index[k];
    final count = index[k + 1];
    if (count < 0 || start < 0 || start + count > limits.maxPdfObjects) {
      throw PdfParseException('xref stream range too large');
    }
    for (var i = 0; i < count; i++) {
      if (p + rowLen > data.length) break;
      final t = field(w[0], 1);
      final f2 = field(w[1], 0);
      final f3 = field(w[2], 0);
      final num = start + i;
      switch (t) {
        case 0:
          entries[num] = XRefEntry.free(f3);
        case 1:
          entries[num] = XRefEntry.inUse(f2, f3);
        case 2:
          entries[num] = XRefEntry.compressed(f2, f3);
      }
    }
  }
  return XRefSection(entries, d);
}
