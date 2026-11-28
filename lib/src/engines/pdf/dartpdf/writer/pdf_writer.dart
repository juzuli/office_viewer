import 'dart:convert';
import 'dart:typed_data';

import '../file.dart';
import '../filters/decode.dart';
import '../objects.dart';

/// Writes [file] as a new, unencrypted PDF: every object decrypted, object
/// streams expanded, `/Encrypt` dropped, one classic xref table and a fresh
/// trailer. Object numbers are preserved, so references stay valid.
///
/// Used where a renderer cannot take a password itself.
Uint8List writeDecrypted(PdfFile file) {
  final out = BytesBuilder(copy: false);
  var offset = 0;
  void emit(List<int> b) {
    out.add(b);
    offset += b.length;
  }

  void emitStr(String s) => emit(latin1.encode(s));

  emitStr('%PDF-1.7\n');
  emit(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);

  final nums = file.objectNumbers.toList()..sort();
  final offsets = <int, int>{};
  final gens = <int, int>{};
  var maxNum = 0;
  for (final n in nums) {
    if (n == file.encryptObjNum) continue;
    final obj = file.getObject(n);
    if (obj == null) continue;
    if (obj is PdfStream) {
      final t = obj.dict['Type'];
      if (t is PdfName && (t.value == 'ObjStm' || t.value == 'XRef')) continue;
    }
    final entry = file.entryOf(n)!;
    final gen = entry.type == 1 ? entry.gen : 0;
    offsets[n] = offset;
    gens[n] = gen;
    if (n > maxNum) maxNum = n;
    emitStr('$n $gen obj\n');
    if (obj is PdfStream) {
      final dict = _cleanStreamDict(obj, file);
      final data = obj.decryptedRaw;
      dict.map['Length'] = PdfNum(data.length, isInt: true);
      emit(serializeObject(dict));
      emitStr('\nstream\n');
      emit(data);
      emitStr('\nendstream\nendobj\n');
    } else {
      emit(serializeObject(obj));
      emitStr('\nendobj\n');
    }
  }

  final size = maxNum + 1;
  final xrefStart = offset;
  emitStr('xref\n0 $size\n');
  // Free list: 0 -> first free -> ... -> 0.
  final free = <int>[
    for (var i = 1; i < size; i++)
      if (!offsets.containsKey(i)) i,
  ];
  String entryFor(int i) {
    if (i == 0) {
      final next = free.isEmpty ? 0 : free.first;
      return '${next.toString().padLeft(10, '0')} 65535 f \n';
    }
    final off = offsets[i];
    if (off != null) {
      return '${off.toString().padLeft(10, '0')} '
          '${gens[i]!.toString().padLeft(5, '0')} n \n';
    }
    return '';
  }

  final freePos = <int, int>{for (var k = 0; k < free.length; k++) free[k]: k};
  for (var i = 0; i < size; i++) {
    if (i == 0 || offsets.containsKey(i)) {
      emitStr(entryFor(i));
    } else {
      final k = freePos[i]!;
      final next = k + 1 < free.length ? free[k + 1] : 0;
      emitStr('${next.toString().padLeft(10, '0')} 00001 f \n');
    }
  }

  final trailer = PdfDict({'Size': PdfNum(size, isInt: true)});
  for (final k in const ['Root', 'Info', 'ID']) {
    final v = file.trailer[k];
    if (v != null) trailer.map[k] = v;
  }
  emitStr('trailer\n');
  emit(serializeObject(trailer));
  emitStr('\nstartxref\n$xrefStart\n%%EOF\n');
  return out.takeBytes();
}

PdfDict _cleanStreamDict(PdfStream s, PdfFile file) {
  final map = Map<String, PdfObject>.of(s.dict.map);
  final chain = filterChain(s.dict, file.resolve);
  final ci = chain.filters.indexOf('Crypt');
  if (ci >= 0) {
    final f = file.resolve(map['Filter']);
    final p = file.resolve(map['DecodeParms']);
    if (f is PdfArray) {
      final items = List<PdfObject>.of(f.items)..removeAt(ci);
      if (items.isEmpty) {
        map.remove('Filter');
        map.remove('DecodeParms');
      } else {
        map['Filter'] = PdfArray(items);
        if (p is PdfArray && ci < p.items.length) {
          final pi = List<PdfObject>.of(p.items)..removeAt(ci);
          map['DecodeParms'] = PdfArray(pi);
        }
      }
    } else {
      map.remove('Filter');
      map.remove('DecodeParms');
    }
  }
  return PdfDict(map);
}

// --- serialisation -------------------------------------------------------------

/// Serialises [o] in PDF syntax. Streams must be written by the caller.
Uint8List serializeObject(PdfObject o) {
  final b = BytesBuilder(copy: false);
  _write(b, o, 0);
  return b.takeBytes();
}

void _w(BytesBuilder b, String s) => b.add(latin1.encode(s));

String formatNumber(PdfNum n) {
  final v = n.value;
  if (v is int || n.isInt) return v.toInt().toString();
  final d = v.toDouble();
  if (!d.isFinite) return '0';
  if (d == d.truncateToDouble() && d.abs() < 1e15) return d.toInt().toString();
  var s = d.toStringAsFixed(6);
  if (s.contains('e') || s.contains('E')) s = '0';
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  }
  return s;
}

void _writeName(BytesBuilder b, String name) {
  b.addByte(0x2F);
  for (final c in utf8.encode(name)) {
    final regular =
        c > 0x20 &&
        c < 0x7F &&
        c != 0x23 &&
        !(c == 0x28 ||
            c == 0x29 ||
            c == 0x3C ||
            c == 0x3E ||
            c == 0x5B ||
            c == 0x5D ||
            c == 0x7B ||
            c == 0x7D ||
            c == 0x2F ||
            c == 0x25);
    if (regular) {
      b.addByte(c);
    } else {
      _w(b, '#${c.toRadixString(16).padLeft(2, '0').toUpperCase()}');
    }
  }
}

void _writeString(BytesBuilder b, PdfString s) {
  var printable = !s.isHex;
  if (printable) {
    for (final c in s.bytes) {
      if (c < 0x20 || c > 0x7E) {
        printable = false;
        break;
      }
    }
  }
  if (printable) {
    b.addByte(0x28);
    for (final c in s.bytes) {
      if (c == 0x28 || c == 0x29 || c == 0x5C) b.addByte(0x5C);
      b.addByte(c);
    }
    b.addByte(0x29);
  } else {
    b.addByte(0x3C);
    final sb = StringBuffer();
    for (final c in s.bytes) {
      sb.write(c.toRadixString(16).padLeft(2, '0').toUpperCase());
    }
    _w(b, sb.toString());
    b.addByte(0x3E);
  }
}

void _write(BytesBuilder b, PdfObject o, int depth) {
  if (depth > 200) {
    _w(b, 'null');
    return;
  }
  switch (o) {
    case PdfNull():
      _w(b, 'null');
    case PdfBool(:final value):
      _w(b, value ? 'true' : 'false');
    case PdfNum():
      _w(b, formatNumber(o));
    case PdfName(:final value):
      _writeName(b, value);
    case PdfString():
      _writeString(b, o);
    case PdfArray(:final items):
      b.addByte(0x5B);
      for (var i = 0; i < items.length; i++) {
        if (i > 0) b.addByte(0x20);
        _write(b, items[i], depth + 1);
      }
      b.addByte(0x5D);
    case PdfDict(:final map):
      _w(b, '<<');
      for (final e in map.entries) {
        _writeName(b, e.key);
        b.addByte(0x20);
        _write(b, e.value, depth + 1);
        b.addByte(0x20);
      }
      _w(b, '>>');
    case PdfRef(:final num, :final gen):
      _w(b, '$num $gen R');
    case PdfKeyword(:final value):
      _w(b, value);
    case PdfStream():
      // Streams only appear as top-level objects; write the dictionary.
      _write(b, o.dict, depth + 1);
  }
}
