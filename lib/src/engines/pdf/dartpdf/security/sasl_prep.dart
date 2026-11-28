/// A compact SASLprep (RFC 4013) for PDF R6 passwords.
///
/// Implements the "map" step (non-ASCII spaces to U+0020, characters
/// commonly mapped to nothing removed) and a small NFKC subset (full-width
/// ASCII forms and the Latin ligatures). Full Unicode normalisation is not
/// implemented; the standard handler also tries the raw password.
String saslPrep(String input) {
  final sb = StringBuffer();
  for (final r in input.runes) {
    if (r == 0x00A0 ||
        r == 0x1680 ||
        (r >= 0x2000 && r <= 0x200A) ||
        r == 0x202F ||
        r == 0x205F ||
        r == 0x3000) {
      sb.writeCharCode(0x20);
      continue;
    }
    if (r == 0x00AD ||
        r == 0x034F ||
        r == 0x1806 ||
        (r >= 0x180B && r <= 0x180D) ||
        (r >= 0x200B && r <= 0x200D) ||
        r == 0x2060 ||
        (r >= 0xFE00 && r <= 0xFE0F) ||
        r == 0xFEFF) {
      continue;
    }
    if (r >= 0xFF01 && r <= 0xFF5E) {
      sb.writeCharCode(r - 0xFF01 + 0x21);
      continue;
    }
    switch (r) {
      case 0xFB00:
        sb.write('ff');
      case 0xFB01:
        sb.write('fi');
      case 0xFB02:
        sb.write('fl');
      case 0xFB03:
        sb.write('ffi');
      case 0xFB04:
        sb.write('ffl');
      default:
        sb.writeCharCode(r);
    }
  }
  return sb.toString();
}
