import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:pointycastle/export.dart';

import '../../../errors.dart';

// Primitives for the Office encryption schemes ([MS-OFFCRYPTO]): hashing,
// the password hash iteration, AES, RC4 and HMAC. Only `crypto` and the AES
// engine of `pointycastle` are used (roadmap decision Q8).

/// Returns true when the running derivation should stop. Polled every
/// [cancelCheckInterval] rounds.
typedef CancelProbe = bool Function();

/// Thrown by a derivation that was cancelled (see [CancelProbe]).
class KeyDerivationCancelled implements Exception {
  const KeyDerivationCancelled();

  @override
  String toString() => 'KeyDerivationCancelled';
}

/// Rounds between two cancellation checks.
const int cancelCheckInterval = 10000;

/// Largest `spinCount` of an Agile encryption descriptor that is accepted.
const int maxSpinCount = 10000000;

/// The hash functions the encryption descriptors name.
enum OfficeHash {
  md5('MD5', 16),
  sha1('SHA1', 20),
  sha256('SHA256', 32),
  sha384('SHA384', 48),
  sha512('SHA512', 64);

  const OfficeHash(this.xmlName, this.size);

  /// The `hashAlgorithm` attribute value.
  final String xmlName;

  /// Digest length in bytes.
  final int size;

  c.Hash get _impl => switch (this) {
    OfficeHash.md5 => c.md5,
    OfficeHash.sha1 => c.sha1,
    OfficeHash.sha256 => c.sha256,
    OfficeHash.sha384 => c.sha384,
    OfficeHash.sha512 => c.sha512,
  };

  Uint8List digest(List<int> data) =>
      Uint8List.fromList(_impl.convert(data).bytes);

  /// HMAC of [data] with [key].
  Uint8List hmac(List<int> key, List<int> data) =>
      Uint8List.fromList(c.Hmac(_impl, key).convert(data).bytes);

  /// The hash for an Agile `hashAlgorithm` name, or null when unknown.
  static OfficeHash? fromName(String? name) {
    for (final h in values) {
      if (h.xmlName == name) return h;
    }
    return null;
  }
}

/// UTF-16LE bytes of [password], as every scheme hashes it.
Uint8List passwordBytes(String password) {
  final units = password.codeUnits;
  final out = Uint8List(units.length * 2);
  for (var i = 0; i < units.length; i++) {
    out[i * 2] = units[i] & 0xFF;
    out[i * 2 + 1] = units[i] >> 8;
  }
  return out;
}

/// `salt + UTF-16LE(password)` hashed once, then [rounds] times
/// `H = hash(LE32(i) + H)`: the iteration used by Standard (50 000 rounds,
/// SHA-1) and Agile (`spinCount`) encryption.
///
/// [shouldCancel] is polled every [cancelCheckInterval] rounds and a `true`
/// answer throws [KeyDerivationCancelled]. (A derivation on its own isolate
/// is also killed from outside; see `runOffUiIsolate`.)
Uint8List iteratedPasswordHash(
  OfficeHash hash,
  Uint8List salt,
  String password,
  int rounds, {
  CancelProbe? shouldCancel,
}) {
  var h = hash.digest([...salt, ...passwordBytes(password)]);
  final buf = Uint8List(4 + hash.size);
  final view = ByteData.sublistView(buf);
  for (var i = 0; i < rounds; i++) {
    if (i % cancelCheckInterval == 0 &&
        shouldCancel != null &&
        shouldCancel()) {
      throw const KeyDerivationCancelled();
    }
    view.setUint32(0, i, Endian.little);
    buf.setRange(4, 4 + hash.size, h);
    h = hash.digest(buf);
  }
  return h;
}

Uint8List le32(int v) {
  final b = Uint8List(4);
  ByteData.sublistView(b).setUint32(0, v, Endian.little);
  return b;
}

/// [data] truncated or padded with [pad] to exactly [length] bytes.
Uint8List fitBytes(List<int> data, int length, {int pad = 0x36}) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = i < data.length ? data[i] : pad;
  }
  return out;
}

/// Constant-time equality of the first [length] bytes of [a] and [b].
bool bytesEqual(List<int> a, List<int> b, [int? length]) {
  final n = length ?? a.length;
  if (a.length < n || b.length < n) return false;
  var diff = 0;
  for (var i = 0; i < n; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// AES in ECB mode, no padding. A trailing partial block is dropped.
Uint8List aesEcb(Uint8List key, Uint8List data, {required bool encrypt}) {
  final engine = AESEngine()..init(encrypt, KeyParameter(key));
  final n = data.length - data.length % 16;
  final out = Uint8List(n);
  for (var o = 0; o < n; o += 16) {
    engine.processBlock(data, o, out, o);
  }
  return out;
}

/// AES in CBC mode, no padding. A trailing partial block is dropped.
Uint8List aesCbc(
  Uint8List key,
  Uint8List iv,
  Uint8List data, {
  required bool encrypt,
}) {
  final cipher = CBCBlockCipher(AESEngine())
    ..init(encrypt, ParametersWithIV(KeyParameter(key), iv));
  final n = data.length - data.length % 16;
  final out = Uint8List(n);
  for (var o = 0; o < n; o += 16) {
    cipher.processBlock(data, o, out, o);
  }
  return out;
}

/// The RC4 stream cipher with a seekable position.
///
/// Office encrypts legacy files in fixed-size blocks, each with its own key,
/// and addresses bytes by their offset in the stream, so the cipher can skip
/// forward (generating and discarding key stream) and be re-keyed.
class Rc4 {
  Rc4(List<int> key) {
    if (key.isEmpty) throw ArgumentError('RC4 key must not be empty');
    for (var i = 0; i < 256; i++) {
      _s[i] = i;
    }
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (j + _s[i] + key[i % key.length]) & 0xFF;
      final t = _s[i];
      _s[i] = _s[j];
      _s[j] = t;
    }
  }

  final Uint8List _s = Uint8List(256);
  int _a = 0;
  int _b = 0;

  int nextByte() {
    _a = (_a + 1) & 0xFF;
    _b = (_b + _s[_a]) & 0xFF;
    final t = _s[_a];
    _s[_a] = _s[_b];
    _s[_b] = t;
    return _s[(_s[_a] + _s[_b]) & 0xFF];
  }

  /// Discards [n] key stream bytes.
  void skip(int n) {
    for (var i = 0; i < n; i++) {
      nextByte();
    }
  }

  /// XORs [length] bytes of [buf] from [start] with the key stream, in place.
  void xor(Uint8List buf, [int start = 0, int? length]) {
    final end = start + (length ?? buf.length - start);
    for (var i = start; i < end; i++) {
      buf[i] ^= nextByte();
    }
  }

  /// One-shot: [data] XOR the key stream of [key].
  static Uint8List process(List<int> key, Uint8List data) {
    final out = Uint8List.fromList(data);
    Rc4(key).xor(out);
    return out;
  }
}

/// A key stream over a long buffer that is re-keyed every [blockSize] bytes.
///
/// `keyForBlock(n)` returns the RC4 key of block `n`; the byte at stream
/// offset `p` uses the key stream of block `p ~/ blockSize` at position
/// `p % blockSize`. Sequential access is O(1) per byte; a jump forward within
/// a block skips key stream, a jump to another block re-keys.
class Rc4BlockStream {
  Rc4BlockStream({required this.blockSize, required this.keyForBlock});

  final int blockSize;
  final Uint8List Function(int block) keyForBlock;
  Rc4? _rc4;
  int _block = -1;
  int _pos = 0; // position within the block

  /// XORs `buf[start .. start + length)` as if it sat at stream offset
  /// [streamOffset] (in place).
  void xorAt(Uint8List buf, int start, int length, int streamOffset) {
    var done = 0;
    while (done < length) {
      final abs = streamOffset + done;
      final block = abs ~/ blockSize;
      final within = abs % blockSize;
      if (block != _block || within < _pos || _rc4 == null) {
        _rc4 = Rc4(keyForBlock(block));
        _block = block;
        _pos = 0;
      }
      if (within > _pos) {
        _rc4!.skip(within - _pos);
        _pos = within;
      }
      final take = (blockSize - within) < (length - done)
          ? blockSize - within
          : length - done;
      _rc4!.xor(buf, start + done, take);
      _pos += take;
      done += take;
    }
  }
}

/// Decodes base64 attribute [value], or throws a [CorruptDocumentError].
Uint8List decodeBase64Attr(String? value, String what) {
  if (value == null) {
    throw CorruptDocumentError('The encryption descriptor lacks $what.');
  }
  try {
    return Uint8List.fromList(base64.decode(value.trim()));
  } on FormatException {
    throw CorruptDocumentError('The encryption descriptor has a bad $what.');
  }
}
