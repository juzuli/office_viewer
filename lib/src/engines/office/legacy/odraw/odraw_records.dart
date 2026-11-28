import 'dart:typed_data';

import '../../../../errors.dart';
import '../../limits.dart';

// Record walking for [MS-ODRAW] (OfficeArt) and, because PowerPoint reuses the
// same 8-byte record header, for [MS-PPT] records.

/// One record: an 8-byte header (`recVer` 4 bits, `recInstance` 12 bits,
/// `recType` 16 bits, `recLen` 32 bits) followed by [length] bytes.
///
/// A record whose declared length runs past the end of its parent is clamped
/// to the available bytes and flagged [truncated]; nothing here throws for a
/// bad length.
class OdRecord {
  const OdRecord._(
    this.buffer,
    this.offset,
    this.ver,
    this.inst,
    this.type,
    this.length,
    this.truncated,
  );

  /// The buffer the record lives in.
  final Uint8List buffer;

  /// Offset of the 8-byte header.
  final int offset;
  final int ver;
  final int inst;
  final int type;

  /// Body length after clamping to the parent.
  final int length;

  /// The declared length did not fit; the body was clamped.
  final bool truncated;

  /// `recVer == 0xF`: the body is a sequence of child records.
  bool get isContainer => ver == 0xF;

  /// Offset of the first body byte.
  int get dataStart => offset + 8;

  /// Offset just past the record.
  int get end => dataStart + length;

  /// The body (a view, no copy).
  Uint8List get data => Uint8List.sublistView(buffer, dataStart, end);

  /// Child records of a container (empty for an atom).
  List<OdRecord> get children =>
      isContainer ? OdRecords.read(buffer, dataStart, end) : const [];

  /// The first direct child of [type], or null.
  OdRecord? child(int type) {
    for (final c in children) {
      if (c.type == type) return c;
    }
    return null;
  }

  /// Every direct child of [type].
  List<OdRecord> childrenOfType(int type) => [
    for (final c in children)
      if (c.type == type) c,
  ];

  @override
  String toString() =>
      'OdRecord(0x${type.toRadixString(16)} v$ver i$inst len $length @$offset)';
}

/// Record-sequence reader and header parser.
class OdRecords {
  const OdRecords._();

  /// A guard against a body that is nothing but 8-byte empty records.
  static const int maxRecordsPerLevel = 1 << 20;

  /// Parses the header at [pos] of [buffer]; the body is clamped to [limit].
  /// Null when there is no room for a header before [limit].
  static OdRecord? at(Uint8List buffer, int pos, int limit) {
    if (pos < 0 || limit > buffer.length || pos + 8 > limit) return null;
    final verInst = buffer[pos] | (buffer[pos + 1] << 8);
    final type = buffer[pos + 2] | (buffer[pos + 3] << 8);
    final len =
        buffer[pos + 4] |
        (buffer[pos + 5] << 8) |
        (buffer[pos + 6] << 16) |
        (buffer[pos + 7] << 24);
    final room = limit - (pos + 8);
    final truncated = len > room;
    return OdRecord._(
      buffer,
      pos,
      verInst & 0xF,
      verInst >> 4,
      type,
      truncated ? room : len,
      truncated,
    );
  }

  /// All sibling records in `[start, end)`. Stops at a truncated header.
  static List<OdRecord> read(Uint8List buffer, int start, int end) {
    final out = <OdRecord>[];
    var pos = start;
    while (out.length < maxRecordsPerLevel) {
      final r = at(buffer, pos, end);
      if (r == null) break;
      out.add(r);
      pos = r.end;
    }
    return out;
  }

  /// Depth-first search for the first record of [type] under [records]
  /// (containers only), at most [maxDepth] levels deep.
  static OdRecord? find(
    Iterable<OdRecord> records,
    int type, {
    int maxDepth = 8,
  }) {
    for (final r in records) {
      if (r.type == type) return r;
      if (r.isContainer && maxDepth > 0) {
        final hit = find(r.children, type, maxDepth: maxDepth - 1);
        if (hit != null) return hit;
      }
    }
    return null;
  }
}

/// Limits the OfficeArt parser enforces (taken from [ResourceLimits]).
class OdLimits {
  const OdLimits({this.maxShapes = 5000, this.maxNesting = 64});

  factory OdLimits.from(ResourceLimits l) =>
      OdLimits(maxShapes: l.maxSlideShapes, maxNesting: l.maxGroupNesting);

  final int maxShapes;
  final int maxNesting;

  ResourceLimitError shapes(int actual) =>
      limitBreach('maxSlideShapes', actual, maxShapes, 'The drawing');

  ResourceLimitError nesting(int actual) =>
      limitBreach('maxGroupNesting', actual, maxNesting, 'The drawing');
}

/// Record types of [MS-ODRAW].
abstract final class OdType {
  static const dggContainer = 0xF000;
  static const bstoreContainer = 0xF001;
  static const dgContainer = 0xF002;
  static const spgrContainer = 0xF003;
  static const spContainer = 0xF004;
  static const dgg = 0xF006;
  static const bse = 0xF007;
  static const dg = 0xF008;
  static const spgr = 0xF009;
  static const sp = 0xF00A;
  static const opt = 0xF00B;
  static const textbox = 0xF00C;
  static const clientTextbox = 0xF00D;
  static const anchor = 0xF00E;
  static const childAnchor = 0xF00F;
  static const clientAnchor = 0xF010;
  static const clientData = 0xF011;
  static const blipEmf = 0xF01A;
  static const blipWmf = 0xF01B;
  static const blipPict = 0xF01C;
  static const blipJpeg = 0xF01D;
  static const blipPng = 0xF01E;
  static const blipDib = 0xF01F;
  static const blipTiff = 0xF029;
  static const blipJpegCmyk = 0xF02A;
  static const splitMenuColors = 0xF11E;
  static const secondaryOpt = 0xF121;
  static const tertiaryOpt = 0xF122;
}
