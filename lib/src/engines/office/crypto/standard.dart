import 'dart:typed_data';

import '../../../errors.dart';
import 'encryption_info.dart';
import 'key_derivation.dart';

/// Standard encryption of an OOXML package ([MS-OFFCRYPTO] 2.3.4.5 to 2.3.4.7
/// and 2.3.6.2; `EncryptionInfo` 3.2 / 4.2): SHA-1, 50 000 iterations of the
/// password hash, AES in ECB mode, a verifier made of a random block and its
/// SHA-1.
///
/// Standard encryption with RC4 (`ALG_ID` 0x6801, an Office 2003-era choice)
/// is recognised and reported as [EncryptionUnsupportedError].
abstract final class StandardDecryptor {
  /// Rounds of the password hash.
  static const int iterations = 50000;

  /// The AES key of [password]; the secret every other step uses.
  ///
  /// `H0 = SHA1(salt + password)`, 50 000 times `H = SHA1(i + H)`,
  /// `Hfinal = SHA1(H + 0)`, then the key is the first `keyBits / 8` bytes of
  /// `SHA1(0x36 xor Hfinal, padded to 64) + SHA1(0x5C xor Hfinal, padded)`.
  static Uint8List deriveKey(
    StandardEncryptionInfo info,
    String password, {
    CancelProbe? shouldCancel,
  }) {
    if (!info.isAes) {
      throw const EncryptionUnsupportedError(
        'Standard encryption with RC4 is not supported.',
      );
    }
    const sha1 = OfficeHash.sha1;
    final h = iteratedPasswordHash(
      sha1,
      info.salt,
      password,
      iterations,
      shouldCancel: shouldCancel,
    );
    final hFinal = sha1.digest([...h, ...le32(0)]);
    final b1 = Uint8List(64)..fillRange(0, 64, 0x36);
    final b2 = Uint8List(64)..fillRange(0, 64, 0x5C);
    for (var i = 0; i < hFinal.length; i++) {
      b1[i] ^= hFinal[i];
      b2[i] ^= hFinal[i];
    }
    final x3 = Uint8List.fromList([...sha1.digest(b1), ...sha1.digest(b2)]);
    return Uint8List.sublistView(x3, 0, info.keyBits ~/ 8);
  }

  /// Whether [key] decrypts the verifier to a block whose SHA-1 matches.
  static bool verify(StandardEncryptionInfo info, Uint8List key) {
    final verifier = aesEcb(key, info.encryptedVerifier, encrypt: false);
    final hash = aesEcb(key, info.encryptedVerifierHash, encrypt: false);
    final expected = OfficeHash.sha1.digest(verifier);
    return bytesEqual(expected, hash, info.verifierHashSize);
  }

  /// Decrypts the `EncryptedPackage` stream: an 8-byte plaintext size, then
  /// the AES-ECB ciphertext.
  static Uint8List decryptPackage(
    Uint8List key,
    Uint8List package, {
    required int maxBytes,
  }) {
    final size = readPackageSize(package, maxBytes: maxBytes);
    final body = Uint8List.sublistView(package, 8);
    if (size > body.length - body.length % 16) {
      throw const CorruptDocumentError(
        'The encrypted package is shorter than its declared size.',
      );
    }
    final plain = aesEcb(key, body, encrypt: false);
    return Uint8List.sublistView(plain, 0, size);
  }
}

/// The plaintext size declared in the first eight bytes of an
/// `EncryptedPackage` stream, checked against the stream and [maxBytes].
int readPackageSize(Uint8List package, {required int maxBytes}) {
  if (package.length < 8) {
    throw const CorruptDocumentError('The encrypted package is truncated.');
  }
  final d = ByteData.sublistView(package);
  final lo = d.getUint32(0, Endian.little);
  final hi = d.getUint32(4, Endian.little);
  // A size that does not fit 32 bits is far beyond any limit.
  final size = hi == 0 ? lo : -1;
  if (size < 0 || size > maxBytes) {
    throw ResourceLimitError(
      'The decrypted package would be larger than the $maxBytes byte limit.',
      limit: 'maxUncompressedBytes',
      actual: hi == 0 ? lo : double.infinity,
      max: maxBytes,
    );
  }
  if (size > package.length - 8) {
    throw const CorruptDocumentError(
      'The encrypted package is shorter than its declared size.',
    );
  }
  return size;
}
