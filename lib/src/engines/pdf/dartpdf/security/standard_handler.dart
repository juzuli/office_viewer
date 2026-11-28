import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../../../errors.dart';
import '../filters/decode.dart';
import '../objects.dart';
import 'aes.dart';
import 'rc4.dart';
import 'sasl_prep.dart';

final Uint8List _pad = Uint8List.fromList(const [
  0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, //
  0xFF, 0xFA, 0x01, 0x08, 0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, //
  0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
]);

enum CryptMethod { none, rc4, aesV2, aesV3 }

Uint8List _md5(List<int> b) => Uint8List.fromList(crypto.md5.convert(b).bytes);
Uint8List _sha(crypto.Hash h, List<int> b) =>
    Uint8List.fromList(h.convert(b).bytes);

Uint8List _cat(List<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.takeBytes();
}

/// The PDF Standard security handler (ISO 32000-1 7.6 and ISO 32000-2 7.6),
/// revisions 2 to 6.
final class StandardSecurityHandler {
  StandardSecurityHandler._({
    required this.version,
    required this.revision,
    required this.keyBytes,
    required this.o,
    required this.u,
    required this.oe,
    required this.ue,
    required this.permissions,
    required this.encryptMetadata,
    required this.id0,
    required this.stmMethod,
    required this.strMethod,
    required this.eff,
  });

  final int version;
  final int revision;
  final int keyBytes;
  final Uint8List o;
  final Uint8List u;
  final Uint8List? oe;
  final Uint8List? ue;

  /// The `/P` permission bits (signed 32-bit as stored).
  final int permissions;
  final bool encryptMetadata;
  final Uint8List id0;
  final CryptMethod stmMethod;
  final CryptMethod strMethod;
  final CryptMethod eff;

  Uint8List? _fileKey;

  bool get isAuthenticated => _fileKey != null;

  /// Bit 5 (value 16) of `/P`: copying text and graphics is allowed.
  bool get canCopy => (permissions & 0x10) != 0;

  /// Builds a handler from the `/Encrypt` dictionary. Throws
  /// [EncryptionUnsupportedError] for public-key and unknown handlers.
  static StandardSecurityHandler create(
    PdfDict enc,
    Uint8List? id0,
    Resolver resolve,
  ) {
    final filter = resolve(enc['Filter']);
    if (filter is! PdfName || filter.value != 'Standard') {
      throw EncryptionUnsupportedError(
        'Unsupported PDF security handler '
        '${filter is PdfName ? filter.value : '(none)'}.',
      );
    }
    int intOf(String k, int d) {
      final v = resolve(enc[k]);
      return v is PdfNum ? v.intValue : d;
    }

    Uint8List bytesOf(String k) {
      final v = resolve(enc[k]);
      return v is PdfString ? v.bytes : Uint8List(0);
    }

    final v = intOf('V', 0);
    final r = intOf('R', 2);
    if (v < 1 || v > 5 || v == 3 || r < 2 || r > 6) {
      throw EncryptionUnsupportedError(
        'Unsupported PDF encryption (V=$v, R=$r).',
      );
    }
    var lengthBits = intOf('Length', 40);
    if (lengthBits < 40 || lengthBits > 256) lengthBits = 40;
    var keyBytes = lengthBits ~/ 8;
    if (r == 2 || v == 1) keyBytes = 5;

    var stm = CryptMethod.rc4;
    var str = CryptMethod.rc4;
    var eff = CryptMethod.rc4;
    if (v >= 4) {
      final cf = resolve(enc['CF']);
      CryptMethod methodFor(String key) {
        final n = resolve(enc[key]);
        if (n is! PdfName || n.value == 'Identity') return CryptMethod.none;
        final dict = cf is PdfDict ? resolve(cf[n.value]) : null;
        if (dict is! PdfDict) return CryptMethod.none;
        final cfm = resolve(dict['CFM']);
        if (cfm is! PdfName) return CryptMethod.none;
        switch (cfm.value) {
          case 'V2':
            return CryptMethod.rc4;
          case 'AESV2':
            return CryptMethod.aesV2;
          case 'AESV3':
            return CryptMethod.aesV3;
          case 'None':
            return CryptMethod.none;
        }
        throw EncryptionUnsupportedError(
          'Unsupported crypt filter method ${cfm.value}.',
        );
      }

      stm = methodFor('StmF');
      str = methodFor('StrF');
      final effName = resolve(enc['EFF']);
      eff = effName is PdfName ? methodFor('EFF') : stm;
      if (v == 4) keyBytes = 16;
      if (v == 5) keyBytes = 32;
      // A V4 dictionary may carry its own key length in CF (bytes or bits).
      if (v == 4 && cf is PdfDict) {
        for (final e in cf.map.values) {
          final d = resolve(e);
          if (d is PdfDict) {
            final l = resolve(d['Length']);
            if (l is PdfNum) {
              final n = l.intValue;
              final bytes = n >= 40 ? n ~/ 8 : n;
              if (bytes >= 5 && bytes <= 16) keyBytes = bytes;
            }
          }
        }
        if (stm == CryptMethod.aesV2) keyBytes = 16;
      }
    }
    final em = resolve(enc['EncryptMetadata']);
    final p = intOf('P', 0);
    return StandardSecurityHandler._(
      version: v,
      revision: r,
      keyBytes: keyBytes,
      o: bytesOf('O'),
      u: bytesOf('U'),
      oe: r >= 5 ? bytesOf('OE') : null,
      ue: r >= 5 ? bytesOf('UE') : null,
      permissions: p,
      encryptMetadata: em is PdfBool ? em.value : true,
      id0: id0 ?? Uint8List(0),
      stmMethod: stm,
      strMethod: str,
      eff: eff,
    );
  }

  /// Tries [password] as user and then owner password. Returns false when
  /// neither matches. A null or empty password tries the empty password.
  bool authenticate(String? password) {
    final pw = password ?? '';
    if (revision >= 5) {
      final candidates = <Uint8List>[];
      final raw = Uint8List.fromList(utf8.encode(pw));
      final prepped = Uint8List.fromList(utf8.encode(saslPrep(pw)));
      for (final c in [prepped, raw]) {
        final t = c.length > 127 ? Uint8List.sublistView(c, 0, 127) : c;
        if (!candidates.any((e) => _eq(e, t))) candidates.add(t);
      }
      for (final c in candidates) {
        if (_authR56(c)) return true;
      }
      return false;
    }
    final candidates = <Uint8List>[];
    final latin = Uint8List.fromList(
      pw.codeUnits.map((c) => c < 256 ? c : 0x3F).toList(),
    );
    candidates.add(latin);
    final u8 = Uint8List.fromList(utf8.encode(pw));
    if (!_eq(u8, latin)) candidates.add(u8);
    for (final c in candidates) {
      if (_authR234(c)) return true;
    }
    return false;
  }

  static bool _eq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Uint8List _padPw(Uint8List pw) {
    final out = Uint8List(32);
    final n = pw.length > 32 ? 32 : pw.length;
    out.setRange(0, n, pw);
    out.setRange(n, 32, _pad);
    return out;
  }

  Uint8List _fileKeyFromUser(Uint8List padded) {
    final pBytes = Uint8List(4);
    pBytes.buffer.asByteData().setInt32(0, permissions, Endian.little);
    final input = <List<int>>[
      padded,
      o.length >= 32 ? o.sublist(0, 32) : o,
      pBytes,
      id0,
    ];
    if (revision >= 4 && !encryptMetadata) {
      input.add(const [0xFF, 0xFF, 0xFF, 0xFF]);
    }
    var h = _md5(_cat(input));
    final n = revision == 2 ? 5 : keyBytes;
    if (revision >= 3) {
      for (var i = 0; i < 50; i++) {
        h = _md5(h.sublist(0, n));
      }
    }
    return Uint8List.fromList(h.sublist(0, n));
  }

  bool _checkUserKey(Uint8List key) {
    if (revision == 2) {
      return _eq(rc4(key, _pad), u.length >= 32 ? u.sublist(0, 32) : u);
    }
    var x = rc4(key, _md5(_cat([_pad, id0])));
    for (var i = 1; i <= 19; i++) {
      x = rc4(Uint8List.fromList(key.map((b) => b ^ i).toList()), x);
    }
    return u.length >= 16 && _eq(x, u.sublist(0, 16));
  }

  bool _authR234(Uint8List pw) {
    // As user password.
    final key = _fileKeyFromUser(_padPw(pw));
    if (_checkUserKey(key)) {
      _fileKey = key;
      return true;
    }
    // As owner password: recover the user password from /O.
    var h = _md5(_padPw(pw));
    final n = revision == 2 ? 5 : keyBytes;
    if (revision >= 3) {
      for (var i = 0; i < 50; i++) {
        h = _md5(h);
      }
    }
    final ok = Uint8List.fromList(h.sublist(0, n));
    Uint8List userPw;
    final oo = o.length >= 32 ? Uint8List.sublistView(o, 0, 32) : o;
    if (revision == 2) {
      userPw = rc4(ok, oo);
    } else {
      userPw = Uint8List.fromList(oo);
      for (var i = 19; i >= 0; i--) {
        userPw = rc4(Uint8List.fromList(ok.map((b) => b ^ i).toList()), userPw);
      }
    }
    final key2 = _fileKeyFromUser(userPw);
    if (_checkUserKey(key2)) {
      _fileKey = key2;
      return true;
    }
    return false;
  }

  Uint8List _hash56(Uint8List pw, Uint8List salt, Uint8List udata) {
    final input = _cat([pw, salt, udata]);
    var k = _sha(crypto.sha256, input);
    if (revision == 5) return k;
    // ISO 32000-2 algorithm 2.B.
    var i = 0;
    Uint8List e = Uint8List(0);
    while (i < 64 || e.last > i - 32) {
      final k1one = _cat([pw, k, udata]);
      final k1 = Uint8List(k1one.length * 64);
      for (var r = 0; r < 64; r++) {
        k1.setRange(r * k1one.length, (r + 1) * k1one.length, k1one);
      }
      e = aesCbcNoPad(
        Uint8List.fromList(k.sublist(0, 16)),
        Uint8List.fromList(k.sublist(16, 32)),
        k1,
        encrypt: true,
      );
      var mod = 0;
      for (var j = 0; j < 16; j++) {
        mod += e[j];
      }
      mod %= 3;
      k = switch (mod) {
        0 => _sha(crypto.sha256, e),
        1 => _sha(crypto.sha384, e),
        _ => _sha(crypto.sha512, e),
      };
      i++;
    }
    return Uint8List.fromList(k.sublist(0, 32));
  }

  bool _authR56(Uint8List pw) {
    if (u.length < 48 || o.length < 48 || ue == null || oe == null) {
      return false;
    }
    final u48 = Uint8List.sublistView(u, 0, 48);
    final zeroIv = Uint8List(16);
    // User password.
    final uh = _hash56(pw, Uint8List.sublistView(u, 32, 40), Uint8List(0));
    if (_eq(uh, u.sublist(0, 32))) {
      final ik = _hash56(pw, Uint8List.sublistView(u, 40, 48), Uint8List(0));
      _fileKey = aesCbcNoPad(
        ik,
        zeroIv,
        Uint8List.sublistView(ue!, 0, 32),
        encrypt: false,
      );
      return true;
    }
    final oh = _hash56(pw, Uint8List.sublistView(o, 32, 40), u48);
    if (_eq(oh, o.sublist(0, 32))) {
      final ik = _hash56(pw, Uint8List.sublistView(o, 40, 48), u48);
      _fileKey = aesCbcNoPad(
        ik,
        zeroIv,
        Uint8List.sublistView(oe!, 0, 32),
        encrypt: false,
      );
      return true;
    }
    return false;
  }

  Uint8List _objKey(int num, int gen, CryptMethod m) {
    final fk = _fileKey!;
    if (m == CryptMethod.aesV3) return fk;
    final extra = <int>[
      num & 0xFF, (num >> 8) & 0xFF, (num >> 16) & 0xFF, //
      gen & 0xFF, (gen >> 8) & 0xFF,
      if (m == CryptMethod.aesV2) ...const [0x73, 0x41, 0x6C, 0x54],
    ];
    final h = _md5(_cat([fk, extra]));
    final n = (fk.length + 5) > 16 ? 16 : fk.length + 5;
    return Uint8List.fromList(h.sublist(0, n));
  }

  Uint8List _apply(CryptMethod m, int num, int gen, Uint8List data) {
    switch (m) {
      case CryptMethod.none:
        return data;
      case CryptMethod.rc4:
        return rc4(_objKey(num, gen, m), data);
      case CryptMethod.aesV2:
      case CryptMethod.aesV3:
        return pdfAesDecrypt(_objKey(num, gen, m), data);
    }
  }

  /// Decrypts a string belonging to object [num] [gen].
  Uint8List decryptString(Uint8List data, int num, int gen) {
    if (_fileKey == null) return data;
    return _apply(strMethod, num, gen, data);
  }

  /// Returns the function that decrypts the stored bytes of a stream, or
  /// null when the stream is not encrypted.
  Uint8List Function(Uint8List)? streamDecryptor(
    PdfDict dict,
    int num,
    int gen,
    Resolver resolve,
  ) {
    if (_fileKey == null) return null;
    final type = resolve(dict['Type']);
    if (type is PdfName) {
      if (type.value == 'XRef') return null;
      if (type.value == 'Metadata' && !encryptMetadata) return null;
    }
    var method = stmMethod;
    // An explicit /Crypt filter selects the crypt filter by name.
    final chain = filterChain(dict, resolve);
    final ci = chain.filters.indexOf('Crypt');
    if (ci >= 0) {
      final p = chain.params[ci];
      final name = p == null ? null : resolve(p['Name']);
      if (name is! PdfName || name.value == 'Identity') return null;
      method = stmMethod == CryptMethod.none ? eff : stmMethod;
    }
    if (method == CryptMethod.none) return null;
    return (data) => _apply(method, num, gen, data);
  }
}
