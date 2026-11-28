import 'dart:typed_data';

import '../legacy_common.dart';
import 'odraw_properties.dart';
import 'odraw_records.dart';
import 'odraw_shape_types.dart';

/// An integer rectangle in the unit of its coordinate space (PowerPoint: master
/// units, 576 per inch).
class OdRect {
  const OdRect(this.left, this.top, this.right, this.bottom);

  final int left;
  final int top;
  final int right;
  final int bottom;

  int get width => right - left;
  int get height => bottom - top;

  /// `OfficeArtChildAnchor` / `OfficeArtFSPGR`: left, top, right, bottom (i32).
  static OdRect? fromLtrb32(Uint8List d) {
    if (d.length < 16) return null;
    final c = LeCursor(d);
    final l = c.i32(), t = c.i32(), r = c.i32(), b = c.i32();
    return OdRect(l, t, r, b);
  }

  /// The PowerPoint client anchor: `SmallRectStruct` (8 bytes: top, left,
  /// right, bottom as i16) or `RectStruct` (16 bytes, same order as i32).
  static OdRect? fromPptClientAnchor(Uint8List d) {
    if (d.length >= 16) {
      final c = LeCursor(d);
      final t = c.i32(), l = c.i32(), r = c.i32(), b = c.i32();
      return OdRect(l, t, r, b);
    }
    if (d.length >= 8) {
      final c = LeCursor(d);
      final t = c.i16(), l = c.i16(), r = c.i16(), b = c.i16();
      return OdRect(l, t, r, b);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is OdRect &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() => 'OdRect($left, $top, $right, $bottom)';
}

/// `OfficeArtFSP` flag bits.
abstract final class OdSpFlag {
  static const group = 0x0001;
  static const child = 0x0002;
  static const patriarch = 0x0004;
  static const deleted = 0x0008;
  static const ole = 0x0010;
  static const haveMaster = 0x0020;
  static const flipH = 0x0040;
  static const flipV = 0x0080;
  static const connector = 0x0100;
  static const haveAnchor = 0x0200;
  static const background = 0x0400;
  static const haveSpt = 0x0800;
}

/// One shape (`OfficeArtSpContainer`) with the hosts' records left raw: the
/// PowerPoint reader parses [clientData], [clientTextbox] and [clientAnchor]
/// itself.
class OdShape {
  OdShape({
    required this.spid,
    required this.shapeType,
    required this.flags,
    required this.props,
    this.childAnchor,
    this.clientAnchor,
    this.groupRect,
    this.clientData,
    this.clientTextbox,
    this.children = const [],
  });

  final int spid;

  /// `MSOSPT` (the `recInstance` of the FSP).
  final int shapeType;
  final int flags;
  final OdProperties props;

  /// Anchor within the parent group's child space.
  final OdRect? childAnchor;

  /// Raw `OfficeArtClientAnchor` body (host specific).
  final Uint8List? clientAnchor;

  /// The group's own child coordinate space (`OfficeArtFSPGR`).
  final OdRect? groupRect;

  /// `OfficeArtClientData` / `OfficeArtClientTextbox` containers.
  final OdRecord? clientData;
  final OdRecord? clientTextbox;

  /// For a group: its member shapes (which may be groups).
  final List<OdShape> children;

  bool get isGroup => flags & OdSpFlag.group != 0;
  bool get isChild => flags & OdSpFlag.child != 0;
  bool get isPatriarch => flags & OdSpFlag.patriarch != 0;
  bool get isDeleted => flags & OdSpFlag.deleted != 0;
  bool get isBackground => flags & OdSpFlag.background != 0;
  bool get isFlipH => flags & OdSpFlag.flipH != 0;
  bool get isFlipV => flags & OdSpFlag.flipV != 0;
  bool get isConnector => flags & OdSpFlag.connector != 0;
  bool get isOle => flags & OdSpFlag.ole != 0;
  bool get hasAnchor => flags & OdSpFlag.haveAnchor != 0;

  /// The shape is hidden (`fHidden` of the group-shape booleans).
  bool get isHidden => props.flag(OdProp.groupBools, 0x02) ?? false;

  /// DrawingML preset geometry name, or null (freeform, WordArt, group).
  String? get presetGeometry => odShapeTypePreset(shapeType);

  /// Every shape below this one, depth first (not including this one).
  Iterable<OdShape> get descendants sync* {
    for (final c in children) {
      yield c;
      yield* c.descendants;
    }
  }
}

/// One drawing (`OfficeArtDgContainer`): the root group, the background shape
/// and counters.
class OdDrawing {
  const OdDrawing({
    required this.drawingId,
    required this.root,
    required this.shapeCount,
    this.background,
  });

  /// `recInstance` of the `OfficeArtFDG`.
  final int drawingId;

  /// The patriarch group; its [OdShape.children] are the slide's shapes.
  final OdShape root;

  /// The shape that carries the slide background (fBackground), if any.
  final OdShape? background;

  /// Number of shapes found (groups included).
  final int shapeCount;
}

/// Parses `OfficeArtDgContainer`s into [OdDrawing]s.
///
/// ```dart
/// final drawing = OdDrawingParser(limits: OdLimits.from(limits)).parse(dg);
/// ```
///
/// Guards: more than [OdLimits.maxShapes] shapes is a [ResourceLimitError]
/// (`maxSlideShapes`), groups nested deeper than [OdLimits.maxNesting] one
/// (`maxGroupNesting`). A malformed shape container is skipped.
class OdDrawingParser {
  OdDrawingParser({this.limits = const OdLimits()});

  final OdLimits limits;

  int _count = 0;

  /// [dg] is the `OfficeArtDgContainer` record (type 0xF002).
  OdDrawing parse(OdRecord dg) {
    _count = 0;
    var id = 0;
    OdShape? root;
    OdShape? background;
    for (final c in dg.children) {
      switch (c.type) {
        case OdType.dg:
          id = c.inst;
        case OdType.spgrContainer:
          root ??= _group(c, 0);
        case OdType.spContainer:
          final s = parseShape(c);
          if (s != null && s.isBackground) background ??= s;
      }
    }
    return OdDrawing(
      drawingId: id,
      root:
          root ??
          OdShape(spid: 0, shapeType: 0, flags: 0, props: OdProperties()),
      shapeCount: _count,
      background: background,
    );
  }

  /// An `OfficeArtSpgrContainer`: the first shape is the group itself, the
  /// rest are its members.
  OdShape _group(OdRecord spgr, int depth) {
    if (depth > limits.maxNesting) throw limits.nesting(depth);
    OdShape? self;
    final members = <OdShape>[];
    for (final c in spgr.children) {
      if (c.type == OdType.spContainer) {
        final s = parseShape(c);
        if (s == null) continue;
        if (self == null && s.isGroup) {
          self = s;
        } else {
          members.add(s);
        }
      } else if (c.type == OdType.spgrContainer) {
        members.add(_group(c, depth + 1));
      }
    }
    self ??= OdShape(
      spid: 0,
      shapeType: 0,
      flags: OdSpFlag.group,
      props: OdProperties(),
    );
    return OdShape(
      spid: self.spid,
      shapeType: self.shapeType,
      flags: self.flags | OdSpFlag.group,
      props: self.props,
      childAnchor: self.childAnchor,
      clientAnchor: self.clientAnchor,
      groupRect: self.groupRect,
      clientData: self.clientData,
      clientTextbox: self.clientTextbox,
      children: members,
    );
  }

  void _countShape() {
    if (++_count > limits.maxShapes) throw limits.shapes(_count);
  }

  /// One `OfficeArtSpContainer`, or null when it has no `OfficeArtFSP`.
  OdShape? parseShape(OdRecord sp) {
    int? spid;
    var type = 0;
    var flags = 0;
    final props = OdProperties();
    OdRect? child;
    Uint8List? client;
    OdRect? groupRect;
    OdRecord? cdata;
    OdRecord? ctext;
    for (final c in sp.children) {
      switch (c.type) {
        case OdType.sp:
          if (c.length >= 8) {
            final d = LeCursor(c.data);
            spid = d.u32();
            flags = d.u32();
            type = c.inst;
          }
        case OdType.opt:
        case OdType.secondaryOpt:
        case OdType.tertiaryOpt:
          props.addFrom(c);
        case OdType.childAnchor:
          child = OdRect.fromLtrb32(c.data);
        case OdType.clientAnchor:
          client = c.data;
        case OdType.spgr:
          groupRect = OdRect.fromLtrb32(c.data);
        case OdType.clientData:
          cdata = c;
        case OdType.clientTextbox:
          ctext = c;
      }
    }
    if (spid == null) return null;
    _countShape();
    return OdShape(
      spid: spid,
      shapeType: type,
      flags: flags,
      props: props,
      childAnchor: child,
      clientAnchor: client,
      groupRect: groupRect,
      clientData: cdata,
      clientTextbox: ctext,
    );
  }
}
