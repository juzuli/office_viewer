import 'dart:typed_data';

import 'lexer.dart';
import 'objects.dart';
import 'parser.dart';
import 'xref.dart';

/// What a whole-file scan found.
final class RepairResult {
  final Map<int, XRefEntry> entries = {};
  final List<PdfDict> trailers = [];
  final List<PdfDict> xrefStreamDicts = [];
  final List<int> objStmNums = [];
  int? catalogNum;
}

/// Rebuilds the cross-reference information by scanning [bytes] for
/// `N G obj` markers and `trailer` dictionaries. Later definitions of an
/// object override earlier ones (incremental updates).
RepairResult scanForObjects(Uint8List bytes, PdfLimits limits) {
  final result = RepairResult();
  var i = 0;
  var count = 0;
  while (true) {
    final idx = indexOfBytes(bytes, 'obj', i);
    if (idx < 0) break;
    i = idx + 3;
    // Not "endobj".
    if (idx > 0 && !_isSep(bytes[idx - 1])) continue;
    if (i < bytes.length && isPdfRegular(bytes[i]) && bytes[i] != 0x3C) {
      continue; // e.g. "object"
    }
    var p = idx - 1;
    var ws = 0;
    while (p >= 0 && isPdfWhite(bytes[p])) {
      p--;
      ws++;
    }
    if (ws == 0) continue;
    final genEnd = p;
    while (p >= 0 && bytes[p] >= 0x30 && bytes[p] <= 0x39) {
      p--;
    }
    if (p == genEnd) continue;
    final genStart = p + 1;
    var ws2 = 0;
    while (p >= 0 && isPdfWhite(bytes[p])) {
      p--;
      ws2++;
    }
    if (ws2 == 0) continue;
    final numEnd = p;
    while (p >= 0 && bytes[p] >= 0x30 && bytes[p] <= 0x39) {
      p--;
    }
    if (p == numEnd) continue;
    final numStart = p + 1;
    if (numEnd - numStart > 9 || genEnd - genStart > 5) continue;
    final num = int.parse(String.fromCharCodes(bytes, numStart, numEnd + 1));
    final gen = int.parse(String.fromCharCodes(bytes, genStart, genEnd + 1));
    if (num >= limits.maxPdfObjects || ++count > limits.maxPdfObjects) break;
    result.entries[num] = XRefEntry.inUse(numStart, gen);

    final lexer = Lexer(bytes, i);
    final parser = PdfParser(lexer, limits: limits);
    final save = lexer.pos;
    if (lexer.next() == Tok.dictStart) {
      lexer.pos = save;
      PdfObject? o;
      try {
        o = parser.parseObject();
      } on PdfParseException {
        o = null;
      }
      if (o is PdfDict) {
        final t = o['Type'];
        if (t is PdfName) {
          switch (t.value) {
            case 'XRef':
              result.xrefStreamDicts.add(o);
            case 'ObjStm':
              result.objStmNums.add(num);
            case 'Catalog':
              result.catalogNum = num;
          }
        }
        final s = lexer.next();
        if (s == Tok.keyword && lexer.strValue == 'stream') {
          final e = indexOfBytes(bytes, 'endstream', lexer.pos);
          if (e > 0) i = e + 9;
        }
      }
    }
  }
  // Trailer dictionaries.
  var t = 0;
  while (true) {
    final idx = indexOfBytes(bytes, 'trailer', t);
    if (idx < 0) break;
    t = idx + 7;
    final parser = PdfParser(Lexer(bytes, t), limits: limits);
    try {
      final o = parser.parseObject();
      if (o is PdfDict) result.trailers.add(o);
    } on PdfParseException {
      // ignore
    }
  }
  return result;
}

bool _isSep(int c) => isPdfWhite(c) || isPdfDelim(c);
