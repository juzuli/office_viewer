import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../../limits.dart';

/// Scans [bytes] (UTF-8 XML) and throws a [ResourceLimitError] when the
/// element nesting exceeds `limits.maxXmlDepth` or the element count exceeds
/// `limits.maxElementCount`.
///
/// This is a cheap byte-level pre-scan (no tree is built), so a hostile part
/// is rejected **before** `XmlDocument.parse` allocates anything. It skips
/// comments, CDATA, processing instructions and DOCTYPEs, and honours quotes
/// inside tags. It does not validate: malformed XML is left for the parser.
void guardXmlBytes(Uint8List bytes, ResourceLimits limits, {String? name}) {
  final n = bytes.length;
  final maxDepth = limits.maxXmlDepth;
  final maxElements = limits.maxElementCount;
  var depth = 0;
  var elements = 0;
  var i = 0;
  while (i < n) {
    if (bytes[i] != 0x3C) {
      i++;
      continue;
    }
    if (i + 1 >= n) break;
    final c = bytes[i + 1];
    if (c == 0x2F) {
      // </end>
      if (depth > 0) depth--;
      i = _skipTo(bytes, i + 2, 0x3E);
    } else if (c == 0x3F) {
      // <?pi ... ?>
      i = _skipSeq(bytes, i + 2, const [0x3F, 0x3E]);
    } else if (c == 0x21) {
      if (_startsWith(bytes, i, const [0x3C, 0x21, 0x2D, 0x2D])) {
        i = _skipSeq(bytes, i + 4, const [0x2D, 0x2D, 0x3E]);
      } else if (_startsWith(bytes, i, const [
        0x3C, 0x21, 0x5B, 0x43, 0x44, 0x41, 0x54, 0x41, 0x5B, //
      ])) {
        i = _skipSeq(bytes, i + 9, const [0x5D, 0x5D, 0x3E]);
      } else {
        i = _skipDoctype(bytes, i + 2);
      }
    } else {
      elements++;
      if (elements > maxElements) {
        throw limitBreach(
          'maxElementCount',
          elements,
          maxElements,
          name == null ? 'XML part' : 'XML part "$name"',
        );
      }
      depth++;
      if (depth > maxDepth) {
        throw limitBreach(
          'maxXmlDepth',
          depth,
          maxDepth,
          name == null ? 'XML part' : 'XML part "$name"',
        );
      }
      // Find the closing '>' outside quoted attribute values.
      var j = i + 1;
      int? quote;
      while (j < n) {
        final ch = bytes[j];
        if (quote != null) {
          if (ch == quote) quote = null;
        } else if (ch == 0x22 || ch == 0x27) {
          quote = ch;
        } else if (ch == 0x3E) {
          break;
        }
        j++;
      }
      if (j > i + 1 && j < n && bytes[j - 1] == 0x2F) depth--; // <a/>
      i = j + 1;
    }
  }
}

/// Parses [bytes] as UTF-8 XML after [guardXmlBytes].
XmlDocument parseXmlGuarded(
  Uint8List bytes,
  ResourceLimits limits, {
  String? name,
}) {
  guardXmlBytes(bytes, limits, name: name);
  return XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
}

int _skipTo(Uint8List b, int from, int byte) {
  var i = from;
  while (i < b.length && b[i] != byte) {
    i++;
  }
  return i + 1;
}

bool _startsWith(Uint8List b, int at, List<int> seq) {
  if (at + seq.length > b.length) return false;
  for (var k = 0; k < seq.length; k++) {
    if (b[at + k] != seq[k]) return false;
  }
  return true;
}

int _skipSeq(Uint8List b, int from, List<int> seq) {
  var i = from;
  while (i + seq.length <= b.length) {
    if (_startsWith(b, i, seq)) return i + seq.length;
    i++;
  }
  return b.length;
}

int _skipDoctype(Uint8List b, int from) {
  var i = from;
  var bracket = 0;
  while (i < b.length) {
    final ch = b[i];
    if (ch == 0x5B) {
      bracket++;
    } else if (ch == 0x5D) {
      if (bracket > 0) bracket--;
    } else if (ch == 0x3E && bracket == 0) {
      return i + 1;
    }
    i++;
  }
  return b.length;
}
