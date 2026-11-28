import 'cjk_normalize_data.dart';

Map<int, int>? _cjk;

Map<int, int> get _cjkMap {
  var m = _cjk;
  if (m == null) {
    m = <int, int>{};
    for (final p in cjkNormalizeData.split(',')) {
      final i = p.indexOf(':');
      m[int.parse(p.substring(0, i), radix: 16)] = int.parse(
        p.substring(i + 1),
        radix: 16,
      );
    }
    _cjk = m;
  }
  return m;
}

/// Normalises the text of one glyph for search and copy: Latin ligatures
/// are expanded to their letters and CJK radical / compatibility forms
/// (which Skia-made PDFs emit through ToUnicode) map to the ordinary
/// ideographs.
String normalizeGlyphText(String t) {
  if (t.length == 1) {
    final c = t.codeUnitAt(0);
    if (c < 0x2E80 && (c < 0xFB00 || c > 0xFB06)) return t;
    switch (c) {
      case 0xFB00:
        return 'ff';
      case 0xFB01:
        return 'fi';
      case 0xFB02:
        return 'fl';
      case 0xFB03:
        return 'ffi';
      case 0xFB04:
        return 'ffl';
      case 0xFB05:
      case 0xFB06:
        return 'st';
    }
    final m = _cjkMap[c];
    return m == null ? t : String.fromCharCode(m);
  }
  var needs = false;
  for (var i = 0; i < t.length; i++) {
    final c = t.codeUnitAt(i);
    if (c >= 0x2E80) {
      needs = true;
      break;
    }
  }
  if (!needs) return t;
  final sb = StringBuffer();
  for (final r in t.runes) {
    sb.writeCharCode(_cjkMap[r] ?? r);
  }
  return sb.toString();
}
