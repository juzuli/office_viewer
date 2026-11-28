import 'dart:convert';
import 'dart:typed_data';

/// Hard limits applied while parsing untrusted PDF files.
final class PdfLimits {
  const PdfLimits({
    this.maxPdfObjects = 8000000,
    this.maxNesting = 96,
    this.maxStreamBytes = 256 * 1024 * 1024,
    this.maxObjectStreamObjects = 1000000,
    this.maxFormDepth = 12,
    this.maxPages = 1000000,
    this.maxContentOperators = 20000000,
  });

  /// Largest object number / number of xref entries accepted.
  final int maxPdfObjects;

  /// Deepest nesting of arrays / dictionaries.
  final int maxNesting;

  /// Largest decoded size of one stream.
  final int maxStreamBytes;

  /// Most objects accepted inside one object stream.
  final int maxObjectStreamObjects;

  /// Deepest nesting of form XObjects while interpreting content.
  final int maxFormDepth;

  /// Most pages walked in a page tree.
  final int maxPages;

  /// Most operators interpreted on one page.
  final int maxContentOperators;

  static const PdfLimits defaults = PdfLimits();
}

/// A PDF object. Indirect references are [PdfRef]; resolve them with
/// `PdfFile.resolve`.
sealed class PdfObject {
  const PdfObject();
}

final class PdfNull extends PdfObject {
  const PdfNull._();
  static const PdfNull instance = PdfNull._();
  @override
  String toString() => 'null';
}

final class PdfBool extends PdfObject {
  const PdfBool(this.value);
  final bool value;
  @override
  String toString() => '$value';
}

/// An integer or real number.
final class PdfNum extends PdfObject {
  const PdfNum(this.value, {this.isInt = false});
  final num value;
  final bool isInt;
  int get intValue => value.isFinite ? value.toInt() : 0;
  double get doubleValue => value.toDouble();
  @override
  String toString() => '$value';
}

final class PdfName extends PdfObject {
  const PdfName(this.value);
  final String value;
  @override
  bool operator ==(Object other) => other is PdfName && other.value == value;
  @override
  int get hashCode => value.hashCode;
  @override
  String toString() => '/$value';
}

final class PdfString extends PdfObject {
  const PdfString(this.bytes, {this.isHex = false});
  final Uint8List bytes;
  final bool isHex;

  /// Decodes as a PDF text string (UTF-16BE/LE with BOM, UTF-8 with BOM or
  /// PDFDocEncoding).
  String get text => decodePdfText(bytes);

  @override
  String toString() => '(${latin1.decode(bytes, allowInvalid: true)})';
}

final class PdfArray extends PdfObject {
  PdfArray(this.items);
  final List<PdfObject> items;
  int get length => items.length;
  @override
  String toString() => '[${items.join(' ')}]';
}

final class PdfDict extends PdfObject {
  PdfDict(this.map);
  PdfDict.empty() : map = {};
  final Map<String, PdfObject> map;
  PdfObject? operator [](String key) => map[key];
  bool containsKey(String key) => map.containsKey(key);
  @override
  String toString() =>
      '<<${map.entries.map((e) => '/${e.key} ${e.value}').join(' ')}>>';
}

/// A bare keyword or operator token (content streams, or junk in a file).
final class PdfKeyword extends PdfObject {
  const PdfKeyword(this.value);
  final String value;
  @override
  String toString() => value;
}

final class PdfRef extends PdfObject {
  const PdfRef(this.num, this.gen);
  final int num;
  final int gen;
  @override
  bool operator ==(Object other) =>
      other is PdfRef && other.num == num && other.gen == gen;
  @override
  int get hashCode => Object.hash(num, gen);
  @override
  String toString() => '$num $gen R';
}

/// A stream: a dictionary plus the stored (still filtered) bytes.
final class PdfStream extends PdfObject {
  PdfStream(this.dict, this.rawData, {this.decryptor, this.objNum = 0});
  final PdfDict dict;

  /// The bytes as stored in the file (a view, not a copy). They are
  /// encrypted when [decryptor] is non-null.
  final Uint8List rawData;

  /// Removes the file encryption from [rawData].
  final Uint8List Function(Uint8List)? decryptor;

  /// Object number this stream was read from (0 for synthetic streams).
  final int objNum;

  /// The stored bytes with file-level encryption removed, filters not applied.
  Uint8List get decryptedRaw =>
      decryptor == null ? rawData : decryptor!(rawData);

  @override
  String toString() => 'stream$dict(${rawData.length} bytes)';
}

/// The reason a file (or part of it) could not be parsed. Internal: the
/// facade turns it into a `CorruptDocumentError`.
class PdfParseException implements Exception {
  PdfParseException(this.message);
  final String message;
  @override
  String toString() => 'PdfParseException: $message';
}

// --- text strings -----------------------------------------------------------

const List<int> _pdfDocHigh = [
  // 0x80..0xA0
  0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192, 0x2044, //
  0x2039, 0x203A, 0x2212, 0x2030, 0x201E, 0x201C, 0x201D, 0x2018, //
  0x2019, 0x201A, 0x2122, 0xFB01, 0xFB02, 0x0141, 0x0152, 0x0160, //
  0x0178, 0x017D, 0x0131, 0x0142, 0x0153, 0x0161, 0x017E, 0xFFFD, //
  0x20AC,
];

/// Decodes a PDF "text string" (ISO 32000-1 section 7.9.2.2).
String decodePdfText(Uint8List b) {
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
    return _utf16(b, 2, false);
  }
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
    return _utf16(b, 2, true);
  }
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    return utf8.decode(b.sublist(3), allowMalformed: true);
  }
  final sb = StringBuffer();
  for (final c in b) {
    if (c >= 0x18 && c <= 0x1F) {
      // Breve, caron, circumflex, dot above, double acute, ogonek, ring, tilde.
      const low = [
        0x02D8,
        0x02C7,
        0x02C6,
        0x02D9,
        0x02DD,
        0x02DB,
        0x02DA,
        0x02DC,
      ];
      sb.writeCharCode(low[c - 0x18]);
    } else if (c >= 0x80 && c <= 0xA0) {
      sb.writeCharCode(_pdfDocHigh[c - 0x80]);
    } else {
      sb.writeCharCode(c);
    }
  }
  return sb.toString();
}

String _utf16(Uint8List b, int start, bool little) {
  final units = <int>[];
  for (var i = start; i + 1 < b.length; i += 2) {
    units.add(little ? (b[i + 1] << 8) | b[i] : (b[i] << 8) | b[i + 1]);
  }
  return String.fromCharCodes(units);
}
