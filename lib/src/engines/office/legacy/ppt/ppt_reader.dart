import 'dart:typed_data';
import 'dart:ui' show Color;

import '../../../../errors.dart';
import '../../container/cfb_reader.dart';
import '../../crypto/key_derivation.dart' show Rc4;
import '../../crypto/rc4_cryptoapi.dart';
import '../../limits.dart';
import '../../ooxml/drawing/shapes.dart';
import '../legacy_common.dart';
import '../odraw/odraw_blip.dart';
import '../odraw/odraw_properties.dart';
import '../odraw/odraw_records.dart';
import '../odraw/odraw_shape_types.dart';
import '../odraw/odraw_shapes.dart';
import 'ppt_model.dart';
import 'ppt_records.dart';
import 'ppt_text.dart';

/// Reads a legacy PowerPoint 97-2003 presentation ([MS-PPT], [MS-ODRAW]) into
/// a [PptPresentation]; `pptToIr` then maps it to the PPTX IR.
///
/// ```dart
/// final ppt = PptReader().readFile(bytes);
/// ```
///
/// The stream is read the way PowerPoint reads it: the `Current User` stream
/// names the newest `UserEditAtom`, whose chain of earlier edits supplies the
/// `PersistDirectoryAtom`s (newest wins) that map persist ids to stream
/// offsets; the `DocumentContainer` then lists the slides and masters. Notes
/// are skipped.
///
/// An encrypted file (RC4 CryptoAPI: a `CryptSession10Container`, each persist
/// object and each picture encrypted on its own) is decrypted with [password]
/// before it is read; without one it is [PasswordRequiredError], with a wrong
/// one [IncorrectPasswordError].
///
/// Errors are typed: PowerPoint 95 is [UnsupportedFormatError], a damaged file is
/// [CorruptDocumentError] and breaches of [ResourceLimits]
/// (`maxSlideShapes`, `maxGroupNesting`, `maxCfbEntries`) are
/// [ResourceLimitError].
class PptReader {
  PptReader({
    this.limits = ResourceLimits.defaults,
    this.includeHidden = false,
    this.password,
  });

  final ResourceLimits limits;

  /// The password for an encrypted presentation. Not stored beyond the read.
  final String? password;

  /// Keep slides marked hidden (flagged [PptSlide.hidden]). By default
  /// [PptPresentation.slides] still lists them; `pptToIr` leaves them out
  /// unless asked, like the PPTX parser does.
  final bool includeHidden;

  /// Most slides read from one file.
  static const int maxSlides = 5000;

  /// Cap on the shapes of all slides together (a slide may be referenced more
  /// than once), as a multiple of `maxSlideShapes`.
  static const int totalShapeFactor = 100;

  /// Most `UserEditAtom`s followed.
  static const int maxEdits = 4096;

  PptPresentation readFile(Uint8List fileBytes) {
    final cfb = CfbReader.parse(fileBytes, limits: limits);
    return readCfb(cfb);
  }

  PptPresentation readCfb(CfbReader cfb) {
    final cap = limits.maxUncompressedBytes;
    final docEntry = cfb.find('PowerPoint Document');
    if (docEntry == null || !docEntry.isStream) {
      throw const CorruptDocumentError('The file has no PowerPoint document.');
    }
    final cuEntry = cfb.find('Current User');
    if (cuEntry == null || !cuEntry.isStream) {
      // PowerPoint 4.0/95 files have no `Current User` stream.
      throw const UnsupportedFormatError('PowerPoint 95 is not supported');
    }
    final doc = cfb.read(docEntry, maxBytes: cap);
    final currentUser = cfb.read(cuEntry, maxBytes: 1 << 20);
    final picEntry = cfb.find('Pictures');
    final pictures = picEntry != null && picEntry.isStream
        ? cfb.read(picEntry, maxBytes: cap)
        : null;
    return readStreams(
      document: doc,
      currentUser: currentUser,
      pictures: pictures,
    );
  }

  /// Reads from the three streams directly.
  PptPresentation readStreams({
    required Uint8List document,
    required Uint8List currentUser,
    Uint8List? pictures,
  }) {
    try {
      return _Session(this, document, currentUser, pictures).read();
    } on RangeError catch (e, st) {
      throw CorruptDocumentError(
        'Malformed PowerPoint document.',
        cause: e,
        stackTrace: st,
      );
    }
  }
}

/// A SlideListWithText entry: a SlidePersistAtom and the text after it.
class _SlideRef {
  _SlideRef(this.persistId, this.slideId);

  final int persistId;
  final int slideId;
  final List<OdRecord> records = [];
}

class _MasterRaw {
  _MasterRaw(this.rawStyles);

  final Map<int, List<PptLevelStyle>> rawStyles;
}

class _Session {
  _Session(this.reader, this.doc, this.currentUser, this.pictures);

  final PptReader reader;

  /// The `PowerPoint Document` stream; replaced by a decrypted copy when the
  /// file is encrypted.
  Uint8List doc;
  final Uint8List currentUser;

  /// The `Pictures` stream; also replaced by a decrypted copy.
  Uint8List? pictures;

  bool _encrypted = false;
  bool _decrypted = false;
  int _cryptSessionRef = 0;

  ResourceLimits get limits => reader.limits;

  final Map<int, int> _persist = {};
  final List<String> _warnings = [];
  final Map<int, String> _hyperlinks = {};
  List<String> _fonts = [];
  OdBlipStore _blips = OdBlipStore.empty;
  int _shapeBudget = 0;
  late final OdDrawingParser _drawings = OdDrawingParser(
    limits: OdLimits.from(limits),
  );

  PptPresentation read() {
    final currentEdit = _readCurrentUser();
    final documentRef = _readEditChain(currentEdit);
    if (_encrypted || _cryptSessionRef != 0) _decrypt();
    final docRec = _recordAtPersist(documentRef);
    if (docRec == null ||
        docRec.type != PptType.document ||
        !docRec.isContainer) {
      throw const CorruptDocumentError(
        'The document container is missing from the PowerPoint file.',
      );
    }
    final docChildren = docRec.children;
    _shapeBudget = limits.maxSlideShapes * PptReader.totalShapeFactor;

    // DocumentAtom: slide size in master units.
    var width = 720.0, height = 540.0;
    final atom = docChildren
        .where((r) => r.type == PptType.documentAtom)
        .firstOrNull;
    if (atom != null && atom.length >= 8) {
      final c = LeCursor(atom.data);
      final w = c.i32(), h = c.i32();
      if (w > 0 && h > 0) {
        width = w / 8;
        height = h / 8;
      }
    }

    _fonts = _readFonts(docChildren);
    _readHyperlinks(docChildren);
    _readBlipStore(docChildren);

    // Slides and masters from the SlideListWithText containers.
    final slideRefs = <_SlideRef>[];
    final masterRefs = <_SlideRef>[];
    for (final r in docChildren) {
      if (r.type != PptType.slideListWithText || !r.isContainer) continue;
      if (r.inst == 2) continue; // notes
      final target = r.inst == 1 ? masterRefs : slideRefs;
      _SlideRef? cur;
      for (final c in r.children) {
        if (c.type == PptType.slidePersistAtom && c.length >= 16) {
          final d = LeCursor(c.data);
          final persistId = d.u32();
          d.skip(8); // flags, numberTexts
          final slideId = d.u32();
          cur = _SlideRef(persistId, slideId);
          target.add(cur);
        } else {
          cur?.records.add(c);
        }
      }
    }
    if (slideRefs.length > PptReader.maxSlides) {
      throw limitBreach(
        'maxSlides',
        slideRefs.length,
        PptReader.maxSlides,
        'The presentation',
      );
    }

    final masters = <PptMaster>[];
    final masterRaw = <int, _MasterRaw>{};
    for (final ref in masterRefs) {
      final rec = _recordAtPersist(ref.persistId);
      if (rec == null || !rec.isContainer) {
        _warnings.add('Master ${ref.slideId} is missing.');
        continue;
      }
      final m = _readMaster(rec, ref, masterRaw);
      if (m != null) masters.add(m);
    }

    final slides = <PptSlide>[];
    for (var i = 0; i < slideRefs.length; i++) {
      final ref = slideRefs[i];
      final rec = _recordAtPersist(ref.persistId);
      if (rec == null || rec.type != PptType.slide || !rec.isContainer) {
        _warnings.add('Slide ${i + 1} is missing.');
        continue;
      }
      slides.add(_readSlide(rec, ref, i, masters, masterRaw));
    }

    return PptPresentation(
      slideWidthPt: width,
      slideHeightPt: height,
      slides: slides,
      masters: masters,
      fonts: _fonts,
      blips: _blips,
      hyperlinks: _hyperlinks,
      warnings: _warnings,
    );
  }

  // ---- persist chain ------------------------------------------------------

  int _readCurrentUser() {
    final rec = OdRecords.at(currentUser, 0, currentUser.length);
    if (rec == null || rec.type != PptType.currentUserAtom || rec.length < 12) {
      throw const CorruptDocumentError('Invalid Current User stream.');
    }
    final c = LeCursor(rec.data);
    c.u32(); // size
    final token = c.u32();
    if (token == 0xF3D1C4DF) _encrypted = true;
    if (token != 0xE391C05F && token != 0xF3D1C4DF) {
      throw const CorruptDocumentError('Invalid Current User stream.');
    }
    return c.u32();
  }

  /// Walks the `UserEditAtom` chain, merging the persist directories (newest
  /// wins). Returns the newest edit's `documentRef`.
  int _readEditChain(int newest) {
    final seen = <int>{};
    var offset = newest;
    int? documentRef;
    var edits = 0;
    while (true) {
      if (!seen.add(offset)) {
        throw const CorruptDocumentError(
          'The PowerPoint edit chain loops back on itself.',
        );
      }
      if (++edits > PptReader.maxEdits) {
        throw const CorruptDocumentError('Too many PowerPoint edits.');
      }
      final ue = OdRecords.at(doc, offset, doc.length);
      if (ue == null || ue.type != PptType.userEditAtom || ue.length < 28) {
        throw const CorruptDocumentError('Invalid UserEditAtom.');
      }
      final c = LeCursor(ue.data);
      c.u32(); // lastSlideIdRef
      c.skip(4); // version
      final lastEdit = c.u32();
      final dirOffset = c.u32();
      final docRef = c.u32();
      c.u32(); // maxPersistWritten
      c.skip(4); // lastViewType, unused
      if (ue.length >= 32 && c.remaining >= 4) {
        // encryptSessionPersistIdRef: the newest edit that names one wins.
        final ref = c.u32();
        if (ref != 0 && _cryptSessionRef == 0) _cryptSessionRef = ref;
      }
      documentRef ??= docRef;
      _mergePersistDirectory(dirOffset);
      if (lastEdit == 0) break;
      offset = lastEdit;
    }
    return documentRef;
  }

  void _mergePersistDirectory(int offset) {
    final rec = OdRecords.at(doc, offset, doc.length);
    if (rec == null || rec.type != PptType.persistDirectoryAtom) {
      throw const CorruptDocumentError('Invalid PersistDirectoryAtom.');
    }
    final c = LeCursor(rec.data);
    while (c.remaining >= 4) {
      final head = c.u32();
      final firstId = head & 0xFFFFF;
      final count = head >> 20;
      for (var i = 0; i < count; i++) {
        if (c.remaining < 4) break;
        final off = c.u32();
        // The newest directory is read first: it wins.
        _persist.putIfAbsent(firstId + i, () => off);
      }
    }
  }

  OdRecord? _recordAtPersist(int id) {
    final off = _persist[id];
    if (off == null) return null;
    final rec = OdRecords.at(doc, off, doc.length);
    if (rec != null &&
        rec.type == PptType.cryptSession10Container &&
        !_decrypted) {
      // A session record in a file that was not flagged as encrypted.
      throw const PasswordRequiredError();
    }
    return rec;
  }

  // ---- encryption ---------------------------------------------------------

  /// Decrypts [doc] and [pictures] ([MS-PPT] 2.3.? / [MS-OFFCRYPTO] 2.3.5):
  /// the `CryptSession10Container` holds the RC4 CryptoAPI header; every
  /// persist object (except that container; the `UserEditAtom` and
  /// `PersistDirectoryAtom` records are not persist objects) is encrypted on its
  /// own, header and body, with the key of block = its persist id; each
  /// record of the `Pictures` stream the same way with block 0.
  void _decrypt() {
    final password = reader.password;
    if (password == null) throw const PasswordRequiredError();
    final ref = _cryptSessionRef;
    final off = ref == 0 ? null : _persist[ref];
    final session = off == null ? null : OdRecords.at(doc, off, doc.length);
    if (session == null || session.type != PptType.cryptSession10Container) {
      throw const CorruptDocumentError(
        'The encrypted PowerPoint file has no encryption header.',
      );
    }
    final info = LegacyEncryptionInfo.parse(session.data);
    final cipher = LegacyCipher(info, password);
    if (!cipher.verify()) throw const IncorrectPasswordError();

    final plain = Uint8List.fromList(doc);
    final done = <int>{};
    for (final e in _persist.entries) {
      if (e.key == ref || !done.add(e.value)) continue;
      _decryptRecord(plain, e.value, cipher.streamForBlock(e.key));
    }
    doc = plain;
    _decrypted = true;

    final pics = pictures;
    if (pics != null) {
      final p = Uint8List.fromList(pics);
      var pos = 0;
      while (pos + 8 <= p.length) {
        final next = _decryptRecord(p, pos, cipher.streamForBlock(0));
        if (next <= pos) break;
        pos = next;
      }
      pictures = p;
    }
  }

  /// Decrypts the record at [at] in [buf] (header and body, one RC4 stream)
  /// and returns the offset just past it.
  static int _decryptRecord(Uint8List buf, int at, Rc4 rc4) {
    if (at < 0 || at + 8 > buf.length) return at;
    rc4.xor(buf, at, 8);
    final len =
        buf[at + 4] |
        (buf[at + 5] << 8) |
        (buf[at + 6] << 16) |
        (buf[at + 7] << 24);
    final room = buf.length - (at + 8);
    final n = len < 0 || len > room ? room : len;
    rc4.xor(buf, at + 8, n);
    return at + 8 + n;
  }

  // ---- document level -----------------------------------------------------

  List<String> _readFonts(List<OdRecord> docChildren) {
    final env = docChildren
        .where((r) => r.type == PptType.environment)
        .firstOrNull;
    final coll = env?.child(PptType.fontCollection);
    final out = <String>[];
    if (coll == null) return out;
    for (final f in coll.children) {
      if (f.type != PptType.fontEntityAtom) continue;
      final d = f.data;
      final n = d.length < 64 ? d.length ~/ 2 : 32;
      var name = decodeUtf16Le(d, 0, n);
      final nul = name.indexOf('\u0000');
      if (nul >= 0) name = name.substring(0, nul);
      out.add(name);
    }
    return out;
  }

  void _readHyperlinks(List<OdRecord> docChildren) {
    for (final list in docChildren.where(
      (r) => r.type == PptType.exObjList && r.isContainer,
    )) {
      for (final h in list.children) {
        if (h.type != PptType.exHyperlink || !h.isContainer) continue;
        int? id;
        String? target, location;
        for (final c in h.children) {
          if (c.type == PptType.exHyperlinkAtom && c.length >= 4) {
            id = LeCursor(c.data).u32();
          } else if (c.type == PptType.cString) {
            final s = _cString(c);
            if (c.inst == 1) target = s;
            if (c.inst == 3) location = s;
          }
        }
        if (id == null) continue;
        final link = (target != null && target.isNotEmpty)
            ? target
            : (location != null && location.isNotEmpty ? '#$location' : null);
        if (link != null) _hyperlinks[id] = link;
      }
    }
  }

  String _cString(OdRecord r) {
    var s = decodeUtf16Le(r.data, 0, r.length ~/ 2);
    final nul = s.indexOf('\u0000');
    if (nul >= 0) s = s.substring(0, nul);
    return s;
  }

  void _readBlipStore(List<OdRecord> docChildren) {
    final dgg = docChildren
        .where((r) => r.type == PptType.ppDrawingGroup)
        .firstOrNull;
    if (dgg == null) return;
    final dggc = dgg.child(OdType.dggContainer);
    final store = dggc?.child(OdType.bstoreContainer);
    if (store == null) return;
    _blips = OdBlipStore.read(store, pictures);
  }

  // ---- slides and masters -------------------------------------------------

  static const List<Color> _defaultScheme = [
    Color(0xFFFFFFFF),
    Color(0xFF000000),
    Color(0xFF808080),
    Color(0xFF000000),
    Color(0xFF99CCCC),
    Color(0xFF333399),
    Color(0xFF3333CC),
    Color(0xFFB2B2B2),
  ];

  List<Color>? _scheme(List<OdRecord> children) {
    for (final r in children) {
      if (r.type == PptType.colorSchemeAtom && r.length >= 32) {
        final d = r.data;
        return [
          for (var i = 0; i < 8; i++)
            Color.fromARGB(0xFF, d[i * 4], d[i * 4 + 1], d[i * 4 + 2]),
        ];
      }
    }
    return null;
  }

  PptMaster? _readMaster(
    OdRecord rec,
    _SlideRef ref,
    Map<int, _MasterRaw> raws,
  ) {
    final children = rec.children;
    final scheme = _scheme(children) ?? _defaultScheme;
    final raw = <int, List<PptLevelStyle>>{};
    for (final c in children) {
      if (c.type == PptType.txMasterStyleAtom) {
        raw.putIfAbsent(c.inst, () => parseTxMasterStyle(c));
      }
    }
    raws[ref.slideId] = _MasterRaw(raw);
    final ctx = _Ctx(
      scheme: scheme,
      fonts: _fonts,
      hyperlinks: _hyperlinks,
      styles: raw,
      outline: const [],
    );
    final dg = children
        .where((r) => r.type == PptType.ppDrawing)
        .firstOrNull
        ?.child(OdType.dgContainer);
    var shapes = <PptShape>[];
    Color? bg;
    if (dg != null) {
      final drawing = _drawings.parse(dg);
      _spend(drawing.shapeCount);
      shapes = _convertAll(drawing.root.children, ctx, false);
      bg = _backgroundColor(drawing, ctx);
    }
    final resolved = <int, List<PptMasterTextStyle>>{
      for (final e in raw.entries)
        e.key: [
          for (final l in e.value)
            PptMasterTextStyle(
              run: ctx.runStyle(l.cf),
              para: ctx.paraStyle(l.pf, null),
            ),
        ],
    };
    return PptMaster(
      slideId: ref.slideId,
      persistId: ref.persistId,
      scheme: scheme,
      shapes: shapes,
      textStyles: resolved,
      background: bg ?? scheme[0],
    );
  }

  PptSlide _readSlide(
    OdRecord rec,
    _SlideRef ref,
    int index,
    List<PptMaster> masters,
    Map<int, _MasterRaw> masterRaws,
  ) {
    final children = rec.children;
    var masterId = 0;
    var flags = 0x7;
    final atom = children.where((r) => r.type == PptType.slideAtom).firstOrNull;
    if (atom != null && atom.length >= 22) {
      final c = LeCursor(atom.data);
      c.skip(12);
      masterId = c.u32();
      c.skip(4);
      flags = c.u16();
    }
    var hidden = false;
    final info = children
        .where((r) => r.type == PptType.slideShowSlideInfoAtom)
        .firstOrNull;
    if (info != null && info.length >= 12) {
      final c = LeCursor(info.data);
      c.skip(10);
      hidden = c.u16() & 0x4 != 0;
    }

    PptMaster? master;
    for (final m in masters) {
      if (m.slideId == masterId) master = m;
    }
    master ??= masters.isEmpty ? null : masters.first;
    // The slide follows its master's scheme when the flag says so.
    final scheme = flags & 0x2 != 0 && master != null
        ? master.scheme
        : (_scheme(children) ?? master?.scheme ?? _defaultScheme);
    final raws = masterRaws[master?.slideId];
    final outline = readTextRuns(ref.records);
    final ctx = _Ctx(
      scheme: scheme,
      fonts: _fonts,
      hyperlinks: _hyperlinks,
      styles: raws?.rawStyles ?? const {},
      outline: outline,
    );

    var shapes = <PptShape>[];
    Color? bg;
    final dg = children
        .where((r) => r.type == PptType.ppDrawing)
        .firstOrNull
        ?.child(OdType.dgContainer);
    if (dg != null) {
      final drawing = _drawings.parse(dg);
      _spend(drawing.shapeCount);
      shapes = _convertAll(drawing.root.children, ctx, false);
      bg = _backgroundColor(drawing, ctx);
    }
    return PptSlide(
      index: index,
      persistId: ref.persistId,
      slideId: ref.slideId,
      masterSlideId: masterId,
      scheme: scheme,
      shapes: shapes,
      hidden: hidden,
      showMasterObjects: flags & 0x1 != 0,
      // `fMasterBackground`: the master's background shows instead.
      background: flags & 0x4 != 0 ? null : bg,
    );
  }

  void _spend(int shapes) {
    _shapeBudget -= shapes;
    if (_shapeBudget < 0) {
      throw limitBreach(
        'maxSlideShapes',
        limits.maxSlideShapes * PptReader.totalShapeFactor - _shapeBudget,
        limits.maxSlideShapes * PptReader.totalShapeFactor,
        'The presentation',
      );
    }
  }

  Color? _backgroundColor(OdDrawing drawing, _Ctx ctx) {
    final bg = drawing.background;
    if (bg == null) return null;
    final fill = ctx.fillOf(bg.props, defaultFilled: true);
    return switch (fill) {
      SolidShapeFill(:final color) => color.withValues(alpha: 1),
      GradientShapeFill(:final stops) when stops.isNotEmpty =>
        stops.first.color,
      _ => null,
    };
  }

  // ---- shapes -------------------------------------------------------------

  List<PptShape> _convertAll(List<OdShape> shapes, _Ctx ctx, bool inGroup) {
    final out = <PptShape>[];
    for (final s in shapes) {
      final c = _convert(s, ctx, inGroup);
      if (c != null) out.add(c);
    }
    return out;
  }

  PptShape? _convert(OdShape s, _Ctx ctx, bool inGroup) {
    if (s.isDeleted) return null;
    final rect = _anchorOf(s, inGroup);
    final props = s.props;
    final x = (rect?.left ?? 0) / 8.0;
    final y = (rect?.top ?? 0) / 8.0;
    final w = (rect?.width ?? 0) / 8.0;
    final h = (rect?.height ?? 0) / 8.0;
    final rotation = props.rotationDeg;

    if (s.isGroup) {
      final space = s.groupRect;
      return PptShape(
        spid: s.spid,
        shapeType: s.shapeType,
        kind: PptShapeKind.group,
        x: x,
        y: y,
        width: w,
        height: h,
        rotationDeg: rotation,
        flipH: s.isFlipH,
        flipV: s.isFlipV,
        hidden: s.isHidden,
        children: _convertAll(s.children, ctx, true),
        childOffsetX: (space?.left ?? 0) / 8.0,
        childOffsetY: (space?.top ?? 0) / 8.0,
        childExtentW: (space?.width ?? 0) / 8.0,
        childExtentH: (space?.height ?? 0) / 8.0,
      );
    }

    // Client data: placeholder, outline reference, interactive info.
    PptPlaceholder? placeholder;
    int? outlineIndex;
    final cdChildren = s.clientData?.children ?? const <OdRecord>[];
    for (final r in cdChildren) {
      if (r.type == PptType.oePlaceholderAtom && r.length >= 5) {
        final c = LeCursor(r.data);
        final pos = c.i32();
        final id = c.u8();
        placeholder = PptPlaceholder(
          id: id,
          type: pptPlaceholderToPptx(id),
          position: pos,
        );
      } else if (r.type == PptType.outlineTextRefAtom && r.length >= 4) {
        outlineIndex = LeCursor(r.data).i32();
      }
    }
    final linkId = findShapeHyperlink(cdChildren);

    final isPicture =
        s.shapeType == odShapePictureFrame && props.blipIndex != null;
    final isLine = odShapeIsLine(s.shapeType);

    // Text: the shape's own text box, else the outline entry it references.
    PptRawText? raw;
    final texts = s.clientTextbox == null
        ? const <PptRawText>[]
        : readTextRuns(s.clientTextbox!.children);
    if (texts.isNotEmpty) {
      raw = texts.first;
    } else if (outlineIndex != null &&
        outlineIndex >= 0 &&
        outlineIndex < ctx.outline.length) {
      raw = ctx.outline[outlineIndex];
    } else if (props.geometryText != null && props.geometryText!.isNotEmpty) {
      raw = PptRawText(textType: PptTextType.other, text: props.geometryText!);
    }
    final text = raw == null ? null : ctx.buildText(raw);

    final fill = isPicture ? null : ctx.fillOf(props);
    final line = ctx.lineOf(props, isLine: isLine && !isPicture);

    final adjust = <String, double>{};
    final adj = props.adjustValues;
    if (s.shapeType == 2 && adj[1] != null) {
      // Rounded rectangle: adjust1 is a fraction of 21600.
      adjust['adj'] = adj[1]! / 21600.0 * 100000.0;
    } else {
      for (final e in adj.entries) {
        adjust[e.key == 1 ? 'adj' : 'adj${e.key}'] = e.value.toDouble();
      }
    }

    return PptShape(
      spid: s.spid,
      shapeType: s.shapeType,
      kind: isPicture ? PptShapeKind.picture : PptShapeKind.shape,
      x: x,
      y: y,
      width: w,
      height: h,
      preset: isPicture ? 'rect' : (isLine ? 'line' : s.presetGeometry),
      rotationDeg: rotation,
      flipH: s.isFlipH,
      flipV: s.isFlipV,
      hidden: s.isHidden,
      fill: fill,
      line: line,
      text: text,
      placeholder: placeholder,
      pictureIndex: isPicture ? props.blipIndex : null,
      crop: isPicture ? props.crop : null,
      hyperlink: linkId == null ? null : ctx.hyperlinks[linkId],
      adjust: adjust,
    );
  }

  OdRect? _anchorOf(OdShape s, bool inGroup) {
    final client = s.clientAnchor == null
        ? null
        : OdRect.fromPptClientAnchor(s.clientAnchor!);
    return inGroup || s.isChild
        ? (s.childAnchor ?? client)
        : (client ?? s.childAnchor);
  }
}

/// Per slide/master resolution context.
class _Ctx {
  _Ctx({
    required this.scheme,
    required this.fonts,
    required this.hyperlinks,
    required this.styles,
    required this.outline,
  });

  final List<Color> scheme;
  final List<String> fonts;
  final Map<int, String> hyperlinks;
  final Map<int, List<PptLevelStyle>> styles;
  final List<PptRawText> outline;

  // ---- colours ------------------------------------------------------------

  Color? color(PptColorIdx? c) {
    if (c == null) return null;
    if (c.isRgb) return Color.fromARGB(0xFF, c.r, c.g, c.b);
    if (c.isScheme) return scheme[c.index];
    return null;
  }

  Color? colorRef(OdColorRef? ref) {
    if (ref == null) return null;
    if (ref.isScheme) return scheme[ref.red & 7];
    return ref.rgb;
  }

  // ---- fills and lines ----------------------------------------------------

  ShapeFill? fillOf(OdProperties p, {bool defaultFilled = false}) {
    final explicit = p.filled;
    final filled =
        explicit ??
        (defaultFilled ||
            p.has(OdProp.fillColor) ||
            p.fillType >= 4 ||
            p.has(OdProp.fillShadeColors));
    if (!filled) return null;
    final opacity = p.opacity(OdProp.fillOpacity);
    Color withOpacity(Color c) =>
        opacity >= 1 ? c : c.withValues(alpha: opacity);
    final base = colorRef(p.color(OdProp.fillColor)) ?? const Color(0xFFFFFFFF);
    final type = p.fillType;
    if (type >= 4 && type <= 7) {
      final stops = <GradientStop>[];
      final shades = p.shadeColors;
      if (shades != null && shades.isNotEmpty) {
        for (final (pos, ref) in shades) {
          final c = colorRef(ref);
          if (c != null) stops.add(GradientStop(position: pos, color: c));
        }
      }
      if (stops.isEmpty) {
        final back =
            colorRef(p.color(OdProp.fillBackColor)) ?? const Color(0xFFFFFFFF);
        stops
          ..add(GradientStop(position: 0, color: base))
          ..add(GradientStop(position: 1, color: back));
      }
      // 5 and 6 are the "from centre" and "follow the shape" shades: path
      // gradients radiating from the fill-to point (the centre by default).
      final radial = type == 5 || type == 6;
      final toLeft = p.fixed(OdProp.fillToLeft);
      final toTop = p.fixed(OdProp.fillToTop);
      return GradientShapeFill(
        stops: [
          for (final s in stops)
            GradientStop(position: s.position, color: withOpacity(s.color)),
        ],
        // MS-ODRAW's angle runs clockwise from +x, like `a:lin/@ang`.
        angleDeg: p.fixed(OdProp.fillAngle) ?? 0,
        path: radial ? (type == 6 ? 'shape' : 'circle') : null,
        focus: radial
            ? (
                l: (toLeft ?? 0.5).clamp(0.0, 1.0),
                t: (toTop ?? 0.5).clamp(0.0, 1.0),
                r: 1 - (toLeft ?? 0.5).clamp(0.0, 1.0),
                b: 1 - (toTop ?? 0.5).clamp(0.0, 1.0),
              )
            : null,
      );
    }
    if (type == 3 || type == 2) return null; // picture / texture fills
    return SolidShapeFill(withOpacity(base));
  }

  PptLine? lineOf(OdProperties p, {required bool isLine}) {
    final explicit = p.lined;
    final lined =
        explicit ??
        (isLine || p.has(OdProp.lineColor) || p.has(OdProp.lineWidth));
    if (!lined) return null;
    final c = colorRef(p.color(OdProp.lineColor)) ?? const Color(0xFF000000);
    final opacity = p.opacity(OdProp.lineOpacity);
    return PptLine(
      color: opacity >= 1 ? c : c.withValues(alpha: opacity),
      widthPt: p.lineWidthEmu / 12700.0,
      dash: p.lineDash,
    );
  }

  // ---- text ---------------------------------------------------------------

  String fontName(int? ref) =>
      ref != null && ref >= 0 && ref < fonts.length && fonts[ref].isNotEmpty
      ? fonts[ref]
      : 'Arial';

  PptRunStyle runStyle(PptCF cf) => PptRunStyle(
    fontName: fontName(cf.fontRef),
    sizePt: (cf.size ?? 18).toDouble(),
    bold: cf.bold ?? false,
    italic: cf.italic ?? false,
    underline: cf.underline ?? false,
    color: color(cf.color) ?? scheme[1],
  );

  PptParaStyle paraStyle(PptPF pf, double? sizePt) {
    String? bullet;
    if (pf.hasBullet == true) {
      bullet = _bulletGlyph(pf.bulletChar, fontName(pf.bulletFontRef));
    }
    double? multiple;
    double? exact;
    final ls = pf.lineSpacing;
    if (ls != null) {
      if (ls > 0) {
        multiple = ls / 100.0 * 1.15;
      } else if (ls < 0) {
        exact = -ls / 8.0;
      }
    }
    double spacing(int? v) {
      if (v == null) return 0;
      if (v >= 0) return v / 100.0 * (sizePt ?? 18);
      return -v / 8.0;
    }

    return PptParaStyle(
      align: pf.align ?? 0,
      bullet: bullet,
      leftMarginPt: (pf.leftMargin ?? 0) / 8.0,
      indentPt: (pf.indent ?? 0) / 8.0,
      lineSpacingMultiple: multiple,
      lineSpacingExactPt: exact,
      spaceBeforePt: spacing(pf.spaceBefore),
      spaceAfterPt: spacing(pf.spaceAfter),
    );
  }

  /// The master levels for [textType]. Centred, half and quarter body (and
  /// centred title) list only what differs from body (title): they overlay it.
  List<PptLevelStyle> _levelsFor(int textType) {
    final direct = styles[textType] ?? const <PptLevelStyle>[];
    final baseType = switch (textType) {
      PptTextType.centerTitle => PptTextType.title,
      PptTextType.centerBody ||
      PptTextType.halfBody ||
      PptTextType.quarterBody => PptTextType.body,
      _ => null,
    };
    final base = baseType == null
        ? const <PptLevelStyle>[]
        : (styles[baseType] ?? const <PptLevelStyle>[]);
    if (base.isEmpty) return direct;
    if (direct.isEmpty) return base;
    return [
      for (
        var i = 0;
        i < (direct.length > base.length ? direct.length : base.length);
        i++
      )
        PptLevelStyle(
          (i < base.length ? base[i] : base.last).pf.overlay(
            (i < direct.length ? direct[i] : direct.last).pf,
          ),
          (i < base.length ? base[i] : base.last).cf.overlay(
            (i < direct.length ? direct[i] : direct.last).cf,
          ),
        ),
    ];
  }

  PptTextBody buildText(PptRawText raw) {
    final levels = _levelsFor(raw.textType);
    final text = raw.text;
    final paragraphs = <PptParagraph>[];
    var start = 0;
    while (true) {
      var end = text.indexOf('\r', start);
      final last = end < 0;
      if (last) end = text.length;
      paragraphs.add(_buildParagraph(raw, levels, start, end));
      if (last) break;
      start = end + 1;
      if (start >= text.length) {
        // A trailing paragraph end does not start another paragraph.
        break;
      }
    }
    return PptTextBody(textType: raw.textType, paragraphs: paragraphs);
  }

  PptParagraph _buildParagraph(
    PptRawText raw,
    List<PptLevelStyle> levels,
    int start,
    int end,
  ) {
    final pfRun = raw.styles.paragraphAt(start);
    final level = (pfRun?.$1 ?? 0).clamp(0, 4);
    final base = levels.isEmpty
        ? const PptLevelStyle(PptPF.empty, PptCF.empty)
        : levels[level < levels.length ? level : levels.length - 1];
    var pf = base.pf;
    final ruler = raw.ruler;
    if (ruler != null) {
      pf = pf.copyWithMargins(
        leftMargin: ruler.leftMargin[level],
        indent: ruler.indent[level],
      );
    }
    if (pfRun != null) pf = pf.overlay(pfRun.$2);

    // Split at character-format and hyperlink boundaries.
    final cuts = <int>{start, end};
    cuts.addAll(raw.styles.characterBoundaries(start, end));
    for (final (s, e, _) in raw.links) {
      if (s > start && s < end) cuts.add(s);
      if (e > start && e < end) cuts.add(e);
    }
    final sorted = cuts.toList()..sort();
    final runs = <PptRun>[];
    for (var i = 0; i + 1 < sorted.length; i++) {
      final a = sorted[i], b = sorted[i + 1];
      if (b <= a) continue;
      final cf = base.cf.overlay(raw.styles.characterAt(a));
      String? link;
      for (final (s, e, id) in raw.links) {
        if (a >= s && a < e) link = hyperlinks[id];
      }
      runs.add(
        PptRun(
          text: raw.text.substring(a, b).replaceAll('\u000B', '\n'),
          style: runStyle(cf),
          hyperlink: link,
        ),
      );
    }
    final size = runs.isEmpty ? 18.0 : runs.first.style.sizePt;
    return PptParagraph(runs: runs, level: level, style: paraStyle(pf, size));
  }

  /// The glyph for a bullet character of a bullet font. Symbol fonts store
  /// their glyphs in the Latin-1 or private-use range.
  static String _bulletGlyph(int? ch, String font) {
    final code = ch ?? 0x2022;
    final f = font.toLowerCase();
    if (f.contains('wingdings') || f.contains('symbol') || code >= 0xF000) {
      final low = code & 0xFF;
      return switch (low) {
        0xA7 => '▪',
        0x6E => '■',
        0x6C => '●',
        0x71 => '❑',
        0x76 => '❖',
        0xD8 => '➢',
        0xFC => '✓',
        0xFB => '✗',
        0x9F || 0xB7 => '•',
        0xA8 => '◻',
        0x77 => '⬥',
        _ => '•',
      };
    }
    if (code < 0x20 || code == 0x7F) return '•';
    return String.fromCharCode(code);
  }
}
