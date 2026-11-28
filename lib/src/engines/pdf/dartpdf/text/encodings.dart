import 'dart:typed_data';

import '../objects.dart';
import 'font_tables_data.dart';

/// Code (0..255) to Unicode code point tables; 0 means undefined.
Int32List _parseEnc(String s) {
  final t = Int32List(256);
  if (s.isEmpty) return t;
  for (final pair in s.split(',')) {
    final i = pair.indexOf(':');
    t[int.parse(pair.substring(0, i), radix: 16)] = int.parse(
      pair.substring(i + 1),
      radix: 16,
    );
  }
  return t;
}

Int32List? _standard, _winAnsi, _macRoman, _pdfDoc, _symbol, _zapf;

/// The base encoding table for [name] (`StandardEncoding`, `WinAnsiEncoding`,
/// `MacRomanEncoding`, `PDFDocEncoding`, `MacExpertEncoding` is approximated
/// by Standard), or null for an unknown name.
Int32List? baseEncodingByName(String name) {
  switch (name) {
    case 'StandardEncoding':
      return standardEncodingTable;
    case 'WinAnsiEncoding':
      return winAnsiEncodingTable;
    case 'MacRomanEncoding':
      return macRomanEncodingTable;
    case 'PDFDocEncoding':
      return pdfDocEncodingTable;
    case 'MacExpertEncoding':
      return standardEncodingTable;
  }
  return null;
}

Int32List get standardEncodingTable =>
    _standard ??= _parseEnc(standardEncoding);
Int32List get winAnsiEncodingTable => _winAnsi ??= _parseEnc(winAnsiEncoding);
Int32List get macRomanEncodingTable =>
    _macRoman ??= _parseEnc(macRomanEncoding);
Int32List get symbolEncodingTable => _symbol ??= _parseEnc(symbolEncoding);
Int32List get zapfEncodingTable => _zapf ??= _parseEnc(zapfEncoding);

Int32List get pdfDocEncodingTable {
  var t = _pdfDoc;
  if (t == null) {
    t = Int32List(256);
    for (var c = 0x20; c < 256; c++) {
      final s = decodePdfText(Uint8List.fromList([c]));
      t[c] = s.runes.first;
    }
    _pdfDoc = t;
  }
  return t;
}

// --- Adobe Glyph List ------------------------------------------------------

Map<String, int>? _agl;

Map<String, int> get _glyphList {
  var m = _agl;
  if (m == null) {
    m = <String, int>{};
    for (final pair in glyphListData.split(',')) {
      final i = pair.lastIndexOf(':');
      m[pair.substring(0, i)] = int.parse(pair.substring(i + 1), radix: 16);
    }
    _agl = m;
  }
  return m;
}

/// Maps a glyph name to Unicode text following the AGL specification:
/// suffixes after `.` are dropped, `_` joins components, `uniXXXX` and
/// `uXXXX[XX]` are decoded. Returns null when the name is unknown.
String? glyphNameToUnicode(String name) {
  if (name.isEmpty || name == '.notdef') return null;
  var base = name;
  final dot = base.indexOf('.');
  if (dot == 0) return null;
  if (dot > 0) base = base.substring(0, dot);
  final parts = base.split('_');
  final sb = StringBuffer();
  for (final p in parts) {
    final s = _component(p);
    if (s == null) return null;
    sb.write(s);
  }
  final out = sb.toString();
  return out.isEmpty ? null : out;
}

final RegExp _hex4 = RegExp(r'^[0-9A-F]+$');

String? _component(String p) {
  final direct = _glyphList[p];
  if (direct != null) return String.fromCharCode(direct);
  if (p.startsWith('uni') && p.length >= 7 && (p.length - 3) % 4 == 0) {
    final hex = p.substring(3);
    if (_hex4.hasMatch(hex)) {
      final sb = StringBuffer();
      for (var i = 0; i < hex.length; i += 4) {
        final v = int.parse(hex.substring(i, i + 4), radix: 16);
        if (v >= 0xD800 && v <= 0xDFFF) return null;
        sb.writeCharCode(v);
      }
      return sb.toString();
    }
  }
  if (p.startsWith('u') && p.length >= 5 && p.length <= 7) {
    final hex = p.substring(1);
    if (_hex4.hasMatch(hex)) {
      final v = int.parse(hex, radix: 16);
      if (v <= 0x10FFFF && !(v >= 0xD800 && v <= 0xDFFF)) {
        return String.fromCharCode(v);
      }
    }
  }
  return null;
}
