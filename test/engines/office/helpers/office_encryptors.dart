// Test encryptors for the Office password schemes, written from [MS-OFFCRYPTO]
// independently of the library's decryptors (they share no code with
// lib/src/engines/office/crypto beyond the AES/hash primitives of
// `pointycastle` and `package:crypto`). They produce the fixtures of the
// encryption tests, because no Office-encrypted file was available locally.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/export.dart';

import 'cfb_writer.dart';

final _rnd = Random(20260101);

Uint8List randomBytes(int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) _rnd.nextInt(256)]);

Uint8List _le32(int v) =>
    Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);

Uint8List _le16(int v) =>
    Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);

Uint8List _utf16le(String s) {
  final out = <int>[];
  for (final u in s.codeUnits) {
    out
      ..add(u & 0xFF)
      ..add(u >> 8);
  }
  return Uint8List.fromList(out);
}

Uint8List _cat(Iterable<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.toBytes();
}

Uint8List _pad(List<int> d, int multiple, [int fill = 0]) {
  final n = ((d.length + multiple - 1) ~/ multiple) * multiple;
  final out = Uint8List(n)..fillRange(0, n, fill);
  out.setRange(0, d.length, d);
  return out;
}

Uint8List _aesEcb(Uint8List key, Uint8List data, bool enc) {
  final e = AESEngine()..init(enc, KeyParameter(key));
  final out = Uint8List(data.length);
  for (var o = 0; o < data.length; o += 16) {
    e.processBlock(data, o, out, o);
  }
  return out;
}

Uint8List _aesCbc(Uint8List key, Uint8List iv, Uint8List data) {
  final e = CBCBlockCipher(AESEngine())
    ..init(true, ParametersWithIV(KeyParameter(key), iv));
  final out = Uint8List(data.length);
  for (var o = 0; o < data.length; o += 16) {
    e.processBlock(data, o, out, o);
  }
  return out;
}

/// RC4, written out here so the tests do not share the library's.
Uint8List rc4Transform(List<int> key, List<int> data) {
  final s = List<int>.generate(256, (i) => i);
  var j = 0;
  for (var i = 0; i < 256; i++) {
    j = (j + s[i] + key[i % key.length]) & 255;
    final t = s[i];
    s[i] = s[j];
    s[j] = t;
  }
  final out = Uint8List(data.length);
  var a = 0, b = 0;
  for (var k = 0; k < data.length; k++) {
    a = (a + 1) & 255;
    b = (b + s[a]) & 255;
    final t = s[a];
    s[a] = s[b];
    s[b] = t;
    out[k] = data[k] ^ s[(s[a] + s[b]) & 255];
  }
  return out;
}

/// The compound file of a password-protected OOXML package.
Uint8List encryptedOoxmlCfb(Uint8List info, Uint8List package) =>
    buildCfbFile({'EncryptionInfo': info, 'EncryptedPackage': package});

// ---------------------------------------------------------------------------
// Standard (3.2 / 4.2), AES-ECB.

class StandardEncrypted {
  StandardEncrypted(this.info, this.package);

  final Uint8List info;
  final Uint8List package;

  Uint8List get cfb => encryptedOoxmlCfb(info, package);
}

/// The Standard encryption key of [password] ([MS-OFFCRYPTO] 2.3.4.7).
Uint8List standardKey(Uint8List salt, String password, int keyBits) {
  var h = Uint8List.fromList(
    c.sha1.convert([...salt, ..._utf16le(password)]).bytes,
  );
  for (var i = 0; i < 50000; i++) {
    h = Uint8List.fromList(c.sha1.convert([..._le32(i), ...h]).bytes);
  }
  final hFinal = c.sha1.convert([...h, ..._le32(0)]).bytes;
  final b1 = Uint8List(64)..fillRange(0, 64, 0x36);
  final b2 = Uint8List(64)..fillRange(0, 64, 0x5C);
  for (var i = 0; i < 20; i++) {
    b1[i] ^= hFinal[i];
    b2[i] ^= hFinal[i];
  }
  final x = [...c.sha1.convert(b1).bytes, ...c.sha1.convert(b2).bytes];
  return Uint8List.fromList(x.sublist(0, keyBits ~/ 8));
}

StandardEncrypted encryptStandard(
  Uint8List zip,
  String password, {
  int keyBits = 128,
  int versionMajor = 4,
  int headerFlags = 0x24,
  int? algIdOverride,
}) {
  final salt = randomBytes(16);
  final key = standardKey(salt, password, keyBits);
  final verifier = randomBytes(16);
  final verifierHash = _pad(c.sha1.convert(verifier).bytes, 16);
  final algId =
      algIdOverride ??
      switch (keyBits) {
        128 => 0x660E,
        192 => 0x660F,
        _ => 0x6610,
      };
  final csp = _utf16le(
    'Microsoft Enhanced RSA and AES Cryptographic Provider\u0000',
  );
  final header = _cat([
    _le32(headerFlags),
    _le32(0), // sizeExtra
    _le32(algId),
    _le32(0x8004),
    _le32(keyBits),
    _le32(0x18),
    _le32(0),
    _le32(0),
    csp,
  ]);
  final info = _cat([
    _le16(versionMajor),
    _le16(2),
    _le32(headerFlags),
    _le32(header.length),
    header,
    _le32(16),
    salt,
    _aesEcb(key, verifier, true),
    _le32(20),
    _aesEcb(key, verifierHash, true),
  ]);
  final package = _cat([
    _le32(zip.length),
    _le32(0),
    _aesEcb(key, _pad(zip, 16), true),
  ]);
  return StandardEncrypted(info, package);
}

// ---------------------------------------------------------------------------
// Agile (4.4), AES-CBC.

class AgileEncrypted {
  AgileEncrypted(this.info, this.package);

  Uint8List info;
  Uint8List package;

  Uint8List get cfb => encryptedOoxmlCfb(info, package);
}

c.Hash _hashFor(String name) => switch (name) {
  'SHA1' => c.sha1,
  'SHA256' => c.sha256,
  'SHA384' => c.sha384,
  'SHA512' => c.sha512,
  'MD5' => c.md5,
  _ => throw ArgumentError(name),
};

int hashSizeOf(String name) => switch (name) {
  'SHA1' => 20,
  'SHA256' => 32,
  'SHA384' => 48,
  'SHA512' => 64,
  _ => 16,
};

Uint8List _fit(List<int> d, int n) {
  final out = Uint8List(n)..fillRange(0, n, 0x36);
  for (var i = 0; i < n && i < d.length; i++) {
    out[i] = d[i];
  }
  return out;
}

/// Builds an Agile `EncryptedPackage` and `EncryptionInfo`.
///
/// [tamper] runs on the finished package bytes before the integrity HMAC is
/// computed (not used to break integrity; see [AgileEncrypted.package] for
/// that, which tests edit afterwards).
AgileEncrypted encryptAgile(
  Uint8List zip,
  String password, {
  String hash = 'SHA512',
  int keyBits = 256,
  int spinCount = 2000,
  bool integrity = true,
  String? infoXmlOverride,
  int versionMinor = 4,
}) {
  final h = _hashFor(hash);
  final hashSize = hashSizeOf(hash);
  final keySalt = randomBytes(16);
  final pwSalt = randomBytes(16);
  final secret = randomBytes(keyBits ~/ 8);

  var hn = Uint8List.fromList(
    h.convert([...pwSalt, ..._utf16le(password)]).bytes,
  );
  for (var i = 0; i < spinCount; i++) {
    hn = Uint8List.fromList(h.convert([..._le32(i), ...hn]).bytes);
  }
  Uint8List derive(List<int> blockKey) =>
      _fit(h.convert([...hn, ...blockKey]).bytes, keyBits ~/ 8);

  final verifierInput = randomBytes(16);
  final encVerifierInput = _aesCbc(
    derive(const [0xfe, 0xa7, 0xd2, 0x76, 0x3b, 0x4b, 0x9e, 0x79]),
    pwSalt,
    _pad(verifierInput, 16),
  );
  final encVerifierValue = _aesCbc(
    derive(const [0xd7, 0xaa, 0x0f, 0x6d, 0x30, 0x61, 0x34, 0x4e]),
    pwSalt,
    _pad(h.convert(verifierInput).bytes, 16),
  );
  final encKeyValue = _aesCbc(
    derive(const [0x14, 0x6e, 0x0b, 0xe7, 0xab, 0xac, 0xd0, 0xd6]),
    pwSalt,
    _pad(secret, 16),
  );

  // Package: size + 4096-byte segments, each with its own IV.
  final body = BytesBuilder();
  for (var seg = 0, off = 0; off < zip.length; seg++, off += 4096) {
    final end = min(off + 4096, zip.length);
    final iv = _fit(h.convert([...keySalt, ..._le32(seg)]).bytes, 16);
    body.add(_aesCbc(secret, iv, _pad(zip.sublist(off, end), 16)));
  }
  final package = _cat([_le32(zip.length), _le32(0), body.toBytes()]);

  String b64(List<int> b) => base64.encode(b);
  var integrityXml = '';
  if (integrity) {
    final hmacKey = randomBytes(hashSize);
    final hmac = c.Hmac(h, hmacKey).convert(package).bytes;
    Uint8List enc(List<int> blockKey, List<int> data) {
      final iv = _fit(h.convert([...keySalt, ...blockKey]).bytes, 16);
      return _aesCbc(secret, iv, _pad(data, 16));
    }

    final encKey = enc(const [
      0x5f, 0xb2, 0xad, 0x01, 0x0c, 0xb9, 0xe1, 0xf6, //
    ], hmacKey);
    final encVal = enc(const [
      0xa0, 0x67, 0x7f, 0x02, 0xb2, 0x2c, 0x84, 0x33, //
    ], hmac);
    integrityXml =
        '<dataIntegrity encryptedHmacKey="${b64(encKey)}" '
        'encryptedHmacValue="${b64(encVal)}"/>';
  }
  final xml =
      infoXmlOverride ??
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\r\n'
          '<encryption xmlns="http://schemas.microsoft.com/office/2006/encryption" '
          'xmlns:p="http://schemas.microsoft.com/office/2006/keyEncryptor/password" '
          'xmlns:c="http://schemas.microsoft.com/office/2006/keyEncryptor/certificate">'
          '<keyData saltSize="16" blockSize="16" keyBits="$keyBits" '
          'hashSize="$hashSize" cipherAlgorithm="AES" '
          'cipherChaining="ChainingModeCBC" hashAlgorithm="$hash" '
          'saltValue="${b64(keySalt)}"/>'
          '$integrityXml'
          '<keyEncryptors><keyEncryptor '
          'uri="http://schemas.microsoft.com/office/2006/keyEncryptors/password">'
          '<p:encryptedKey spinCount="$spinCount" saltSize="16" blockSize="16" '
          'keyBits="$keyBits" hashSize="$hashSize" cipherAlgorithm="AES" '
          'cipherChaining="ChainingModeCBC" hashAlgorithm="$hash" '
          'saltValue="${b64(pwSalt)}" '
          'encryptedVerifierHashInput="${b64(encVerifierInput)}" '
          'encryptedVerifierHashValue="${b64(encVerifierValue)}" '
          'encryptedKeyValue="${b64(encKeyValue)}"/>'
          '</keyEncryptor></keyEncryptors></encryption>';
  final info = _cat([
    _le16(4),
    _le16(versionMinor),
    _le32(0x40),
    utf8.encode(xml),
  ]);
  return AgileEncrypted(info, package);
}

// ---------------------------------------------------------------------------
// RC4 (1.1) and RC4 CryptoAPI (x.2) for the binary formats.

/// How a legacy file is encrypted.
class LegacyScheme {
  const LegacyScheme.rc4() : cryptoApi = false, keyBits = 128;
  const LegacyScheme.cryptoApi({this.keyBits = 128}) : cryptoApi = true;

  final bool cryptoApi;
  final int keyBits;
}

class LegacyKeys {
  LegacyKeys(this.scheme, this.password, this.salt) {
    if (scheme.cryptoApi) {
      base = Uint8List.fromList(
        c.sha1.convert([...salt, ..._utf16le(password)]).bytes,
      );
    } else {
      final h0 = c.md5.convert(_utf16le(password)).bytes;
      final rep = <int>[];
      for (var i = 0; i < 16; i++) {
        rep
          ..addAll(h0.sublist(0, 5))
          ..addAll(salt);
      }
      base = Uint8List.fromList(c.md5.convert(rep).bytes);
    }
  }

  final LegacyScheme scheme;
  final String password;
  final Uint8List salt;
  late final Uint8List base;

  Uint8List key(int block) {
    if (scheme.cryptoApi) {
      final h = c.sha1.convert([...base, ..._le32(block)]).bytes;
      final k = h.sublist(0, scheme.keyBits ~/ 8);
      if (scheme.keyBits == 40) {
        return Uint8List(16)..setRange(0, 5, k);
      }
      return Uint8List.fromList(k);
    }
    return Uint8List.fromList(
      c.md5.convert([...base.sublist(0, 5), ..._le32(block)]).bytes,
    );
  }

  /// XORs [data] as if it sat at [offset] of a stream re-keyed every
  /// [blockSize] bytes.
  void xorAt(Uint8List data, int start, int length, int offset, int blockSize) {
    var done = 0;
    while (done < length) {
      final abs = offset + done;
      final block = abs ~/ blockSize;
      final within = abs % blockSize;
      final take = min(blockSize - within, length - done);
      final ks = rc4Transform(key(block), Uint8List(within + take));
      for (var i = 0; i < take; i++) {
        data[start + done + i] ^= ks[within + i];
      }
      done += take;
    }
  }

  /// The `EncryptionVersionInfo` + header + verifier (the bytes after the
  /// FILEPASS `wEncryptionType`, a PPT CryptSession10Container body, or the
  /// start of a DOC table stream).
  Uint8List headerBytes({Uint8List? verifier, bool badVerifier = false}) {
    final v = verifier ?? randomBytes(16);
    final hashFn = scheme.cryptoApi ? c.sha1 : c.md5;
    var hash = Uint8List.fromList(hashFn.convert(v).bytes);
    if (badVerifier) hash[0] ^= 0xFF;
    // Verifier and hash are encrypted by one continuous block-0 key stream.
    final enc = rc4Transform(key(0), [...v, ...hash]);
    if (!scheme.cryptoApi) {
      return _cat([_le16(1), _le16(1), salt, enc]);
    }
    final csp = _utf16le(
      'Microsoft Enhanced Cryptographic Provider v1.0\u0000',
    );
    final header = _cat([
      _le32(0x04), // fCryptoAPI
      _le32(0),
      _le32(0x6801),
      _le32(0x8004),
      _le32(scheme.keyBits == 40 ? 0 : scheme.keyBits),
      _le32(1),
      _le32(0),
      _le32(0),
      csp,
    ]);
    return _cat([
      _le16(3),
      _le16(2),
      _le32(0x04),
      _le32(header.length),
      header,
      _le32(16),
      salt,
      enc.sublist(0, 16),
      _le32(20),
      enc.sublist(16, 16 + 20),
    ]);
  }
}

int _u16(Uint8List b, int o) => b[o] | (b[o + 1] << 8);
int _u32(Uint8List b, int o) =>
    b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

/// Encrypts the plain BIFF8 workbook [stream] (RC4 or CryptoAPI) and returns
/// the encrypted stream: a `FILEPASS` record is inserted after the first
/// `BOF`, every record after it is encrypted except the ones the spec leaves
/// plain, and the sheet offsets of `BOUNDSHEET8` are moved by the new record's
/// length.
Uint8List encryptXlsStream(
  Uint8List stream,
  String password, {
  LegacyScheme scheme = const LegacyScheme.rc4(),
  bool badVerifier = false,
  int type = 1,
}) {
  final salt = randomBytes(16);
  final keys = LegacyKeys(scheme, password, salt);
  final filePassBody = _cat([
    _le16(type),
    if (type == 1)
      keys.headerBytes(badVerifier: badVerifier)
    else
      Uint8List(10),
  ]);
  final filePass = _cat([
    _le16(0x002F),
    _le16(filePassBody.length),
    filePassBody,
  ]);

  // Split into records.
  final recs = <(int id, Uint8List data)>[];
  var pos = 0;
  while (pos + 4 <= stream.length) {
    final id = _u16(stream, pos);
    final len = _u16(stream, pos + 2);
    recs.add((id, Uint8List.fromList(stream.sublist(pos + 4, pos + 4 + len))));
    pos += 4 + len;
  }
  final out = BytesBuilder();
  final spans = <(int id, int dataStart, int len)>[];
  var offset = 0;
  void emit(int id, Uint8List data) {
    out
      ..add(_le16(id))
      ..add(_le16(data.length))
      ..add(data);
    spans.add((id, offset + 4, data.length));
    offset += 4 + data.length;
  }

  for (var i = 0; i < recs.length; i++) {
    var (id, data) = recs[i];
    if (id == 0x0085 && data.length >= 4) {
      data = Uint8List.fromList(data);
      final v = _u32(data, 0) + filePass.length;
      data.setRange(0, 4, _le32(v));
    }
    emit(id, data);
    if (i == 0) {
      out.add(filePass);
      offset += filePass.length;
      spans.add((0x002F, -1, -1));
    }
  }
  final enc = out.toBytes();
  if (type == 1) {
    const plainIds = {0x0809, 0x002F, 0x0194, 0x0195, 0x00E1, 0x0196, 0x0138};
    var seenFilePass = false;
    for (final (id, start, len) in spans) {
      if (id == 0x002F) {
        seenFilePass = true;
        continue;
      }
      if (!seenFilePass || plainIds.contains(id)) continue;
      var s = start, n = len;
      if (id == 0x0085) {
        s += 4;
        n -= 4;
      }
      keys.xorAt(enc, s, n, s, 1024);
    }
  }
  return enc;
}

/// The three streams of a Word document (`word`, `table`, `data`) encrypted
/// with RC4 / CryptoAPI: the header goes first in the table stream (every
/// table offset of the FIB moves by its length), `fEncrypted` and `lKey` are
/// set, and the streams are encrypted by stream offset in 512-byte blocks.
({Uint8List word, Uint8List table, Uint8List data}) encryptDocStreams(
  ({Uint8List word, Uint8List table, Uint8List data}) plain,
  String password, {
  LegacyScheme scheme = const LegacyScheme.rc4(),
  bool badVerifier = false,
}) {
  final salt = randomBytes(16);
  final keys = LegacyKeys(scheme, password, salt);
  final header = keys.headerBytes(badVerifier: badVerifier);
  final word = Uint8List.fromList(plain.word);
  final shift = header.length;

  // Move the table offsets of the FIB (FibRgFcLcb97 pairs).
  final d = ByteData.sublistView(word);
  var pos = 32;
  final csw = d.getUint16(pos, Endian.little);
  pos += 2 + csw * 2;
  final cslw = d.getUint16(pos, Endian.little);
  pos += 2 + cslw * 4;
  final cb = d.getUint16(pos, Endian.little);
  final pairStart = pos + 2;
  for (var i = 0; i < cb; i++) {
    final fcAt = pairStart + i * 8;
    if (fcAt + 8 > word.length) break;
    final lcb = d.getUint32(fcAt + 4, Endian.little);
    if (lcb > 0) {
      d.setUint32(
        fcAt,
        d.getUint32(fcAt, Endian.little) + shift,
        Endian.little,
      );
    }
  }
  final flags = d.getUint16(10, Endian.little);
  d.setUint16(10, flags | 0x0100, Endian.little);
  d.setUint32(14, shift, Endian.little); // lKey

  final table = _cat([header, plain.table]);
  final data = Uint8List.fromList(plain.data);

  keys.xorAt(word, 68, word.length - 68, 68, 512);
  keys.xorAt(table, shift, table.length - shift, shift, 512);
  if (data.isNotEmpty) keys.xorAt(data, 0, data.length, 0, 512);
  return (word: word, table: table, data: data);
}

/// Encrypts a plain `.ppt` (as built by `buildPpt` with one edit): appends a
/// second edit that adds a `CryptSession10Container`, encrypts every persist
/// object of the first edit under its persist id and every record of the
/// `Pictures` stream under block 0, and sets the encrypted header token.
Uint8List encryptPptStreams({
  required Uint8List document,
  required Uint8List currentUser,
  Uint8List? pictures,
  required String password,
  bool badVerifier = false,
  LegacyScheme scheme = const LegacyScheme.cryptoApi(),
}) {
  final salt = randomBytes(16);
  final keys = LegacyKeys(scheme, password, salt);

  // Read the one existing edit.
  final currentEdit = _u32(currentUser, 16);
  final ue = currentEdit + 8; // UserEditAtom body
  final dirOffset = _u32(document, ue + 12);
  final documentRef = _u32(document, ue + 16);
  final maxPersist = _u32(document, ue + 20);
  final persist = <int, int>{};
  final dirLen = _u32(document, dirOffset + 4);
  var p = dirOffset + 8;
  while (p + 8 <= dirOffset + 8 + dirLen) {
    final head = _u32(document, p);
    final firstId = head & 0xFFFFF;
    final count = head >> 20;
    for (var i = 0; i < count; i++) {
      persist[firstId + i] = _u32(document, p + 4 + i * 4);
    }
    p += 4 + count * 4;
  }

  final doc = Uint8List.fromList(document);
  for (final e in persist.entries) {
    final off = e.value;
    final len = _u32(doc, off + 4);
    // Header and body, one key stream keyed by the persist id.
    final ks = rc4Transform(keys.key(e.key), Uint8List(8 + len));
    for (var i = 0; i < 8 + len; i++) {
      doc[off + i] ^= ks[i];
    }
  }

  // The session record, its directory and a second UserEditAtom.
  final cryptId = maxPersist + 1;
  Uint8List rec(int ver, int inst, int type, List<int> body) =>
      _cat([_le16(ver | (inst << 4)), _le16(type), _le32(body.length), body]);
  final header = keys.headerBytes(badVerifier: badVerifier);
  final out = BytesBuilder()..add(doc);
  final cryptOffset = doc.length;
  out.add(rec(0, 0, 0x2F14, header));
  final dir2 = cryptOffset + 8 + header.length;
  out.add(
    rec(0, 0, 0x1772, [..._le32((1 << 20) | cryptId), ..._le32(cryptOffset)]),
  );
  final edit2 = dir2 + 8 + 8;
  out.add(
    rec(0, 0, 0x0FF5, [
      ..._le32(0),
      ..._le16(0x0A9C),
      0,
      3,
      ..._le32(currentEdit),
      ..._le32(dir2),
      ..._le32(documentRef),
      ..._le32(cryptId + 1),
      ..._le16(1),
      ..._le16(0),
      ..._le32(cryptId),
    ]),
  );
  final cu = Uint8List.fromList(currentUser);
  cu.setRange(8, 12, _le32(0xF3D1C4DF));
  cu.setRange(16, 20, _le32(edit2));

  Uint8List? pics;
  if (pictures != null) {
    pics = Uint8List.fromList(pictures);
    var at = 0;
    while (at + 8 <= pics.length) {
      final len = _u32(pics, at + 4);
      final n = min(8 + len, pics.length - at);
      final ks = rc4Transform(keys.key(0), Uint8List(n));
      for (var i = 0; i < n; i++) {
        pics[at + i] ^= ks[i];
      }
      at += n;
    }
  }
  return buildCfbFile({
    'PowerPoint Document': out.toBytes(),
    'Current User': cu,
    'Pictures': ?pics,
  });
}
