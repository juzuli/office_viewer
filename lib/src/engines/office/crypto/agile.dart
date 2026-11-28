import 'dart:typed_data';

import '../../../errors.dart';
import 'encryption_info.dart';
import 'key_derivation.dart';
import 'standard.dart' show readPackageSize;

/// Agile encryption of an OOXML package ([MS-OFFCRYPTO] 2.3.4.10 to 2.3.4.15
/// and 2.3.6.3; `EncryptionInfo` 4.4): the hash and `spinCount` named by the
/// descriptor, AES in CBC mode, 4096-byte segments with a per-segment IV, a
/// verifier and an HMAC over the encrypted package.
abstract final class AgileDecryptor {
  /// The block keys that tell the five uses of the derived key apart.
  static final Uint8List blockVerifierInput = Uint8List.fromList(const [
    0xfe, 0xa7, 0xd2, 0x76, 0x3b, 0x4b, 0x9e, 0x79, //
  ]);
  static final Uint8List blockVerifierValue = Uint8List.fromList(const [
    0xd7, 0xaa, 0x0f, 0x6d, 0x30, 0x61, 0x34, 0x4e, //
  ]);
  static final Uint8List blockKeyValue = Uint8List.fromList(const [
    0x14, 0x6e, 0x0b, 0xe7, 0xab, 0xac, 0xd0, 0xd6, //
  ]);
  static final Uint8List blockHmacKey = Uint8List.fromList(const [
    0x5f, 0xb2, 0xad, 0x01, 0x0c, 0xb9, 0xe1, 0xf6, //
  ]);
  static final Uint8List blockHmacValue = Uint8List.fromList(const [
    0xa0, 0x67, 0x7f, 0x02, 0xb2, 0x2c, 0x84, 0x33, //
  ]);

  /// Plaintext bytes per encrypted segment.
  static const int segmentSize = 4096;

  /// `H_final` of the password: `hash(salt + password)` iterated `spinCount`
  /// times. The expensive step; [shouldCancel] is polled every 10 000 rounds.
  static Uint8List passwordHash(
    AgileEncryptionInfo info,
    String password, {
    CancelProbe? shouldCancel,
  }) => iteratedPasswordHash(
    info.passwordKey.hash,
    info.passwordKey.salt,
    password,
    info.spinCount,
    shouldCancel: shouldCancel,
  );

  static Uint8List _blockKey(
    AgileParams p,
    Uint8List hFinal,
    Uint8List blockKey,
  ) {
    final hn = p.hash.digest([...hFinal, ...blockKey]);
    return fitBytes(hn, p.keyBits ~/ 8);
  }

  static Uint8List _passwordIv(AgileParams p) => fitBytes(p.salt, p.blockSize);

  /// The intermediate key (the AES key of the package) for [password];
  /// throws [IncorrectPasswordError] when the verifier does not match.
  static Uint8List secretKey(
    AgileEncryptionInfo info,
    String password, {
    CancelProbe? shouldCancel,
  }) {
    final h = passwordHash(info, password, shouldCancel: shouldCancel);
    return secretKeyFromHash(info, h);
  }

  /// [secretKey] from an already iterated password hash.
  static Uint8List secretKeyFromHash(AgileEncryptionInfo info, Uint8List h) {
    final p = info.passwordKey;
    final iv = _passwordIv(p);

    Uint8List decrypt(Uint8List blockKey, Uint8List data) {
      final key = _blockKey(p, h, blockKey);
      return aesCbc(key, iv, data, encrypt: false);
    }

    final verifierInput = decrypt(
      blockVerifierInput,
      info.encryptedVerifierHashInput,
    );
    final verifierValue = decrypt(
      blockVerifierValue,
      info.encryptedVerifierHashValue,
    );
    if (verifierInput.length < p.saltSize ||
        verifierValue.length < p.hashSize) {
      throw const IncorrectPasswordError();
    }
    final expected = p.hash.digest(
      Uint8List.sublistView(verifierInput, 0, p.saltSize),
    );
    if (!bytesEqual(expected, verifierValue, p.hashSize)) {
      throw const IncorrectPasswordError();
    }
    final keyValue = decrypt(blockKeyValue, info.encryptedKeyValue);
    final need = info.keyData.keyBits ~/ 8;
    if (keyValue.length < need) {
      throw const CorruptDocumentError('The encrypted key is too short.');
    }
    return Uint8List.sublistView(keyValue, 0, need);
  }

  static Uint8List _segmentIv(AgileParams keyData, int index) => fitBytes(
    keyData.hash.digest([...keyData.salt, ...le32(index)]),
    keyData.blockSize,
  );

  /// Checks the HMAC of the whole `EncryptedPackage` stream. Throws
  /// [CorruptDocumentError] (`integrity check failed`) on a mismatch; does
  /// nothing when the descriptor has no integrity record.
  static void verifyIntegrity(
    AgileEncryptionInfo info,
    Uint8List secretKey,
    Uint8List package,
  ) {
    final encKey = info.encryptedHmacKey;
    final encValue = info.encryptedHmacValue;
    if (encKey == null || encValue == null) return;
    final kd = info.keyData;
    Uint8List decrypt(Uint8List blockKey, Uint8List data) {
      final iv = fitBytes(
        kd.hash.digest([...kd.salt, ...blockKey]),
        kd.blockSize,
      );
      return aesCbc(secretKey, iv, data, encrypt: false);
    }

    final hmacKey = decrypt(blockHmacKey, encKey);
    final expected = decrypt(blockHmacValue, encValue);
    if (hmacKey.length < kd.hashSize || expected.length < kd.hashSize) {
      throw const CorruptDocumentError('integrity check failed');
    }
    final actual = kd.hash.hmac(
      Uint8List.sublistView(hmacKey, 0, kd.hashSize),
      package,
    );
    if (!bytesEqual(actual, expected, kd.hashSize)) {
      throw const CorruptDocumentError('integrity check failed');
    }
  }

  /// Decrypts the `EncryptedPackage` stream (8-byte size, then segments).
  static Uint8List decryptPackage(
    AgileEncryptionInfo info,
    Uint8List secretKey,
    Uint8List package, {
    required int maxBytes,
  }) {
    final size = readPackageSize(package, maxBytes: maxBytes);
    final kd = info.keyData;
    final out = Uint8List(size);
    var written = 0;
    var segment = 0;
    var pos = 8;
    while (written < size) {
      final end = pos + segmentSize < package.length
          ? pos + segmentSize
          : package.length;
      if (end - pos < 16) {
        throw const CorruptDocumentError(
          'The encrypted package is shorter than its declared size.',
        );
      }
      final plain = aesCbc(
        secretKey,
        _segmentIv(kd, segment),
        Uint8List.sublistView(package, pos, end),
        encrypt: false,
      );
      final take = size - written < plain.length
          ? size - written
          : plain.length;
      out.setRange(written, written + take, plain);
      written += take;
      pos = end;
      segment++;
    }
    return out;
  }
}
