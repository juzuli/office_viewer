import 'dart:convert';
import 'dart:typed_data';

import 'cfb_writer.dart';

/// A small BIFF8 ([MS-XLS]) writer for tests: record builders plus a workbook
/// assembler that handles sheet offsets and `SST` `CONTINUE` splitting.
///
/// ```dart
/// final bytes = buildXls(
///   sst: ['hello'],
///   sheets: [SheetSpec('S1', [Biff.labelSst(0, 0, 0, 0), Biff.number(1, 0, 0, 3.5)])],
/// );
/// ```

Uint8List _u16(int v) =>
    Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);

class _W {
  final b = BytesBuilder();
  _W u8(int v) {
    b.addByte(v & 0xFF);
    return this;
  }

  _W u16(int v) {
    b.addByte(v & 0xFF);
    b.addByte((v >> 8) & 0xFF);
    return this;
  }

  _W u32(int v) {
    u16(v & 0xFFFF);
    return u16((v >> 16) & 0xFFFF);
  }

  _W f64(double v) {
    final d = ByteData(8)..setFloat64(0, v, Endian.little);
    b.add(d.buffer.asUint8List());
    return this;
  }

  _W bytes(List<int> v) {
    b.add(v);
    return this;
  }

  Uint8List done() => b.toBytes();
}

/// The text of an `XLUnicodeString` / `ShortXLUnicodeString` body (flags and
/// characters), with the length prefix of [lenBytes] (1 or 2).
Uint8List xlString(String s, {int lenBytes = 2, bool? highByte}) {
  final high = highByte ?? s.codeUnits.any((c) => c > 0xFF);
  final w = _W();
  if (lenBytes == 1) {
    w.u8(s.length);
  } else {
    w.u16(s.length);
  }
  w.u8(high ? 1 : 0);
  if (high) {
    for (final c in s.codeUnits) {
      w.u16(c);
    }
  } else {
    w.bytes(s.codeUnits);
  }
  return w.done();
}

/// Encodes an `RK` value.
abstract final class Rk {
  /// A 30-bit integer, optionally scaled by 1/100.
  static int integer(int v, {bool div100 = false}) =>
      ((v << 2) | 2 | (div100 ? 1 : 0)) & 0xFFFFFFFF;

  /// An IEEE double whose low 34 bits are zero (the top 30 bits are kept).
  static int double_(double v, {bool div100 = false}) {
    final bits = (ByteData(8)..setFloat64(0, v, Endian.little));
    final hi = bits.getUint32(4, Endian.little) & 0xFFFFFFFC;
    return hi | (div100 ? 1 : 0);
  }
}

/// One sheet of a test workbook.
class SheetSpec {
  SheetSpec(
    this.name,
    this.body, {
    this.state = 0,
    this.type = 0,
    this.withDimensions = true,
  });

  final String name;

  /// Records between the sheet's `BOF` and `EOF`.
  final List<Uint8List> body;

  /// 0 visible, 1 hidden, 2 very hidden.
  final int state;

  /// 0 worksheet, 2 chart sheet.
  final int type;
  final bool withDimensions;
}

/// An `XF` record description.
class XfSpec {
  const XfSpec({
    this.font = 0,
    this.format = 0,
    this.style = false,
    this.hAlign = 0,
    this.vAlign = 2,
    this.wrap = false,
    this.borderLeft = 0,
    this.borderRight = 0,
    this.borderTop = 0,
    this.borderBottom = 0,
    this.borderColor = 64,
    this.fill = 0,
    this.fore = 64,
    this.back = 65,
  });

  final int font, format;
  final bool style;
  final int hAlign, vAlign;
  final bool wrap;
  final int borderLeft, borderRight, borderTop, borderBottom, borderColor;
  final int fill, fore, back;
}

/// Record builders.
abstract final class Biff {
  static Uint8List record(int id, List<int> data) {
    final w = _W()
      ..u16(id)
      ..u16(data.length)
      ..bytes(data);
    return w.done();
  }

  static Uint8List bof(int type, {int version = 0x0600}) => record(
    0x0809,
    (_W()
          ..u16(version)
          ..u16(type)
          ..u16(0x0DBB)
          ..u16(0x07CC)
          ..u32(0)
          ..u32(6))
        .done(),
  );

  static Uint8List eof() => record(0x000A, const []);

  static Uint8List codePage(int cp) => record(0x0042, _u16(cp));
  static Uint8List dateMode(bool is1904) =>
      record(0x0022, _u16(is1904 ? 1 : 0));

  static Uint8List filePass({int type = 1}) => record(
    0x002F,
    (_W()
          ..u16(type)
          ..u16(1)
          ..u16(1))
        .done(),
  );

  static Uint8List font(
    String name, {
    double size = 10,
    bool bold = false,
    bool italic = false,
    bool strike = false,
    int underline = 0,
    int color = 8,
  }) {
    final w = _W()
      ..u16((size * 20).round())
      ..u16((italic ? 2 : 0) | (strike ? 8 : 0))
      ..u16(color)
      ..u16(bold ? 700 : 400)
      ..u16(0)
      ..u8(underline)
      ..u8(0)
      ..u8(0)
      ..u8(0)
      ..bytes(xlString(name, lenBytes: 1));
    return record(0x0031, w.done());
  }

  static Uint8List format(int id, String code) => record(
    0x041E,
    (_W()
          ..u16(id)
          ..bytes(xlString(code)))
        .done(),
  );

  static Uint8List palette(List<int> rgb) {
    final w = _W()..u16(rgb.length);
    for (final c in rgb) {
      w
        ..u8((c >> 16) & 0xFF)
        ..u8((c >> 8) & 0xFF)
        ..u8(c & 0xFF)
        ..u8(0);
    }
    return record(0x0092, w.done());
  }

  static Uint8List xf(XfSpec x) {
    final w = _W()
      ..u16(x.font)
      ..u16(x.format)
      ..u16(x.style ? 0xFFF5 : 0x0001) // fLocked | style / parent
      ..u8(x.hAlign | (x.wrap ? 8 : 0) | (x.vAlign << 4))
      ..u8(0)
      ..u8(0)
      ..u8(0xFC)
      ..u16(
        x.borderLeft |
            (x.borderRight << 4) |
            (x.borderTop << 8) |
            (x.borderBottom << 12),
      )
      ..u16(x.borderColor | (x.borderColor << 7))
      ..u32(x.borderColor | (x.borderColor << 7) | (x.fill << 26))
      ..u16(x.fore | (x.back << 7));
    return record(0x00E0, w.done());
  }

  static Uint8List boundSheet(
    String name,
    int offset, {
    int state = 0,
    int type = 0,
  }) => record(
    0x0085,
    (_W()
          ..u32(offset)
          ..u8(state)
          ..u8(type)
          ..bytes(xlString(name, lenBytes: 1)))
        .done(),
  );

  // ---- worksheet records ------------------------------------------------

  static Uint8List dimensions(int r0, int r1, int c0, int c1) => record(
    0x0200,
    (_W()
          ..u32(r0)
          ..u32(r1)
          ..u16(c0)
          ..u16(c1)
          ..u16(0))
        .done(),
  );

  static Uint8List row(
    int row, {
    double heightPt = 15,
    bool hidden = false,
    bool custom = false,
    int xf = 0,
  }) => record(
    0x0208,
    (_W()
          ..u16(row)
          ..u16(0)
          ..u16(0)
          ..u16((heightPt * 20).round())
          ..u16(0)
          ..u16(0)
          ..u16((hidden ? 0x20 : 0) | (custom ? 0x40 : 0) | 0x100)
          ..u16(xf))
        .done(),
  );

  static Uint8List colInfo(
    int first,
    int last,
    double widthChars, {
    bool hidden = false,
    bool custom = true,
    int xf = 0,
  }) => record(
    0x007D,
    (_W()
          ..u16(first)
          ..u16(last)
          ..u16((widthChars * 256).round())
          ..u16(xf)
          ..u16((hidden ? 1 : 0) | (custom ? 2 : 0))
          ..u16(0))
        .done(),
  );

  static Uint8List defColWidth(int chars) => record(0x0055, _u16(chars));

  static Uint8List defaultRowHeight(double pt) => record(
    0x0225,
    (_W()
          ..u16(0)
          ..u16((pt * 20).round()))
        .done(),
  );

  static Uint8List labelSst(int row, int col, int xf, int isst) => record(
    0x00FD,
    (_W()
          ..u16(row)
          ..u16(col)
          ..u16(xf)
          ..u32(isst))
        .done(),
  );

  static Uint8List label(int row, int col, int xf, String s) => record(
    0x0204,
    (_W()
          ..u16(row)
          ..u16(col)
          ..u16(xf)
          ..bytes(xlString(s)))
        .done(),
  );

  static Uint8List number(int row, int col, int xf, double v) => record(
    0x0203,
    (_W()
          ..u16(row)
          ..u16(col)
          ..u16(xf)
          ..f64(v))
        .done(),
  );

  static Uint8List rk(int row, int col, int xf, int rk) => record(
    0x027E,
    (_W()
          ..u16(row)
          ..u16(col)
          ..u16(xf)
          ..u32(rk))
        .done(),
  );

  static Uint8List mulRk(int row, int firstCol, List<(int xf, int rk)> cells) {
    final w = _W()
      ..u16(row)
      ..u16(firstCol);
    for (final (xf, rk) in cells) {
      w
        ..u16(xf)
        ..u32(rk);
    }
    w.u16(firstCol + cells.length - 1);
    return record(0x00BD, w.done());
  }

  static Uint8List boolErr(
    int row,
    int col,
    int xf,
    int v, {
    bool error = false,
  }) => record(
    0x0205,
    (_W()
          ..u16(row)
          ..u16(col)
          ..u16(xf)
          ..u8(v)
          ..u8(error ? 1 : 0))
        .done(),
  );

  static Uint8List blank(int row, int col, int xf) => record(
    0x0201,
    (_W()
          ..u16(row)
          ..u16(col)
          ..u16(xf))
        .done(),
  );

  static Uint8List mulBlank(int row, int firstCol, List<int> xfs) {
    final w = _W()
      ..u16(row)
      ..u16(firstCol);
    for (final x in xfs) {
      w.u16(x);
    }
    w.u16(firstCol + xfs.length - 1);
    return record(0x00BE, w.done());
  }

  /// A `FORMULA` with a cached [result]: a `double`, `bool`, a `String`
  /// (followed by a `STRING` record by the caller), `FormulaError` or `null`
  /// (empty string).
  static Uint8List formula(int row, int col, int xf, Object? result) {
    final w = _W()
      ..u16(row)
      ..u16(col)
      ..u16(xf);
    if (result is double) {
      w.f64(result);
    } else {
      final typed = ByteData(8)..setUint16(6, 0xFFFF, Endian.little);
      if (result is String) {
        typed.setUint8(0, 0);
      } else if (result is bool) {
        typed.setUint8(0, 1);
        typed.setUint8(2, result ? 1 : 0);
      } else if (result is FormulaError) {
        typed.setUint8(0, 2);
        typed.setUint8(2, result.code);
      } else {
        typed.setUint8(0, 3);
      }
      w.bytes(typed.buffer.asUint8List());
    }
    w
      ..u16(0)
      ..u32(0)
      ..u16(1)
      ..u8(0x1E) // ptgInt token with a dummy operand
      ..u16(0);
    return record(0x0006, w.done());
  }

  static Uint8List stringRecord(String s) => record(0x0207, xlString(s));

  static Uint8List mergeCells(List<(int r0, int r1, int c0, int c1)> merges) {
    final w = _W()..u16(merges.length);
    for (final (r0, r1, c0, c1) in merges) {
      w
        ..u16(r0)
        ..u16(r1)
        ..u16(c0)
        ..u16(c1);
    }
    return record(0x00E5, w.done());
  }

  /// `HLINK` for a URL (`display` and `location` optional).
  static Uint8List hlinkUrl(
    int r0,
    int r1,
    int c0,
    int c1,
    String url, {
    String? display,
    String? location,
    bool savedAsString = false,
  }) {
    List<int> hlStr(String s) {
      final w = _W()..u32(s.length + 1);
      for (final c in s.codeUnits) {
        w.u16(c);
      }
      w.u16(0);
      return w.done();
    }

    var flags = 0x01 | 0x02;
    if (display != null) flags |= 0x10;
    if (location != null) flags |= 0x08;
    if (savedAsString) flags |= 0x100;
    final w = _W()
      ..u16(r0)
      ..u16(r1)
      ..u16(c0)
      ..u16(c1)
      ..bytes(_hlinkGuid)
      ..u32(2)
      ..u32(flags);
    if (display != null) w.bytes(hlStr(display));
    if (savedAsString) {
      w.bytes(hlStr(url));
    } else {
      w.bytes(_urlMoniker);
      final urlBytes = _W();
      for (final c in url.codeUnits) {
        urlBytes.u16(c);
      }
      urlBytes.u16(0);
      final u = urlBytes.done();
      w
        ..u32(u.length)
        ..bytes(u);
    }
    if (location != null) w.bytes(hlStr(location));
    return record(0x01B8, w.done());
  }

  /// `HLINK` to a place in this workbook (no moniker).
  static Uint8List hlinkLocation(
    int r0,
    int r1,
    int c0,
    int c1,
    String location, {
    String? display,
  }) {
    var flags = 0x08;
    if (display != null) flags |= 0x10;
    final w = _W()
      ..u16(r0)
      ..u16(r1)
      ..u16(c0)
      ..u16(c1)
      ..bytes(_hlinkGuid)
      ..u32(2)
      ..u32(flags);
    List<int> hlStr(String s) {
      final x = _W()..u32(s.length + 1);
      for (final c in s.codeUnits) {
        x.u16(c);
      }
      x.u16(0);
      return x.done();
    }

    if (display != null) w.bytes(hlStr(display));
    w.bytes(hlStr(location));
    return record(0x01B8, w.done());
  }

  /// `HLINK` to a file (File moniker).
  static Uint8List hlinkFile(
    int r0,
    int r1,
    int c0,
    int c1,
    String path, {
    int up = 0,
  }) {
    final w = _W()
      ..u16(r0)
      ..u16(r1)
      ..u16(c0)
      ..u16(c1)
      ..bytes(_hlinkGuid)
      ..u32(2)
      ..u32(0x01 | 0x02)
      ..bytes(_fileMoniker)
      ..u16(up);
    final ansi = [...ascii.encode(path), 0];
    w
      ..u32(ansi.length)
      ..bytes(ansi)
      ..u16(0xFFFF)
      ..u16(0)
      ..bytes(List.filled(20, 0));
    final uni = _W();
    for (final c in path.codeUnits) {
      uni.u16(c);
    }
    final u = uni.done();
    w
      ..u32(u.length + 6)
      ..u32(u.length)
      ..u16(3)
      ..bytes(u);
    return record(0x01B8, w.done());
  }

  static Uint8List window2({bool grid = true, bool frozen = false}) => record(
    0x023E,
    (_W()
          ..u16((grid ? 0x0002 : 0) | (frozen ? 0x0008 : 0) | 0x0400)
          ..u16(0)
          ..u16(0)
          ..u16(0x40)
          ..u32(0)
          ..u16(100)
          ..u16(0)
          ..u32(0))
        .done(),
  );

  static Uint8List pane(int x, int y) => record(
    0x0041,
    (_W()
          ..u16(x)
          ..u16(y)
          ..u16(y)
          ..u16(x)
          ..u8(0))
        .done(),
  );

  static Uint8List msoDrawing() => record(0x00EC, List.filled(8, 0));

  /// A nested chart substream (`BOF`, a few records, `EOF`).
  static List<Uint8List> chartSubstream() => [
    bof(0x0020),
    record(0x1001, List.filled(16, 0)),
    eof(),
  ];

  static const _hlinkGuid = [
    0xD0, 0xC9, 0xEA, 0x79, 0xF9, 0xBA, 0xCE, 0x11, //
    0x8C, 0x82, 0x00, 0xAA, 0x00, 0x4B, 0xA9, 0x0B,
  ];
  static const _urlMoniker = [
    0xE0, 0xC9, 0xEA, 0x79, 0xF9, 0xBA, 0xCE, 0x11, //
    0x8C, 0x82, 0x00, 0xAA, 0x00, 0x4B, 0xA9, 0x0B,
  ];
  static const _fileMoniker = [
    0x03, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, //
    0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46,
  ];
}

/// A cell error value for [Biff.formula].
class FormulaError {
  const FormulaError(this.code);
  final int code;
  static const div0 = FormulaError(0x07);
  static const na = FormulaError(0x2A);
}

/// One `SST` entry. [text] is stored compressed when every character fits in
/// a byte, unless [utf16] is forced.
class SstEntry {
  const SstEntry(this.text, {this.utf16, this.richRuns = 0, this.extBytes = 0});
  final String text;
  final bool? utf16;
  final int richRuns;
  final int extBytes;
}

/// Builds the records of an `SST` (the `SST` record plus `CONTINUE`s) with
/// payloads of at most [maxPayload] bytes. Splits characters across records
/// with a repeated flags byte, as Excel does; splits elsewhere without one.
List<Uint8List> buildSst(
  List<Object> strings, {
  int maxPayload = 8224,
  int? totalRefs,
}) {
  final entries = [
    for (final s in strings) s is SstEntry ? s : SstEntry(s as String),
  ];
  final segments = <_W>[_W()];
  var used = 0;
  void newSegment() {
    segments.add(_W());
    used = 0;
  }

  void fixed(List<int> bytes) {
    if (used + bytes.length > maxPayload) newSegment();
    segments.last.bytes(bytes);
    used += bytes.length;
  }

  void raw(int n) {
    var left = n;
    while (left > 0) {
      if (used >= maxPayload) newSegment();
      final take = left < maxPayload - used ? left : maxPayload - used;
      segments.last.bytes(List.filled(take, 0xAB));
      used += take;
      left -= take;
    }
  }

  fixed(
    (_W()
          ..u32(totalRefs ?? entries.length)
          ..u32(entries.length))
        .done(),
  );
  for (final e in entries) {
    final high = e.utf16 ?? e.text.codeUnits.any((c) => c > 0xFF);
    final flags =
        (high ? 1 : 0) | (e.richRuns > 0 ? 8 : 0) | (e.extBytes > 0 ? 4 : 0);
    final head = _W()
      ..u16(e.text.length)
      ..u8(flags);
    if (e.richRuns > 0) head.u16(e.richRuns);
    if (e.extBytes > 0) head.u32(e.extBytes);
    fixed(head.done());
    var i = 0;
    final unit = high ? 2 : 1;
    var needFlag = false;
    while (i < e.text.length) {
      if (maxPayload - used < unit) {
        newSegment();
        needFlag = true;
      }
      if (needFlag) {
        // A continuation inside the characters repeats the flags byte.
        segments.last.u8(high ? 1 : 0);
        used += 1;
        needFlag = false;
      }
      final room = (maxPayload - used) ~/ unit;
      if (room < 1) throw StateError('maxPayload too small');
      final fit = room < e.text.length - i ? room : e.text.length - i;
      final w = segments.last;
      for (var k = 0; k < fit; k++) {
        final c = e.text.codeUnitAt(i + k);
        if (high) {
          w.u16(c);
        } else {
          w.u8(c);
        }
      }
      used += fit * unit;
      i += fit;
    }
    raw(e.richRuns * 4);
    raw(e.extBytes);
  }
  return [
    Biff.record(0x00FC, segments.first.done()),
    for (var i = 1; i < segments.length; i++)
      Biff.record(0x003C, segments[i].done()),
  ];
}

/// Assembles a BIFF8 workbook stream.
///
/// [styles] are the records between `CODEPAGE` and `BOUNDSHEET` (fonts,
/// formats, XFs, palette). When omitted, a default of five fonts and two
/// XFs is written. [extraGlobals] are written right after `BOF` (e.g. a
/// `FILEPASS`).
Uint8List buildWorkbookStream({
  required List<SheetSpec> sheets,
  List<Object> sst = const [],
  List<Uint8List>? styles,
  List<Uint8List> extraGlobals = const [],
  bool date1904 = false,
  int sstMaxPayload = 8224,
  int version = 0x0600,
}) {
  final globals = <Uint8List>[
    Biff.bof(0x0005, version: version),
    ...extraGlobals,
    Biff.codePage(1252),
    Biff.dateMode(date1904),
    ...(styles ?? defaultStyles()),
  ];
  final sstRecords = sst.isEmpty
      ? <Uint8List>[]
      : buildSst(sst, maxPayload: sstMaxPayload);
  // Sizes of the globals are position independent: BOUNDSHEET records have a
  // fixed size per sheet name.
  final boundSheetSizes = [
    for (final s in sheets)
      Biff.boundSheet(s.name, 0, state: s.state, type: s.type).length,
  ];
  var globalsLen = Biff.eof().length;
  for (final g in globals) {
    globalsLen += g.length;
  }
  for (final g in sstRecords) {
    globalsLen += g.length;
  }
  for (final n in boundSheetSizes) {
    globalsLen += n;
  }
  final sheetBytes = <Uint8List>[];
  for (final s in sheets) {
    final b = BytesBuilder()
      ..add(Biff.bof(s.type == 2 ? 0x0020 : 0x0010, version: version));
    if (s.withDimensions && s.type == 0) b.add(Biff.dimensions(0, 1, 0, 1));
    for (final r in s.body) {
      b.add(r);
    }
    b.add(Biff.eof());
    sheetBytes.add(b.toBytes());
  }
  final out = BytesBuilder();
  for (final g in globals) {
    out.add(g);
  }
  for (final g in sstRecords) {
    out.add(g);
  }
  var offset = globalsLen;
  for (var i = 0; i < sheets.length; i++) {
    out.add(
      Biff.boundSheet(
        sheets[i].name,
        offset,
        state: sheets[i].state,
        type: sheets[i].type,
      ),
    );
    offset += sheetBytes[i].length;
  }
  out.add(Biff.eof());
  for (final s in sheetBytes) {
    out.add(s);
  }
  return out.toBytes();
}

/// Five fonts (so the skipped index 4 matters), the 16 style XFs of a
/// regular file collapsed to one, and one default cell XF: `ixfe 0` is the
/// style XF, `ixfe 1` the default cell XF.
List<Uint8List> defaultStyles() => [
  for (var i = 0; i < 5; i++) Biff.font('Arial'),
  Biff.xf(const XfSpec(style: true)),
  Biff.xf(const XfSpec()),
];

/// A whole `.xls` file: [buildWorkbookStream] wrapped in a compound file.
Uint8List buildXls({
  required List<SheetSpec> sheets,
  List<Object> sst = const [],
  List<Uint8List>? styles,
  List<Uint8List> extraGlobals = const [],
  bool date1904 = false,
  int sstMaxPayload = 8224,
  int version = 0x0600,
  String streamName = 'Workbook',
  int cfbVersion = 3,
}) {
  final stream = buildWorkbookStream(
    sheets: sheets,
    sst: sst,
    styles: styles,
    extraGlobals: extraGlobals,
    date1904: date1904,
    sstMaxPayload: sstMaxPayload,
    version: version,
  );
  return buildCfbFile({streamName: stream}, version: cfbVersion);
}
