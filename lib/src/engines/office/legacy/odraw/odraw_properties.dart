import 'dart:typed_data';
import 'dart:ui' show Color;

import '../legacy_common.dart';
import 'odraw_records.dart';

/// Property ids of `OfficeArtFOPT` ([MS-ODRAW] 2.3), the ones the readers use.
abstract final class OdProp {
  static const rotation = 0x0004;
  static const textId = 0x0080;
  static const textLeft = 0x0081;
  static const textTop = 0x0082;
  static const textRight = 0x0083;
  static const textBottom = 0x0084;
  static const wrapText = 0x0085;
  static const anchorText = 0x0087;
  static const textBools = 0x00BF;
  static const cropTop = 0x0100;
  static const cropBottom = 0x0101;
  static const cropLeft = 0x0102;
  static const cropRight = 0x0103;
  static const pib = 0x0104;
  static const pibName = 0x0105;
  static const pictureBools = 0x013F;
  static const adjust1 = 0x0147;
  static const adjust10 = 0x0150;
  static const geometryBools = 0x017F;
  static const fillType = 0x0180;
  static const fillColor = 0x0181;
  static const fillOpacity = 0x0182;
  static const fillBackColor = 0x0183;
  static const fillBackOpacity = 0x0184;
  static const fillBlip = 0x0186;
  static const fillAngle = 0x018B;
  static const fillFocus = 0x018C;
  static const fillToLeft = 0x018D;
  static const fillToTop = 0x018E;
  static const fillToRight = 0x018F;
  static const fillToBottom = 0x0190;
  static const fillShadeColors = 0x0197;
  static const fillBools = 0x01BF;
  static const lineColor = 0x01C0;
  static const lineOpacity = 0x01C1;
  static const lineBackColor = 0x01C2;
  static const lineWidth = 0x01CB;
  static const lineStyle = 0x01CD;
  static const lineDashing = 0x01CE;
  static const lineStartArrow = 0x01D0;
  static const lineEndArrow = 0x01D1;
  static const lineBools = 0x01FF;
  static const shadowType = 0x0200;
  static const shadowBools = 0x023F;
  static const gtextUnicode = 0x00C0;
  static const gtextBools = 0x00FF;
  static const groupBools = 0x03BF;
}

/// The properties of one shape: the merge of its primary, secondary and
/// tertiary `OfficeArtFOPT` tables (later tables win).
///
/// A property is stored under its 14-bit id. Simple values are the raw 32-bit
/// operand; complex properties (strings, arrays) keep their data separately.
/// Boolean properties are packed: the low 16 bits hold the values and the
/// high 16 bits say which of them are explicitly set (see [flag]).
class OdProperties {
  OdProperties();

  final Map<int, int> _values = {};
  final Map<int, bool> _isBlipId = {};
  final Map<int, Uint8List> _complex = {};

  bool get isEmpty => _values.isEmpty && _complex.isEmpty;
  Iterable<int> get ids => {..._values.keys, ..._complex.keys};

  /// Parses an `OfficeArtFOPT` record ([count] is `recInstance`).
  void addFrom(OdRecord rec) {
    final data = rec.data;
    final count = rec.inst;
    final tableEnd = count * 6;
    if (tableEnd > data.length) {
      // A damaged count: use the whole entries that fit.
      _parse(data, data.length ~/ 6, data.length ~/ 6 * 6);
    } else {
      _parse(data, count, tableEnd);
    }
  }

  void _parse(Uint8List data, int count, int tableEnd) {
    final c = LeCursor(data);
    final complexIds = <int, int>{};
    for (var i = 0; i < count; i++) {
      final opid = c.u16();
      final op = c.u32();
      final id = opid & 0x3FFF;
      final isBid = opid & 0x4000 != 0;
      final isComplex = opid & 0x8000 != 0;
      if (isComplex) {
        complexIds[id] = op;
      } else {
        _values[id] = op;
        _isBlipId[id] = isBid;
      }
    }
    var pos = tableEnd;
    for (final e in complexIds.entries) {
      final len = e.value;
      if (len < 0 || pos + len > data.length) break;
      _complex[e.key] = Uint8List.sublistView(data, pos, pos + len);
      pos += len;
    }
  }

  bool has(int id) => _values.containsKey(id) || _complex.containsKey(id);

  /// The raw operand of [id], or [orElse].
  int? raw(int id) => _values[id];

  int intOr(int id, int orElse) => _values[id] ?? orElse;

  Uint8List? complex(int id) => _complex[id];

  /// A 16.16 fixed point value as a double.
  double? fixed(int id) {
    final v = _values[id];
    if (v == null) return null;
    final s = v >= 0x80000000 ? v - 0x100000000 : v;
    return s / 65536.0;
  }

  /// One flag of a packed boolean property [group]: null when its "use" bit
  /// (the flag's bit shifted 16 up) is not set, so the default applies.
  bool? flag(int group, int mask) {
    final v = _values[group];
    if (v == null) return null;
    if (v & (mask << 16) == 0) return null;
    return v & mask != 0;
  }

  /// The BLIP index (`pib`, 1-based into the BStore), or null.
  int? get blipIndex {
    final v = _values[OdProp.pib];
    return v == null || v == 0 ? null : v;
  }

  /// Shape rotation in degrees, clockwise (the property is 16.16 fixed).
  double get rotationDeg => fixed(OdProp.rotation) ?? 0;

  /// Fill type: 0 solid, 1 pattern, 2 texture, 3 picture, 4..7 shades.
  int get fillType => intOr(OdProp.fillType, 0);

  /// Whether the shape is filled, when stated; null when the file does not
  /// say (the reader then decides from the other fill properties).
  bool? get filled => flag(OdProp.fillBools, 0x10);

  /// Whether the shape is stroked, when stated.
  bool? get lined => flag(OdProp.lineBools, 0x08);

  /// Line width in EMU (default 9525 = 0.75 pt).
  int get lineWidthEmu => intOr(OdProp.lineWidth, 9525);

  /// Dash style: 0 solid, 1 dash, 2 dot, ... ([MS-ODRAW] `MSOLINEDASHING`).
  int get lineDash => intOr(OdProp.lineDashing, 0);

  /// Opacity as 0..1 (16.16 fixed, default fully opaque).
  double opacity(int id) {
    final v = fixed(id);
    return v == null ? 1.0 : v.clamp(0.0, 1.0);
  }

  /// Text frame insets in EMU (defaults 0.1 in / 0.05 in).
  int get textLeftEmu => intOr(OdProp.textLeft, 91440);
  int get textTopEmu => intOr(OdProp.textTop, 45720);
  int get textRightEmu => intOr(OdProp.textRight, 91440);
  int get textBottomEmu => intOr(OdProp.textBottom, 45720);

  /// Vertical text anchor: 0 top, 1 middle, 2 bottom (3..5 are the centred
  /// variants).
  int get anchorText => intOr(OdProp.anchorText, 0);

  /// Adjust values (`adjust1Value`..`adjust10Value`), in raw units.
  Map<int, int> get adjustValues => {
    for (var id = OdProp.adjust1; id <= OdProp.adjust10; id++)
      if (_values.containsKey(id)) id - OdProp.adjust1 + 1: _values[id]!,
  };

  /// Crop fractions (`left, top, right, bottom`), each 0..1 of the picture,
  /// or null when none is set.
  List<double>? get crop {
    final l = fixed(OdProp.cropLeft);
    final t = fixed(OdProp.cropTop);
    final r = fixed(OdProp.cropRight);
    final b = fixed(OdProp.cropBottom);
    if (l == null && t == null && r == null && b == null) return null;
    return [l ?? 0, t ?? 0, r ?? 0, b ?? 0];
  }

  /// WordArt / geometry text, when the shape has any (`gtextUNICODE`).
  String? get geometryText {
    final d = _complex[OdProp.gtextUnicode];
    if (d == null || d.length < 2) return null;
    var s = decodeUtf16Le(d, 0, d.length ~/ 2);
    final nul = s.indexOf('\u0000');
    if (nul >= 0) s = s.substring(0, nul);
    return s;
  }

  /// Gradient stops from `fillShadeColors` (`position 0..1`, colour operand).
  List<(double, OdColorRef)>? get shadeColors {
    final d = _complex[OdProp.fillShadeColors];
    if (d == null || d.length < 6) return null;
    final c = LeCursor(d);
    final n = c.u16();
    c.u16(); // nElemAlloc
    c.u16(); // cbElem (8)
    final out = <(double, OdColorRef)>[];
    for (var i = 0; i < n && c.remaining >= 8; i++) {
      final col = c.u32();
      final pos = c.i32();
      out.add((pos / 65536.0, OdColorRef(col)));
    }
    return out;
  }

  /// A colour property, or null when absent.
  OdColorRef? color(int id) {
    final v = _values[id];
    return v == null ? null : OdColorRef(v);
  }
}

/// An `OfficeArtCOLORREF`: byte 0 red (or an index), 1 green, 2 blue and byte
/// 3 flags. The reader resolves palette, scheme and system indices.
class OdColorRef {
  const OdColorRef(this.value);

  final int value;

  int get red => value & 0xFF;
  int get green => (value >> 8) & 0xFF;
  int get blue => (value >> 16) & 0xFF;
  int get flags => (value >> 24) & 0xFF;

  /// The red byte selects a colour of the slide's colour scheme.
  bool get isScheme => flags & 0x08 != 0;

  /// The red byte selects a system colour.
  bool get isSystem => flags & 0x10 != 0;

  /// A palette index (`fPaletteIndex`); not resolvable without a palette.
  bool get isPalette => flags & 0x01 != 0;

  /// Plain RGB (no index flag set).
  Color? get rgb => isScheme || isSystem || isPalette
      ? null
      : Color.fromARGB(0xFF, red, green, blue);

  @override
  String toString() => 'OdColorRef(0x${value.toRadixString(16)})';
}
