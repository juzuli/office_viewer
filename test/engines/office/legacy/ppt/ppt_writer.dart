import 'dart:convert';
import 'dart:typed_data';

import '../../helpers/cfb_writer.dart';

// A small PowerPoint 97-2003 writer for tests, built from [MS-PPT] and
// [MS-ODRAW]. It writes just what the reader reads: persist directories and
// edit chains, document container, slides, masters, OfficeArt shapes, text
// atoms, hyperlinks and BLIPs. Not a general PPT producer.

// ---- byte helpers ---------------------------------------------------------

Uint8List u16(int v) => Uint8List.fromList([v & 0xFF, (v >> 8) & 0xFF]);
Uint8List u32(int v) => Uint8List.fromList([
  v & 0xFF,
  (v >> 8) & 0xFF,
  (v >> 16) & 0xFF,
  (v >> 24) & 0xFF,
]);
Uint8List i16(int v) => u16(v & 0xFFFF);
Uint8List i32(int v) => u32(v & 0xFFFFFFFF);

Uint8List cat(Iterable<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.takeBytes();
}

Uint8List utf16(String s) {
  final out = Uint8List(s.length * 2);
  for (var i = 0; i < s.length; i++) {
    out[i * 2] = s.codeUnitAt(i) & 0xFF;
    out[i * 2 + 1] = s.codeUnitAt(i) >> 8;
  }
  return out;
}

/// A record: 8-byte header + [body].
Uint8List rec(int ver, int inst, int type, List<int> body) =>
    cat([u16(ver | (inst << 4)), u16(type), u32(body.length), body]);

/// A container record (version 0xF).
Uint8List cont(int type, List<List<int>> kids, {int inst = 0}) =>
    rec(0xF, inst, type, cat(kids));

// ---- OfficeArt ------------------------------------------------------------

/// OfficeArt property table entry.
class Prop {
  const Prop(this.id, this.value, {this.blip = false, this.complex});

  final int id;
  final int value;
  final bool blip;
  final Uint8List? complex;
}

/// An `OfficeArtFOPT` record.
Uint8List fopt(List<Prop> props, {int type = 0xF00B}) {
  final table = <int>[];
  final extra = <int>[];
  for (final p in props) {
    var opid = p.id & 0x3FFF;
    if (p.blip) opid |= 0x4000;
    if (p.complex != null) opid |= 0x8000;
    table
      ..addAll(u16(opid))
      ..addAll(u32(p.complex?.length ?? p.value));
    if (p.complex != null) extra.addAll(p.complex!);
  }
  return rec(3, props.length, type, [...table, ...extra]);
}

Uint8List fsp(int shapeType, int spid, int flags) =>
    rec(2, shapeType, 0xF00A, [...u32(spid), ...u32(flags)]);

/// `OfficeArtColorRef` for RGB.
int rgb(int r, int g, int b) => r | (g << 8) | (b << 16);

/// `OfficeArtColorRef` for a scheme colour index.
int schemeColor(int i) => i | (0x08 << 24);

/// A 16.16 fixed value.
int fixed(double v) => (v * 65536).round() & 0xFFFFFFFF;

const int spGroup = 0x1, spChild = 0x2, spPatriarch = 0x4, spDeleted = 0x8;
const int spFlipH = 0x40, spFlipV = 0x80, spHaveAnchor = 0x200;
const int spBackground = 0x400, spHaveSpt = 0x800;

/// Text for a shape: [style] is an optional pre-built `StyleTextPropAtom` body.
class TextSpec {
  const TextSpec(
    this.text, {
    this.textType = 4,
    this.unicode = false,
    this.style,
    this.ruler,
    this.links = const [],
  });

  final String text;
  final int textType;
  final bool unicode;
  final Uint8List? style;
  final Uint8List? ruler;

  /// (start, end, exHyperlinkId)
  final List<(int, int, int)> links;

  List<Uint8List> records() => [
    rec(0, 0, 0x0F9F, u32(textType)),
    unicode
        ? rec(0, 0, 0x0FA0, utf16(text))
        : rec(0, 0, 0x0FA8, latin1.encode(text)),
    if (style != null) rec(0, 0, 0x0FA1, style!),
    if (ruler != null) rec(0, 0, 0x0FA6, ruler!),
    for (final (s, e, id) in links) ...[
      interactiveInfo(id),
      rec(0, 0, 0x0FDF, [...u32(s), ...u32(e)]),
    ],
  ];
}

/// An `InteractiveInfo` container linking to ExHyperlink [id] (action 4).
Uint8List interactiveInfo(int id) => cont(0x0FF2, [
  rec(0, 0, 0x0FF3, [
    ...u32(0), // soundIdRef
    ...u32(id), // exHyperlinkIdRef
    4, // action: hyperlink
    0, 0, 0, 8, 0, 0, 0,
  ]),
]);

/// One shape of a slide, master or group.
class ShapeSpec {
  ShapeSpec({
    this.type = 1,
    this.anchor,
    this.childAnchor,
    this.props = const [],
    this.flags = 0,
    this.text,
    this.placeholderId,
    this.outlineIndex,
    this.link,
    this.children = const [],
    this.groupSpace,
    this.spid,
  });

  /// A text box (MSOSPT 202) at [anchor] (left, top, right, bottom).
  factory ShapeSpec.textBox(
    (int, int, int, int) anchor,
    TextSpec text, {
    List<Prop> props = const [],
  }) => ShapeSpec(type: 202, anchor: anchor, text: text, props: props);

  /// A picture frame showing BLIP [pib].
  factory ShapeSpec.picture((int, int, int, int) anchor, int pib) => ShapeSpec(
    type: 75,
    anchor: anchor,
    props: [Prop(0x0104, pib, blip: true)],
  );

  final int type;
  final int flags;
  final int? spid;

  /// PPT client anchor: (left, top, right, bottom) in master units.
  final (int, int, int, int)? anchor;

  /// Child anchor inside a group (left, top, right, bottom).
  final (int, int, int, int)? childAnchor;
  final List<Prop> props;
  final TextSpec? text;
  final int? placeholderId;
  final int? outlineIndex;
  final int? link;
  final List<ShapeSpec> children;

  /// A group's child coordinate space (left, top, right, bottom).
  final (int, int, int, int)? groupSpace;

  bool get isGroup => children.isNotEmpty || groupSpace != null;
}

int _spidCounter = 1000;

Uint8List _spContainer(ShapeSpec s, {bool inGroup = false}) {
  final id = s.spid ?? ++_spidCounter;
  final kids = <Uint8List>[];
  var flags = s.flags | spHaveSpt;
  if (s.isGroup) flags |= spGroup;
  if (inGroup) flags |= spChild;
  if (s.anchor != null || s.childAnchor != null) flags |= spHaveAnchor;
  kids.add(fsp(s.isGroup ? 0 : s.type, id, flags));
  if (s.isGroup) {
    final g = s.groupSpace ?? (0, 0, 0, 0);
    kids.add(
      rec(1, 0, 0xF009, [
        ...i32(g.$1),
        ...i32(g.$2),
        ...i32(g.$3),
        ...i32(g.$4),
      ]),
    );
  }
  if (s.props.isNotEmpty) kids.add(fopt(s.props));
  final ca = s.childAnchor;
  if (ca != null) {
    kids.add(
      rec(0, 0, 0xF00F, [
        ...i32(ca.$1),
        ...i32(ca.$2),
        ...i32(ca.$3),
        ...i32(ca.$4),
      ]),
    );
  }
  final a = s.anchor;
  if (a != null) {
    // SmallRectStruct: top, left, right, bottom (i16).
    kids.add(
      rec(0, 0, 0xF010, [
        ...i16(a.$2),
        ...i16(a.$1),
        ...i16(a.$3),
        ...i16(a.$4),
      ]),
    );
  }
  final cd = <Uint8List>[
    if (s.placeholderId != null)
      rec(0, 0, 0x0BC3, [...u32(0), s.placeholderId!, 0, 0, 0]),
    if (s.outlineIndex != null) rec(0, 0, 0x0F9E, u32(s.outlineIndex!)),
    if (s.link != null) interactiveInfo(s.link!),
  ];
  if (cd.isNotEmpty) kids.add(cont(0xF011, cd));
  if (s.text != null) kids.add(cont(0xF00D, s.text!.records()));
  return cont(0xF004, kids);
}

Uint8List _spgr(ShapeSpec group, {bool inGroup = false}) => cont(0xF003, [
  _spContainer(group, inGroup: inGroup),
  for (final c in group.children)
    c.isGroup ? _spgr(c, inGroup: true) : _spContainer(c, inGroup: true),
]);

/// A `PPDrawing` with the shapes [shapes]; [background] adds the slide
/// background shape.
Uint8List ppDrawing(List<ShapeSpec> shapes, {List<Prop>? background}) {
  final root = ShapeSpec(
    flags: spPatriarch,
    groupSpace: (0, 0, 0, 0),
    children: shapes,
  );
  final kids = <Uint8List>[
    rec(0, 1, 0xF008, [...u32(shapes.length + 1), ...u32(2000)]),
    _spgr(root),
    if (background != null)
      cont(0xF004, [fsp(1, 2999, spBackground | spHaveSpt), fopt(background)]),
  ];
  return cont(0x040C, [cont(0xF002, kids)]);
}

// ---- text styles ----------------------------------------------------------

/// A colour as `ColorIndexStruct`.
Uint8List colorIdx({int? scheme, (int, int, int)? rgbValue}) => scheme != null
    ? Uint8List.fromList([0, 0, 0, scheme])
    : Uint8List.fromList([rgbValue!.$1, rgbValue.$2, rgbValue.$3, 0xFE]);

/// `TextCFException`.
Uint8List cf({
  bool? bold,
  bool? italic,
  bool? underline,
  int? fontRef,
  int? size,
  Uint8List? color,
}) {
  var masks = 0;
  var flags = 0;
  if (bold != null) {
    masks |= 0x1;
    if (bold) flags |= 0x1;
  }
  if (italic != null) {
    masks |= 0x2;
    if (italic) flags |= 0x2;
  }
  if (underline != null) {
    masks |= 0x4;
    if (underline) flags |= 0x4;
  }
  if (fontRef != null) masks |= 0x10000;
  if (size != null) masks |= 0x20000;
  if (color != null) masks |= 0x40000;
  return cat([
    u32(masks),
    if (masks & 0x3EB7 != 0) u16(flags),
    if (fontRef != null) u16(fontRef),
    if (size != null) u16(size),
    if (color != null) color,
  ]);
}

/// `TextPFException`.
Uint8List pf({
  bool? bullet,
  int? bulletChar,
  int? bulletFont,
  int? align,
  int? lineSpacing,
  int? spaceBefore,
  int? spaceAfter,
  int? leftMargin,
  int? indent,
}) {
  var masks = 0;
  var flags = 0;
  if (bullet != null) {
    masks |= 0x1;
    if (bullet) flags |= 0x1;
  }
  if (bulletFont != null) masks |= 0x10;
  if (bulletChar != null) masks |= 0x80;
  if (leftMargin != null) masks |= 0x100;
  if (indent != null) masks |= 0x400;
  if (align != null) masks |= 0x800;
  if (lineSpacing != null) masks |= 0x1000;
  if (spaceBefore != null) masks |= 0x2000;
  if (spaceAfter != null) masks |= 0x4000;
  return cat([
    u32(masks),
    if (masks & 0xF != 0) u16(flags),
    if (bulletChar != null) u16(bulletChar),
    if (bulletFont != null) u16(bulletFont),
    if (align != null) u16(align),
    if (lineSpacing != null) i16(lineSpacing),
    if (spaceBefore != null) i16(spaceBefore),
    if (spaceAfter != null) i16(spaceAfter),
    if (leftMargin != null) i16(leftMargin),
    if (indent != null) i16(indent),
  ]);
}

/// `StyleTextPropAtom` body: paragraph runs (chars, indent level, pf) then
/// character runs (chars, cf).
Uint8List styleTextProp(
  List<(int, int, Uint8List)> paragraphs,
  List<(int, Uint8List)> characters,
) => cat([
  for (final (n, level, p) in paragraphs) ...[u32(n), u16(level), p],
  for (final (n, c) in characters) ...[u32(n), c],
]);

/// `TxMasterStyleAtom` for text type [type]: levels of (pf, cf).
Uint8List txMasterStyle(int type, List<(Uint8List, Uint8List)> levels) =>
    rec(0, type, 0x0FA3, [
      ...u16(levels.length),
      for (var i = 0; i < levels.length; i++) ...[
        if (type >= 5) ...u16(i),
        ...levels[i].$1,
        ...levels[i].$2,
      ],
    ]);

/// `ColorSchemeAtom` of eight colours.
Uint8List colorScheme(List<int> rgbs, {int inst = 1}) => rec(0, inst, 0x07F0, [
  for (final c in rgbs) ...[c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF, 0],
]);

// ---- document -------------------------------------------------------------

class SlideSpec {
  SlideSpec({
    this.shapes = const [],
    this.hidden = false,
    this.flags = 0x7,
    this.scheme,
    this.background,
    this.outline = const [],
    this.masterIndex = 0,
  });

  final List<ShapeSpec> shapes;
  final bool hidden;

  /// `SlideAtom.flags`: 1 master objects, 2 master scheme, 4 master background.
  final int flags;
  final List<int>? scheme;
  final List<Prop>? background;

  /// Texts stored in the SlideListWithText (outline text).
  final List<TextSpec> outline;
  final int masterIndex;
}

class MasterSpec {
  MasterSpec({
    this.shapes = const [],
    this.styles = const [],
    this.scheme,
    this.background,
  });

  final List<ShapeSpec> shapes;
  final List<Uint8List> styles;
  final List<int>? scheme;
  final List<Prop>? background;
}

/// A BLIP to store.
class BlipSpec {
  const BlipSpec(this.type, this.inst, this.body);

  final int type;
  final int inst;

  /// Everything after the record header.
  final Uint8List body;

  static BlipSpec png(List<int> data) => BlipSpec(
    0xF01E,
    0x6E0,
    Uint8List.fromList([...List.filled(16, 7), 0xFF, ...data]),
  );

  static BlipSpec jpeg(List<int> data) => BlipSpec(
    0xF01D,
    0x46A,
    Uint8List.fromList([...List.filled(16, 9), 0xFF, ...data]),
  );

  /// A DIB: BITMAPINFOHEADER (40) + pixel data, no file header.
  static BlipSpec dib(List<int> dibBytes) => BlipSpec(
    0xF01F,
    0x7A8,
    Uint8List.fromList([...List.filled(16, 5), 0xFF, ...dibBytes]),
  );

  /// An uncompressed EMF (placeholder format).
  static BlipSpec emf(List<int> data) => BlipSpec(
    0xF01A,
    0x3D4,
    Uint8List.fromList([
      ...List.filled(16, 3),
      ...u32(data.length),
      ...List.filled(24, 0),
      ...u32(data.length),
      0xFE,
      0xFE,
      ...data,
    ]),
  );

  Uint8List get record => rec(0, inst, type, body);
}

class HyperlinkSpec {
  const HyperlinkSpec(this.id, {this.target, this.location});

  final int id;
  final String? target;
  final String? location;
}

class PptDoc {
  PptDoc({
    this.slides = const [],
    this.master,
    this.fonts = const ['Arial', 'Times New Roman'],
    this.width = 5760,
    this.height = 4320,
    this.hyperlinks = const [],
    this.blips = const [],
    this.embedBlips = false,
  });

  final List<SlideSpec> slides;
  final MasterSpec? master;
  final List<String> fonts;
  final int width, height;
  final List<HyperlinkSpec> hyperlinks;
  final List<BlipSpec> blips;

  /// Embed BLIPs in their FBSE instead of the `Pictures` stream.
  final bool embedBlips;
}

const int masterSlideId = 0x80000000;

/// Builds a `.ppt` compound file.
///
/// [edits] > 1 appends that many edits: each later edit rewrites slide
/// [editedSlide] (same content) at a new offset and adds a new persist
/// directory, so reading must follow the chain newest-first.
Uint8List buildPpt(
  PptDoc doc, {
  int edits = 1,
  int editedSlide = 0,
  SlideSpec? editedSlideSpec,
  bool encryptedToken = false,
  bool encryptedUserEdit = false,
  bool omitCurrentUser = false,
  Uint8List? Function(Uint8List stream)? mutateStream,
}) {
  _spidCounter = 1000; // deterministic output
  final w = BytesBuilder();
  final persist = <int, int>{};
  final pictures = BytesBuilder();

  // BStore + pictures stream.
  final bses = <Uint8List>[];
  for (final b in doc.blips) {
    final blipRec = b.record;
    int fo = 0xFFFFFFFF;
    final List<int> embedded;
    if (doc.embedBlips) {
      embedded = blipRec;
    } else {
      fo = pictures.length;
      pictures.add(blipRec);
      embedded = const [];
    }
    bses.add(
      rec(2, 6, 0xF007, [
        6, 6, // btWin32, btMacOS
        ...List.filled(16, 1), // uid
        ...u16(0xFF), // tag
        ...u32(blipRec.length), // size
        ...u32(1), // cRef
        ...u32(fo), // foDelay
        0, 0, 0, 0, // unused, cbName, unused
        ...embedded,
      ]),
    );
  }
  final drawingGroup = cont(0x040B, [
    cont(0xF000, [
      rec(0, 0, 0xF006, List.filled(16, 0)),
      if (bses.isNotEmpty) cont(0xF001, bses, inst: bses.length),
    ]),
  ]);

  Uint8List slideRecord(SlideSpec s) {
    return cont(0x03EE, [
      rec(2, 0, 0x03EF, [
        ...u32(0x10), // geometry
        ...List.filled(8, 0), // placeholder types
        ...u32(masterSlideId + s.masterIndex),
        ...u32(0), // notes
        ...u16(s.flags),
        ...u16(0),
      ]),
      rec(0, 0, 0x0400, [
        ...u32(0),
        ...u32(0),
        0,
        0,
        ...u16(s.hidden ? 4 : 0),
        0,
        0,
        0,
        0,
      ]),
      ppDrawing(s.shapes, background: s.background),
      if (s.scheme != null) colorScheme(s.scheme!),
    ]);
  }

  Uint8List masterRecord(MasterSpec m) => cont(0x03F8, [
    rec(2, 0, 0x03EF, [
      ...u32(1),
      ...List.filled(8, 0),
      ...u32(0),
      ...u32(0),
      ...u16(0),
      ...u16(0),
    ]),
    colorScheme(
      m.scheme ??
          [
            0xFFFFFF,
            0x000000,
            0x808080,
            0x000000,
            0x99CCCC,
            0x333399,
            0x3333CC,
            0xB2B2B2,
          ],
      inst: 6,
    ),
    ...m.styles,
    ppDrawing(m.shapes, background: m.background),
  ]);

  // ---- document container (persist id 1) -----------------------------------

  final master = doc.master ?? MasterSpec();
  final fontRecs = [
    for (final f in doc.fonts)
      rec(0, 0, 0x0FB7, [...utf16(f.padRight(32, '\u0000')), 0, 0, 0, 0]),
  ];
  final slideAtoms = <Uint8List>[];
  for (var i = 0; i < doc.slides.length; i++) {
    slideAtoms.add(
      rec(0, 0, 0x03F3, [
        ...u32(3 + i),
        ...u32(4),
        ...u32(doc.slides[i].outline.length),
        ...u32(256 + i),
        ...u32(0),
      ]),
    );
    for (final t in doc.slides[i].outline) {
      slideAtoms.addAll(t.records());
    }
  }
  final exObj = cont(0x0409, [
    for (final h in doc.hyperlinks)
      cont(0x0FD7, [
        rec(0, 0, 0x0FD3, u32(h.id)),
        if (h.target != null) rec(0, 1, 0x0FBA, utf16(h.target!)),
        if (h.location != null) rec(0, 3, 0x0FBA, utf16(h.location!)),
      ]),
  ]);
  final document = cont(0x03E8, [
    rec(1, 0, 0x03E9, [
      ...u32(doc.width),
      ...u32(doc.height),
      ...u32(doc.height),
      ...u32(doc.width),
      ...u32(5),
      ...u32(10),
      ...u32(0),
      ...u32(0),
      ...u16(1),
      ...u16(0),
      0,
      0,
      0,
      0,
    ]),
    cont(0x03F2, [cont(0x07D5, fontRecs, inst: fontRecs.length)]),
    drawingGroup,
    cont(0x0FF0, [
      rec(0, 0, 0x03F3, [
        ...u32(2),
        ...u32(4),
        ...u32(0),
        ...u32(masterSlideId),
        ...u32(0),
      ]),
    ], inst: 1),
    cont(0x0FF0, slideAtoms, inst: 0),
    exObj,
    rec(0, 0, 0x03EA, const []),
  ]);
  persist[1] = w.length;
  w.add(document);
  persist[2] = w.length;
  w.add(masterRecord(master));
  for (var i = 0; i < doc.slides.length; i++) {
    persist[3 + i] = w.length;
    w.add(slideRecord(doc.slides[i]));
  }

  Uint8List persistDirectory(Map<int, int> entries) {
    // One entry per id (consecutive runs are legal but this is simplest).
    final ids = entries.keys.toList()..sort();
    final body = <int>[];
    for (final id in ids) {
      body
        ..addAll(u32((1 << 20) | id))
        ..addAll(u32(entries[id]!));
    }
    return rec(0, 0, 0x1772, body);
  }

  Uint8List userEdit({
    required int lastEdit,
    required int dirOffset,
    int encryptRef = 0,
    bool withEncryptField = false,
  }) => rec(0, 0, 0x0FF5, [
    ...u32(0), // lastSlideIdRef
    ...u16(0x0A9C), // version
    0,
    3,
    ...u32(lastEdit),
    ...u32(dirOffset),
    ...u32(1), // documentRef
    ...u32(3 + doc.slides.length), // maxPersistWritten
    ...u16(1),
    ...u16(0),
    if (withEncryptField) ...u32(encryptRef),
  ]);

  var lastEditOffset = 0;
  var currentEdit = 0;
  for (var e = 0; e < edits; e++) {
    final entries = <int, int>{};
    if (e == 0) {
      entries.addAll(persist);
    } else if (doc.slides.isNotEmpty) {
      final i = editedSlide;
      entries[3 + i] = w.length;
      w.add(slideRecord(editedSlideSpec ?? doc.slides[i]));
    }
    final dirOffset = w.length;
    w.add(persistDirectory(entries));
    currentEdit = w.length;
    w.add(
      userEdit(
        lastEdit: lastEditOffset,
        dirOffset: dirOffset,
        withEncryptField: encryptedUserEdit,
        encryptRef: encryptedUserEdit ? 9 : 0,
      ),
    );
    lastEditOffset = currentEdit;
  }

  var stream = w.takeBytes();
  if (mutateStream != null) stream = mutateStream(stream) ?? stream;

  final currentUser = rec(0, 0, 0x0FF6, [
    ...u32(0x14),
    ...u32(encryptedToken ? 0xF3D1C4DF : 0xE391C05F),
    ...u32(currentEdit),
    ...u16(0), // lenUserName
    ...u16(0x03F4),
    3,
    0,
    ...u16(0),
  ]);

  return buildCfbFile({
    'PowerPoint Document': stream,
    if (!omitCurrentUser) 'Current User': currentUser,
    if (pictures.length > 0) 'Pictures': pictures.takeBytes(),
  });
}
