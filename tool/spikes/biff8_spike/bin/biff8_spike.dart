// Spike (e): minimal pure-Dart CFB reader + BIFF8 workbook walker.
//
//   dart run bin/biff8_spike.dart <file.xls> [--compare converted.xlsx]
//
// Prints sheet names, SST size and the first 20 cell values (LABELSST, LABEL,
// NUMBER, RK, MULRK). With --compare it reads an XLSX (the Office Oxide
// convert output) and reports how many BIFF8 cells match it.
//
// Throwaway: no error recovery, BIFF8 only, no dates/formats/formulas.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

// ---------------------------------------------------------------- CFB reader

class Cfb {
  Cfb(this.bytes) {
    final h = ByteData.sublistView(bytes);
    const sig = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for (var i = 0; i < 8; i++) {
      if (bytes[i] != sig[i]) throw const FormatException('not a CFB file');
    }
    sectorSize = 1 << h.getUint16(0x1E, Endian.little);
    miniSectorSize = 1 << h.getUint16(0x20, Endian.little);
    final numFat = h.getUint32(0x2C, Endian.little);
    final firstDir = h.getUint32(0x30, Endian.little);
    miniCutoff = h.getUint32(0x38, Endian.little);
    final firstMiniFat = h.getUint32(0x3C, Endian.little);
    final numMiniFat = h.getUint32(0x40, Endian.little);
    var difat = h.getUint32(0x44, Endian.little);
    final numDifat = h.getUint32(0x48, Endian.little);

    // DIFAT -> list of FAT sector numbers.
    final fatSectors = <int>[];
    for (var i = 0; i < 109 && fatSectors.length < numFat; i++) {
      fatSectors.add(h.getUint32(0x4C + 4 * i, Endian.little));
    }
    for (var d = 0; d < numDifat && difat < _maxRegular; d++) {
      final off = _sectorOffset(difat);
      final per = sectorSize ~/ 4 - 1;
      for (var i = 0; i < per && fatSectors.length < numFat; i++) {
        fatSectors.add(
          ByteData.sublistView(bytes).getUint32(off + 4 * i, Endian.little),
        );
      }
      difat = ByteData.sublistView(bytes)
          .getUint32(off + sectorSize - 4, Endian.little);
    }
    // FAT.
    final fat = <int>[];
    for (final s in fatSectors) {
      final off = _sectorOffset(s);
      for (var i = 0; i < sectorSize ~/ 4; i++) {
        fat.add(
          ByteData.sublistView(bytes).getUint32(off + 4 * i, Endian.little),
        );
      }
    }
    _fat = fat;

    // Directory.
    final dirBytes = _readChain(firstDir);
    final dh = ByteData.sublistView(dirBytes);
    for (var o = 0; o + 128 <= dirBytes.length; o += 128) {
      final nameLen = dh.getUint16(o + 0x40, Endian.little);
      if (nameLen < 2) continue;
      final nameUnits = <int>[];
      for (var i = 0; i < nameLen ~/ 2 - 1; i++) {
        nameUnits.add(dh.getUint16(o + 2 * i, Endian.little));
      }
      entries.add(
        CfbEntry(
          name: String.fromCharCodes(nameUnits),
          type: dirBytes[o + 0x42],
          start: dh.getUint32(o + 0x74, Endian.little),
          size: dh.getUint32(o + 0x78, Endian.little),
        ),
      );
    }
    // Mini stream (stored in the root entry's regular chain) + miniFAT.
    final root = entries.first;
    _miniStream = _readChain(root.start);
    final mf = _readChain(firstMiniFat, maxSectors: numMiniFat);
    final mh = ByteData.sublistView(mf);
    _miniFat = [
      for (var i = 0; i + 4 <= mf.length; i += 4)
        mh.getUint32(i, Endian.little),
    ];
  }

  static const _maxRegular = 0xFFFFFFFA;
  final Uint8List bytes;
  late final int sectorSize;
  late final int miniSectorSize;
  late final int miniCutoff;
  late final List<int> _fat;
  late final List<int> _miniFat;
  late final Uint8List _miniStream;
  final List<CfbEntry> entries = [];

  int _sectorOffset(int s) => (s + 1) * sectorSize;

  Uint8List _readChain(int start, {int? maxSectors}) {
    final out = BytesBuilder(copy: false);
    var s = start;
    var n = 0;
    while (s < _maxRegular && (maxSectors == null || n < maxSectors)) {
      final off = _sectorOffset(s);
      out.add(Uint8List.sublistView(bytes, off, off + sectorSize));
      s = _fat[s];
      if (++n > 1 << 20) throw const FormatException('FAT loop');
    }
    return out.toBytes();
  }

  Uint8List? stream(String name) {
    final e = entries.where((e) => e.type == 2 && e.name == name).firstOrNull;
    if (e == null) return null;
    if (e.size < miniCutoff) {
      final out = BytesBuilder(copy: false);
      var s = e.start;
      while (s < _maxRegular) {
        final off = s * miniSectorSize;
        out.add(Uint8List.sublistView(_miniStream, off, off + miniSectorSize));
        s = _miniFat[s];
      }
      return Uint8List.sublistView(out.toBytes(), 0, e.size);
    }
    return Uint8List.sublistView(_readChain(e.start), 0, e.size);
  }
}

class CfbEntry {
  CfbEntry({
    required this.name,
    required this.type,
    required this.start,
    required this.size,
  });
  final String name;
  final int type;
  final int start;
  final int size;
}

// -------------------------------------------------------------- BIFF8 walker

class Rec {
  Rec(this.id, this.offset, this.data, this.chunks);
  final int id;
  final int offset;
  final Uint8List data;

  /// Data of this record followed by its CONTINUE payloads (for SST).
  final List<Uint8List> chunks;
}

/// Reads records starting at [start]; stops after EOF at depth 0.
Iterable<Rec> records(Uint8List b, int start) sync* {
  final h = ByteData.sublistView(b);
  var o = start;
  Rec? pending;
  var depth = 0;
  while (o + 4 <= b.length) {
    final id = h.getUint16(o, Endian.little);
    final len = h.getUint16(o + 2, Endian.little);
    final data = Uint8List.sublistView(b, o + 4, o + 4 + len);
    final here = o;
    o += 4 + len;
    if (id == 0x003C && pending != null) {
      pending.chunks.add(data);
      continue;
    }
    if (pending != null) {
      yield pending;
      pending = null;
    }
    pending = Rec(id, here, data, [data]);
    if (id == 0x0809) depth++;
    if (id == 0x000A) {
      depth--;
      yield pending;
      pending = null;
      if (depth <= 0) return;
    }
  }
  if (pending != null) yield pending;
}

/// Reads XLUnicodeRichExtendedString entries across CONTINUE boundaries.
class SstReader {
  SstReader(this.chunks);
  final List<Uint8List> chunks;
  int c = 0; // chunk
  int p = 0; // position in chunk

  int _u8() {
    if (p >= chunks[c].length) {
      c++;
      p = 0;
    }
    return chunks[c][p++];
  }

  int _u16() => _u8() | (_u8() << 8);
  int _u32() => _u16() | (_u16() << 16);

  String readString() {
    final cch = _u16();
    final flags = _u8();
    var high = flags & 1 != 0;
    final ext = flags & 4 != 0;
    final rich = flags & 8 != 0;
    final runs = rich ? _u16() : 0;
    final extLen = ext ? _u32() : 0;
    final units = <int>[];
    while (units.length < cch) {
      if (p >= chunks[c].length) {
        // Continuation of the character array starts with a new flag byte.
        c++;
        p = 0;
        high = chunks[c][p++] & 1 != 0;
      }
      if (high) {
        units.add(chunks[c][p] | (chunks[c][p + 1] << 8));
        p += 2;
      } else {
        units.add(chunks[c][p++]);
      }
    }
    // Skip rich-text runs (4 bytes each) and phonetic data.
    _skip(runs * 4 + extLen);
    return String.fromCharCodes(units);
  }

  void _skip(int n) {
    while (n > 0) {
      final avail = chunks[c].length - p;
      if (avail >= n) {
        p += n;
        return;
      }
      n -= avail;
      c++;
      p = 0;
    }
  }
}

double decodeRk(int rk) {
  final div100 = rk & 1 != 0;
  final isInt = rk & 2 != 0;
  double v;
  if (isInt) {
    v = (rk >> 2).toDouble();
    if (rk & 0x80000000 != 0) {
      v = ((rk | ~0xFFFFFFFF) >> 2).toDouble();
    }
  } else {
    final bd = ByteData(8)..setUint32(4, rk & 0xFFFFFFFC, Endian.little);
    v = bd.getFloat64(0, Endian.little);
  }
  return div100 ? v / 100 : v;
}

class Cell {
  Cell(this.row, this.col, this.value, this.kind);
  final int row;
  final int col;
  final Object value; // String or double
  final String kind;
  @override
  String toString() => 'R${row + 1}C${col + 1} [$kind] ${jsonEncode(value)}';
}

class Sheet {
  Sheet(this.name, this.offset);
  final String name;
  final int offset;
  final List<Cell> cells = [];
  final Map<int, int> recordCounts = {};
}

class Workbook {
  final List<Sheet> sheets = [];
  final List<String> sst = [];
  int sstTotal = 0;
  int sstUnique = 0;
}

Workbook parseWorkbook(Uint8List b) {
  final wb = Workbook();
  final h = ByteData.sublistView(b);
  // Globals substream.
  for (final r in records(b, 0)) {
    final d = ByteData.sublistView(r.data);
    switch (r.id) {
      case 0x0085: // BOUNDSHEET
        final pos = d.getUint32(0, Endian.little);
        final cch = r.data[6];
        final flags = r.data[7];
        final nameBytes = flags & 1 != 0
            ? Uint8List.sublistView(r.data, 8, 8 + 2 * cch)
            : Uint8List.sublistView(r.data, 8, 8 + cch);
        final name = flags & 1 != 0
            ? String.fromCharCodes([
                for (var i = 0; i < cch; i++)
                  nameBytes[2 * i] | (nameBytes[2 * i + 1] << 8),
              ])
            : String.fromCharCodes(nameBytes);
        wb.sheets.add(Sheet(name, pos));
      case 0x00FC: // SST
        wb.sstTotal = d.getUint32(0, Endian.little);
        wb.sstUnique = d.getUint32(4, Endian.little);
        final chunks = [Uint8List.sublistView(r.data, 8), ...r.chunks.skip(1)];
        final rd = SstReader(chunks);
        for (var i = 0; i < wb.sstUnique; i++) {
          wb.sst.add(rd.readString());
        }
    }
  }
  // Worksheet substreams.
  for (final s in wb.sheets) {
    for (final r in records(b, s.offset).skip(1)) {
      s.recordCounts.update(r.id, (n) => n + 1, ifAbsent: () => 1);
      final d = ByteData.sublistView(r.data);
      switch (r.id) {
        case 0x00FD: // LABELSST
          final idx = d.getUint32(6, Endian.little);
          s.cells.add(
            Cell(
              d.getUint16(0, Endian.little),
              d.getUint16(2, Endian.little),
              wb.sst[idx],
              'LABELSST',
            ),
          );
        case 0x0204: // LABEL (BIFF8: XLUnicodeString)
          final cch = d.getUint16(6, Endian.little);
          final high = r.data[8] & 1 != 0;
          final text = high
              ? String.fromCharCodes([
                  for (var i = 0; i < cch; i++)
                    d.getUint16(9 + 2 * i, Endian.little),
                ])
              : String.fromCharCodes(r.data.sublist(9, 9 + cch));
          s.cells.add(
            Cell(
              d.getUint16(0, Endian.little),
              d.getUint16(2, Endian.little),
              text,
              'LABEL',
            ),
          );
        case 0x0203: // NUMBER
          s.cells.add(
            Cell(
              d.getUint16(0, Endian.little),
              d.getUint16(2, Endian.little),
              d.getFloat64(6, Endian.little),
              'NUMBER',
            ),
          );
        case 0x027E: // RK
          s.cells.add(
            Cell(
              d.getUint16(0, Endian.little),
              d.getUint16(2, Endian.little),
              decodeRk(d.getUint32(6, Endian.little)),
              'RK',
            ),
          );
        case 0x00BD: // MULRK
          final row = d.getUint16(0, Endian.little);
          final first = d.getUint16(2, Endian.little);
          final n = (r.data.length - 6) ~/ 6;
          for (var i = 0; i < n; i++) {
            s.cells.add(
              Cell(
                row,
                first + i,
                decodeRk(d.getUint32(4 + 6 * i + 2, Endian.little)),
                'MULRK',
              ),
            );
          }
      }
    }
  }
  // Silence unused warning for h in globals-only builds.
  if (h.lengthInBytes < 0) throw StateError('unreachable');
  return wb;
}

// ------------------------------------------------------------- XLSX compare

/// sheet name -> "row,col" -> value (String or double)
Map<String, Map<String, Object>> readXlsx(Uint8List xlsx) {
  final zip = ZipDecoder().decodeBytes(xlsx);
  String text(String name) =>
      utf8.decode(zip.findFile(name)!.content, allowMalformed: true);
  final shared = <String>[];
  if (zip.findFile('xl/sharedStrings.xml') != null) {
    final doc = XmlDocument.parse(text('xl/sharedStrings.xml'));
    for (final si in doc.findAllElements('si')) {
      shared.add(si.findAllElements('t').map((t) => t.innerText).join());
    }
  }
  final wbDoc = XmlDocument.parse(text('xl/workbook.xml'));
  final rels = XmlDocument.parse(text('xl/_rels/workbook.xml.rels'));
  final relTarget = {
    for (final r in rels.findAllElements('Relationship'))
      r.getAttribute('Id')!: r.getAttribute('Target')!,
  };
  final out = <String, Map<String, Object>>{};
  for (final sh in wbDoc.findAllElements('sheet')) {
    final name = sh.getAttribute('name')!;
    final rid = sh.attributes.firstWhere((a) => a.name.local == 'id').value;
    var target = relTarget[rid]!;
    target = target.startsWith('/') ? target.substring(1) : 'xl/$target';
    final doc = XmlDocument.parse(text(target));
    final cells = <String, Object>{};
    for (final c in doc.findAllElements('c')) {
      final ref = c.getAttribute('r')!;
      final m = RegExp(r'^([A-Z]+)(\d+)$').firstMatch(ref)!;
      var col = 0;
      for (final ch in m.group(1)!.codeUnits) {
        col = col * 26 + (ch - 64);
      }
      final key = '${int.parse(m.group(2)!) - 1},${col - 1}';
      final t = c.getAttribute('t');
      final v = c.getElement('v')?.innerText;
      if (t == 's' && v != null) {
        cells[key] = shared[int.parse(v)];
      } else if (t == 'inlineStr') {
        cells[key] = c.findAllElements('t').map((e) => e.innerText).join();
      } else if (t == 'str' && v != null) {
        cells[key] = v;
      } else if (v != null) {
        final n = double.tryParse(v);
        if (n != null) cells[key] = n;
      }
    }
    out[name] = cells;
  }
  return out;
}

// --------------------------------------------------------------------- main

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: biff8_spike <file.xls> [--compare converted.xlsx]');
    exit(2);
  }
  final sw = Stopwatch()..start();
  final cfb = Cfb(File(args[0]).readAsBytesSync());
  final wbBytes = cfb.stream('Workbook') ?? cfb.stream('Book');
  if (wbBytes == null) {
    stderr.writeln('no Workbook stream (BIFF5 or not an XLS)');
    exit(1);
  }
  stdout.writeln(
    'CFB: sector ${cfb.sectorSize} B, '
    'streams: ${cfb.entries.where((e) => e.type == 2).map((e) => "${e.name}(${e.size})").join(", ")}',
  );
  final wb = parseWorkbook(wbBytes);
  sw.stop();
  stdout.writeln(
    'parse time: ${sw.elapsedMicroseconds / 1000} ms '
    '(CFB + BIFF8, whole file)',
  );
  stdout.writeln(
    'sheets (${wb.sheets.length}): '
    '${wb.sheets.map((s) => jsonEncode(s.name)).join(", ")}',
  );
  stdout.writeln(
    'SST: ${wb.sst.length} unique strings read '
    '(header: unique ${wb.sstUnique}, total refs ${wb.sstTotal})',
  );
  for (final s in wb.sheets) {
    stdout.writeln(
      'sheet ${jsonEncode(s.name)}: ${s.cells.length} cells '
      '(record ids: ${(s.recordCounts.keys.toList()..sort()).map((i) => "0x${i.toRadixString(16)}x${s.recordCounts[i]}").join(" ")})',
    );
  }
  final all = [for (final s in wb.sheets) ...s.cells.map((c) => (s.name, c))];
  stdout.writeln('first 20 cell values (stream order):');
  for (final (sheet, c) in all.take(20)) {
    stdout.writeln('  ${jsonEncode(sheet)} $c');
  }

  final ci = args.indexOf('--compare');
  if (ci >= 0 && ci + 1 < args.length) {
    final x = readXlsx(File(args[ci + 1]).readAsBytesSync());
    var match = 0, mismatch = 0, missing = 0;
    final examples = <String>[];
    for (final s in wb.sheets) {
      final cells = x[s.name];
      if (cells == null) {
        stdout.writeln(
          'compare: sheet ${jsonEncode(s.name)} missing in XLSX '
          '(XLSX sheets: ${x.keys.toList()})',
        );
        missing += s.cells.length;
        continue;
      }
      for (final c in s.cells) {
        final other = cells['${c.row},${c.col}'];
        final ok = switch ((c.value, other)) {
          (final double a, final double b) =>
            (a - b).abs() <= 1e-9 * (1 + a.abs()),
          (final String a, final String b) => a == b,
          _ => false,
        };
        if (ok) {
          match++;
        } else if (other == null) {
          missing++;
          if (examples.length < 8) examples.add('missing $c');
        } else {
          mismatch++;
          if (examples.length < 8)
            examples.add('mismatch $c vs ${jsonEncode(other)}');
        }
      }
      final extra =
          cells.keys.length -
          s.cells.where((c) => cells.containsKey('${c.row},${c.col}')).length;
      if (extra > 0) {
        stdout.writeln(
          'compare: sheet ${jsonEncode(s.name)} has $extra XLSX '
          'cells not produced by LABELSST/LABEL/NUMBER/RK/MULRK '
          '(formulas/booleans/errors are not decoded by the spike)',
        );
      }
    }
    final total = match + mismatch + missing;
    stdout.writeln(
      'compare vs ${args[ci + 1]}: $match/$total BIFF8 cells '
      'match the converted XLSX ($mismatch mismatched, $missing missing)',
    );
    for (final e in examples) {
      stdout.writeln('  $e');
    }
  }
}
