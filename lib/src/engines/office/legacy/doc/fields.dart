import 'dart:typed_data';

import 'fib.dart';

/// Field control characters in the text ([MS-DOC] 2.4.3): `0x13` begins a
/// field (instruction follows), `0x14` separates it from its result and
/// `0x15` ends it.
const int fieldBegin = 0x13;
const int fieldSeparator = 0x14;
const int fieldEnd = 0x15;

/// A parsed field instruction: `HYPERLINK "http://x" \l "bm"`.
class FieldInstruction {
  FieldInstruction(this.type, this.args, this.switches);

  /// Upper-cased field name (`HYPERLINK`, `PAGE`, `TOC`, ...), or `''`.
  final String type;

  /// Positional arguments (quotes removed).
  final List<String> args;

  /// Switches (`\l`) with their value, `''` when they take none.
  final Map<String, String> switches;

  /// A page number field whose result the paginator recomputes (`PAGE`,
  /// `NUMPAGES`); other page fields keep the result Word stored.
  bool get isPageNumber => type == 'PAGE' || type == 'NUMPAGES';

  /// The link target of a `HYPERLINK` field: the URL, `#bookmark` for an
  /// in-document anchor (`\l`), or `url#bookmark`; null when it has none.
  String? get hyperlink {
    if (type != 'HYPERLINK') return null;
    final url = args.isEmpty ? '' : args.first;
    final anchor = switches['l'];
    if (anchor != null && anchor.isNotEmpty) {
      return url.isEmpty ? '#$anchor' : '$url#$anchor';
    }
    return url.isEmpty ? null : url;
  }

  /// Parses [instruction] (the text between the begin and separator marks).
  static FieldInstruction parse(String instruction) {
    final tokens = _tokens(instruction);
    var type = '';
    final args = <String>[];
    final switches = <String, String>{};
    var i = 0;
    if (tokens.isNotEmpty && !tokens.first.startsWith(r'\')) {
      type = tokens.first.toUpperCase();
      i = 1;
    }
    while (i < tokens.length) {
      final t = tokens[i];
      if (t.startsWith(r'\') && t.length > 1) {
        final name = t.substring(1);
        var value = '';
        if (i + 1 < tokens.length && !tokens[i + 1].startsWith(r'\')) {
          // Only the switches that take an argument consume the next token.
          if ('lmtnf'.contains(name.toLowerCase()) && name.length == 1) {
            value = tokens[i + 1];
            i++;
          }
        }
        switches[name] = value;
      } else {
        args.add(t);
      }
      i++;
    }
    return FieldInstruction(type, args, switches);
  }

  static List<String> _tokens(String s) {
    final out = <String>[];
    var i = 0;
    while (i < s.length) {
      final c = s[i];
      if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
        i++;
      } else if (c == '"') {
        final buf = StringBuffer();
        i++;
        while (i < s.length && s[i] != '"') {
          if (s[i] == r'\' && i + 1 < s.length && s[i + 1] == '"') {
            buf.write('"');
            i += 2;
          } else {
            buf.write(s[i]);
            i++;
          }
        }
        i++; // closing quote
        out.add(buf.toString());
      } else {
        final start = i;
        while (i < s.length &&
            s[i] != ' ' &&
            s[i] != '\t' &&
            s[i] != '\r' &&
            s[i] != '\n') {
          i++;
        }
        out.add(s.substring(start, i));
      }
    }
    return out;
  }
}

/// One field character recorded by a `PlcfFld` ([MS-DOC] 2.8.25).
class FieldMark {
  const FieldMark(this.cp, this.kind, this.flt);

  final int cp;

  /// [fieldBegin], [fieldSeparator] or [fieldEnd].
  final int kind;

  /// For a begin mark the field type (`flt`: 3 REF, 13 TOC, 26 NUMPAGES,
  /// 33 PAGE, 37 PAGEREF, 88 HYPERLINK, ...); for an end mark its flags.
  final int flt;
}

/// The `PlcfFldMom` (main document) field marks.
class FieldPlc {
  FieldPlc(this.marks);

  const FieldPlc.empty() : marks = const [];

  final List<FieldMark> marks;

  /// `flt` of the field that begins at [cp], or null.
  int? typeAt(int cp) {
    var lo = 0, hi = marks.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final m = marks[mid];
      if (m.cp == cp) return m.kind == fieldBegin ? m.flt : null;
      if (m.cp < cp) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return null;
  }

  /// The instruction name for a `flt` value, for fields whose instruction
  /// text is unreadable.
  static String? nameOfFlt(int flt) => switch (flt) {
    3 => 'REF',
    13 => 'TOC',
    26 => 'NUMPAGES',
    33 => 'PAGE',
    37 => 'PAGEREF',
    88 => 'HYPERLINK',
    _ => null,
  };

  static FieldPlc parse(Uint8List table, FcLcb loc) {
    if (loc.lcb < 4 || loc.fc + loc.lcb > table.length) {
      return const FieldPlc.empty();
    }
    final d = ByteData.sublistView(table);
    final n = (loc.lcb - 4) ~/ 6;
    final dataBase = loc.fc + (n + 1) * 4;
    final marks = <FieldMark>[];
    for (var i = 0; i < n; i++) {
      final cp = d.getUint32(loc.fc + i * 4, Endian.little);
      final ch = table[dataBase + i * 2] & 0x1F;
      final flt = table[dataBase + i * 2 + 1];
      if (ch == fieldBegin || ch == fieldSeparator || ch == fieldEnd) {
        marks.add(FieldMark(cp, ch, flt));
      }
    }
    return FieldPlc(marks);
  }
}
