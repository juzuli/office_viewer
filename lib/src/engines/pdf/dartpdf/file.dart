import 'dart:typed_data';

import '../../../errors.dart';
import 'filters/decode.dart';
import 'filters/flate.dart';
import 'lexer.dart';
import 'objects.dart';
import 'parser.dart';
import 'repair.dart';
import 'security/standard_handler.dart';
import 'xref.dart';

/// A parsed PDF file: cross-reference data, lazily loaded objects and the
/// security handler. Single-threaded and not sendable; create it inside the
/// isolate that uses it.
final class PdfFile {
  PdfFile._(this.bytes, this.limits);

  final Uint8List bytes;
  final PdfLimits limits;

  final Map<int, XRefEntry> _xref = {};
  PdfDict trailer = PdfDict.empty();
  final Map<int, PdfObject> _cache = {};
  final Set<int> _loading = {};
  int _shift = 0;
  int _headerOffset = 0;
  bool _repaired = false;
  int _encryptObjNum = -1;

  /// Whether the xref was rebuilt by scanning.
  bool get wasRepaired => _repaired;

  /// Object number of the `/Encrypt` dictionary (-1 when direct or absent).
  int get encryptObjNum => _encryptObjNum;

  StandardSecurityHandler? security;

  /// Parses [bytes]. [password] is used for encrypted files.
  ///
  /// Throws [CorruptDocumentError], [PasswordRequiredError],
  /// [IncorrectPasswordError], [EncryptionUnsupportedError] or
  /// [ResourceLimitError]; never anything else.
  static PdfFile open(
    Uint8List bytes, {
    String? password,
    PdfLimits limits = PdfLimits.defaults,
  }) {
    final f = PdfFile._(bytes, limits);
    try {
      f._init(password);
    } on OfficeError {
      rethrow;
    } on PdfLimitException catch (e) {
      throw ResourceLimitError(e.message, cause: e);
    } on PdfParseException catch (e) {
      throw CorruptDocumentError('Not a valid PDF: ${e.message}', cause: e);
    } on RangeError catch (e, s) {
      throw CorruptDocumentError('Not a valid PDF', cause: e, stackTrace: s);
    } on StateError catch (e, s) {
      throw CorruptDocumentError('Not a valid PDF', cause: e, stackTrace: s);
    } on FormatException catch (e, s) {
      throw CorruptDocumentError('Not a valid PDF', cause: e, stackTrace: s);
    } on TypeError catch (e, s) {
      throw CorruptDocumentError('Not a valid PDF', cause: e, stackTrace: s);
    }
    return f;
  }

  void _init(String? password) {
    if (bytes.length < 8) {
      throw const CorruptDocumentError('File is too small to be a PDF.');
    }
    final head = indexOfBytes(
      bytes,
      '%PDF-',
      0,
      bytes.length < 4096 ? bytes.length : 4096,
    );
    if (head < 0) {
      throw const CorruptDocumentError('Missing %PDF header.');
    }
    _headerOffset = head;
    var ok = false;
    try {
      ok = _loadXRefChain();
    } on PdfLimitException {
      rethrow;
    } on PdfParseException {
      ok = false;
    } on RangeError {
      ok = false;
    }
    if (ok) {
      _setupSecurity(password);
      ok = _rootLooksValid();
    }
    if (!ok) {
      _repair();
      _setupSecurity(password);
      _registerObjectStreams();
      if (!_rootLooksValid()) _findCatalog();
      if (!_rootLooksValid()) {
        throw const CorruptDocumentError('PDF has no document catalog.');
      }
    }
  }

  bool _rootLooksValid() {
    try {
      final root = resolve(trailer['Root']);
      return root is PdfDict && root.containsKey('Pages');
    } on PdfLimitException {
      rethrow;
    } on OfficeError {
      rethrow;
    } catch (_) {
      return false;
    }
  }

  // --- xref ----------------------------------------------------------------

  bool _loadXRefChain() {
    final sx = lastIndexOfBytes(bytes, 'startxref');
    if (sx < 0) return false;
    final lexer = Lexer(bytes, sx + 9);
    if (lexer.next() != Tok.integer) return false;
    var offset = lexer.numValue.toInt();
    final visited = <int>{};
    var first = true;
    while (true) {
      if (!visited.add(offset)) break;
      if (visited.length > 4096) throw PdfParseException('xref chain too long');
      XRefSection? sec;
      for (final off in {offset, offset + _headerOffset}) {
        try {
          sec = readXRefSection(bytes, off, limits);
          break;
        } on PdfParseException {
          sec = null;
        } on RangeError {
          sec = null;
        }
      }
      if (sec == null) {
        if (first) return false;
        // A broken older section: keep what we have.
        break;
      }
      // Hybrid-reference files: entries in the XRefStm fill the gaps the
      // table marks free.
      final stmOff = sec.trailer['XRefStm'];
      if (stmOff is PdfNum) {
        try {
          final hs = readXRefSection(bytes, stmOff.intValue, limits);
          for (final e in hs.entries.entries) {
            final cur = sec.entries[e.key];
            if (cur == null || cur.type == 0) sec.entries[e.key] = e.value;
          }
        } on PdfParseException {
          // ignore a broken XRefStm
        }
      }
      for (final e in sec.entries.entries) {
        _xref.putIfAbsent(e.key, () => e.value);
      }
      if (first) {
        trailer = PdfDict(Map.of(sec.trailer.map));
        first = false;
      } else {
        for (final k in const ['Root', 'Encrypt', 'ID', 'Info']) {
          if (!trailer.containsKey(k) && sec.trailer.containsKey(k)) {
            trailer.map[k] = sec.trailer.map[k]!;
          }
        }
      }
      final prev = sec.trailer['Prev'];
      if (prev is PdfNum && prev.intValue > 0) {
        offset = prev.intValue;
      } else {
        break;
      }
    }
    return !first;
  }

  void _repair() {
    _repaired = true;
    final r = scanForObjects(bytes, limits);
    _xref.clear();
    _cache.clear();
    _xref.addAll(r.entries);
    _shift = 0;
    final merged = <String, PdfObject>{};
    for (final t in [...r.xrefStreamDicts, ...r.trailers]) {
      for (final k in const ['Root', 'Encrypt', 'ID', 'Info']) {
        final v = t[k];
        if (v != null) merged[k] = v;
      }
    }
    // Prefer the newest Root that exists.
    trailer = PdfDict(merged);
    _pendingObjStms = r.objStmNums;
    if (r.catalogNum != null && !merged.containsKey('Root')) {
      trailer.map['Root'] = PdfRef(r.catalogNum!, 0);
    }
  }

  List<int> _pendingObjStms = const [];

  /// After a repair scan, objects inside object streams are not in the xref:
  /// read each object stream's header to add them.
  void _registerObjectStreams() {
    for (final n in _pendingObjStms) {
      try {
        final os = _objStm(n);
        if (os == null) continue;
        for (var i = 0; i < os.nums.length; i++) {
          final num = os.nums[i];
          final cur = _xref[num];
          if (cur == null || cur.type == 0) {
            _xref[num] = XRefEntry.compressed(n, i);
          }
        }
      } on PdfLimitException {
        rethrow;
      } on PdfParseException {
        continue;
      }
    }
    _pendingObjStms = const [];
  }

  void _findCatalog() {
    for (final num in _xref.keys.toList()) {
      final o = getObject(num);
      if (o is PdfDict) {
        final t = o['Type'];
        if (t is PdfName && t.value == 'Catalog' && o.containsKey('Pages')) {
          trailer.map['Root'] = PdfRef(num, 0);
          return;
        }
      }
    }
  }

  // --- security ---------------------------------------------------------------

  void _setupSecurity(String? password) {
    final encRef = trailer['Encrypt'];
    if (encRef == null || encRef is PdfNull) return;
    security = null;
    _cache.clear();
    if (encRef is PdfRef) _encryptObjNum = encRef.num;
    final enc = resolve(encRef);
    if (enc is! PdfDict) {
      throw const CorruptDocumentError('Invalid /Encrypt dictionary.');
    }
    Uint8List? id0;
    final id = resolve(trailer['ID']);
    if (id is PdfArray && id.items.isNotEmpty) {
      final f = resolve(id.items[0]);
      if (f is PdfString) id0 = f.bytes;
    }
    final handler = StandardSecurityHandler.create(enc, id0, resolve);
    if (!handler.authenticate(password)) {
      if (password == null || password.isEmpty) {
        throw const PasswordRequiredError();
      }
      throw const IncorrectPasswordError();
    }
    security = handler;
    _cache.clear();
    _objStmCache.clear();
  }

  /// Whether the file is encrypted (even when opened transparently).
  bool get isEncrypted => trailer['Encrypt'] != null;

  // --- object access ----------------------------------------------------------

  /// Follows references until a direct object. Missing objects are
  /// [PdfNull].
  PdfObject resolve(PdfObject? o) {
    var hops = 0;
    while (o is PdfRef) {
      if (++hops > 32) return PdfNull.instance;
      o = getObject(o.num) ?? PdfNull.instance;
    }
    return o ?? PdfNull.instance;
  }

  /// All object numbers with a live xref entry (a snapshot: loading objects
  /// may rebuild the xref).
  List<int> get objectNumbers => [
    for (final e in _xref.entries)
      if (e.value.type != 0) e.key,
  ];

  /// The entry for [num], if any.
  XRefEntry? entryOf(int num) => _xref[num];

  /// Highest object number in the xref.
  int get maxObjectNumber {
    var m = 0;
    for (final k in _xref.keys) {
      if (k > m) m = k;
    }
    return m;
  }

  /// Loads object [num]; null when absent or free.
  PdfObject? getObject(int num) {
    final cached = _cache[num];
    if (cached != null) return cached;
    if (num < 0 || num >= limits.maxPdfObjects) return null;
    final entry = _xref[num];
    if (entry == null || entry.type == 0) return null;
    // Writers sometimes list deleted objects as in use at offset 0.
    if (entry.type == 1 && entry.offset <= 0) return null;
    if (!_loading.add(num)) return null; // reference cycle through /Length
    try {
      PdfObject? obj;
      if (entry.type == 1) {
        obj = _loadDirect(num, entry);
        if (obj == null && !_repaired) {
          // Offsets are wrong: rebuild once and retry.
          final savedTrailer = trailer;
          final hadSecurity = security;
          _repairKeepingSecurity(savedTrailer, hadSecurity);
          final e2 = _xref[num];
          if (e2 != null && e2.type == 1) obj = _loadDirect(num, e2);
          if (e2 != null && e2.type == 2) obj = _loadCompressed(num, e2);
        }
      } else {
        obj = _loadCompressed(num, entry);
      }
      if (obj != null) _cache[num] = obj;
      return obj;
    } on PdfLimitException {
      rethrow;
    } on PdfParseException {
      return null;
    } on RangeError {
      return null;
    } finally {
      _loading.remove(num);
    }
  }

  void _repairKeepingSecurity(
    PdfDict oldTrailer,
    StandardSecurityHandler? sec,
  ) {
    _repaired = true;
    final r = scanForObjects(bytes, limits);
    _xref
      ..clear()
      ..addAll(r.entries);
    _cache.clear();
    _objStmCache.clear();
    _shift = 0;
    _pendingObjStms = r.objStmNums;
    trailer = oldTrailer;
    security = sec;
    // Object streams: register their members using the existing handler.
    _registerObjectStreams();
  }

  PdfObject? _loadDirect(int num, XRefEntry entry) {
    final cands = <int>[entry.offset + _shift];
    if (_headerOffset != 0 && _shift == 0) {
      cands.add(entry.offset + _headerOffset);
    }
    for (final off in cands) {
      final parser = PdfParser(Lexer(bytes), limits: limits);
      final sec = security;
      final isEnc = sec != null && num != _encryptObjNum;
      final r = parser.parseIndirectAt(
        off,
        resolveLength: (o) {
          final v = resolve(o);
          return v is PdfNum ? v.intValue : null;
        },
        decryptStr: isEnc ? (b, n, g) => sec.decryptString(b, n, g) : null,
        streamDecryptor: isEnc
            ? (dict, n, g) => sec.streamDecryptor(dict, n, g, resolve)
            : null,
      );
      if (r != null && r.num == num) {
        if (off != entry.offset + _shift) _shift = _headerOffset;
        return r.object;
      }
    }
    return null;
  }

  final Map<int, _ObjStm?> _objStmCache = <int, _ObjStm?>{};

  _ObjStm? _objStm(int streamNum) {
    if (_objStmCache.containsKey(streamNum)) return _objStmCache[streamNum];
    final so = getObject(streamNum);
    _ObjStm? result;
    if (so is PdfStream) {
      final n = resolve(so.dict['N']);
      final first = resolve(so.dict['First']);
      if (n is PdfNum && first is PdfNum) {
        final count = n.intValue;
        if (count < 0 || count > limits.maxObjectStreamObjects) {
          throw PdfLimitException('object stream too large');
        }
        final data = streamData(so);
        final lex = Lexer(data);
        final nums = <int>[];
        final offs = <int>[];
        for (var i = 0; i < count; i++) {
          if (lex.next() != Tok.integer) break;
          final a = lex.numValue.toInt();
          if (lex.next() != Tok.integer) break;
          final b = lex.numValue.toInt();
          nums.add(a);
          offs.add(b);
        }
        result = _ObjStm(data, first.intValue, nums, offs);
      }
    }
    if (_objStmCache.length >= 16) {
      _objStmCache.remove(_objStmCache.keys.first);
    }
    _objStmCache[streamNum] = result;
    return result;
  }

  PdfObject? _loadCompressed(int num, XRefEntry entry) {
    final os = _objStm(entry.stream);
    if (os == null) return null;
    var idx = entry.index;
    if (idx < 0 || idx >= os.nums.length || os.nums[idx] != num) {
      idx = os.nums.indexOf(num);
      if (idx < 0) return null;
    }
    final start = os.first + os.offs[idx];
    if (start < 0 || start >= os.data.length) return null;
    final parser = PdfParser(Lexer(os.data, start), limits: limits);
    final o = parser.parseObject();
    if (o is PdfKeyword) return null;
    return o;
  }

  /// The fully decoded bytes of [s] (image codecs are left encoded).
  Uint8List streamData(PdfStream s) =>
      decodeStream(s, resolve, limits: limits).bytes;

  /// Like [streamData] but also reports an undecoded image filter.
  DecodedStream decode(PdfStream s) => decodeStream(s, resolve, limits: limits);

  // --- typed helpers ------------------------------------------------------------

  PdfDict? dictOf(PdfObject? o) {
    final r = resolve(o);
    if (r is PdfDict) return r;
    if (r is PdfStream) return r.dict;
    return null;
  }

  PdfArray? arrayOf(PdfObject? o) {
    final r = resolve(o);
    return r is PdfArray ? r : null;
  }

  num? numOf(PdfObject? o) {
    final r = resolve(o);
    return r is PdfNum ? r.value : null;
  }

  String? nameOf(PdfObject? o) {
    final r = resolve(o);
    return r is PdfName ? r.value : null;
  }

  PdfStream? streamOf(PdfObject? o) {
    final r = resolve(o);
    return r is PdfStream ? r : null;
  }

  /// A text string (decoded), or null.
  String? textOf(PdfObject? o) {
    final r = resolve(o);
    if (r is PdfString) return r.text;
    return null;
  }

  /// A rectangle `[x0 y0 x1 y1]` normalised so x0<x1 and y0<y1.
  List<double>? rectOf(PdfObject? o) {
    final a = arrayOf(o);
    if (a == null || a.items.length < 4) return null;
    final v = <double>[];
    for (var i = 0; i < 4; i++) {
      final n = numOf(a.items[i]);
      if (n == null || !n.isFinite) return null;
      v.add(n.toDouble());
    }
    return [
      v[0] < v[2] ? v[0] : v[2],
      v[1] < v[3] ? v[1] : v[3],
      v[0] < v[2] ? v[2] : v[0],
      v[1] < v[3] ? v[3] : v[1],
    ];
  }

  /// The document catalog.
  PdfDict get catalog => dictOf(trailer['Root']) ?? PdfDict.empty();
}

final class _ObjStm {
  _ObjStm(this.data, this.first, this.nums, this.offs);
  final Uint8List data;
  final int first;
  final List<int> nums;
  final List<int> offs;
}
