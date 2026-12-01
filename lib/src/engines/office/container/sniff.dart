import 'dart:typed_data';

/// The kind of container a file is, decided from its first bytes.
enum FileContainer {
  /// `PK` zip (OOXML, ODF, or an encrypted-package wrapper).
  zip,

  /// OLE2 / Compound File Binary (legacy DOC/XLS/PPT or encrypted OOXML).
  cfb,

  /// Looks like plain text (no NUL bytes in the head).
  text,

  unknown,
}

/// Decides the [ContainerKind] of [bytes] from the head of the file.
FileContainer sniffContainer(Uint8List bytes) {
  if (bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4B &&
      (bytes[2] == 0x03 || bytes[2] == 0x05 || bytes[2] == 0x07)) {
    return FileContainer.zip;
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0xD0 &&
      bytes[1] == 0xCF &&
      bytes[2] == 0x11 &&
      bytes[3] == 0xE0 &&
      bytes[4] == 0xA1 &&
      bytes[5] == 0xB1 &&
      bytes[6] == 0x1A &&
      bytes[7] == 0xE1) {
    return FileContainer.cfb;
  }
  if (bytes.isEmpty) return FileContainer.unknown;
  final n = bytes.length < 512 ? bytes.length : 512;
  for (var i = 0; i < n; i++) {
    if (bytes[i] == 0) return FileContainer.unknown;
  }
  return FileContainer.text;
}
