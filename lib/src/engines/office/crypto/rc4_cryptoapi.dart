import 'dart:typed_data';

import '../../../errors.dart';
import 'key_derivation.dart';

// RC4 and RC4 CryptoAPI encryption of the binary (97-2003) Office formats,
// [MS-OFFCRYPTO] 2.3.6 and 2.3.5 as used by [MS-XLS] FilePass, [MS-DOC]
// (the table stream header) and [MS-PPT] CryptSession10Container. Implemented
// from the open specifications.

/// Which of the two RC4 schemes a legacy file uses.
enum LegacyCipherKind {
  /// Office 97/2000 "RC4" (`EncryptionVersionInfo` 1.1): MD5, 40-bit
  /// password hash, 128-bit RC4 keys.
  rc4,

  /// "RC4 CryptoAPI" (`EncryptionVersionInfo` 2.2 / 3.2 / 4.2): SHA-1 and a
  /// key size from the header (40 to 128 bits).
  cryptoApi,
}

/// The encryption header of a legacy file, starting at its
/// `EncryptionVersionInfo`.
class LegacyEncryptionInfo {
  const LegacyEncryptionInfo({
    required this.kind,
    required this.salt,
    required this.encryptedVerifier,
    required this.encryptedVerifierHash,
    required this.keyBits,
  });

  final LegacyCipherKind kind;
  final Uint8List salt;
  final Uint8List encryptedVerifier;

  /// 16 bytes (MD5) for [LegacyCipherKind.rc4], 20 (SHA-1) for CryptoAPI.
  final Uint8List encryptedVerifierHash;

  /// CryptoAPI key size in bits (40 to 128); 128 for plain RC4.
  final int keyBits;

  /// Parses [data], which begins with the 4-byte `EncryptionVersionInfo`.
  ///
  /// [CorruptDocumentError] for a damaged header; [EncryptionUnsupportedError]
  /// for an algorithm other than RC4 (for example AES in a legacy file).
  static LegacyEncryptionInfo parse(Uint8List data) {
    CorruptDocumentError bad() =>
        const CorruptDocumentError('The encryption header is damaged.');
    if (data.length < 4) throw bad();
    final d = ByteData.sublistView(data);
    final major = d.getUint16(0, Endian.little);
    final minor = d.getUint16(2, Endian.little);
    if (major == 1 && minor == 1) {
      if (data.length < 4 + 48) throw bad();
      return LegacyEncryptionInfo(
        kind: LegacyCipherKind.rc4,
        salt: Uint8List.fromList(data.sublist(4, 20)),
        encryptedVerifier: Uint8List.fromList(data.sublist(20, 36)),
        encryptedVerifierHash: Uint8List.fromList(data.sublist(36, 52)),
        keyBits: 128,
      );
    }
    if (minor == 2 && (major == 2 || major == 3 || major == 4)) {
      if (data.length < 12) throw bad();
      final headerSize = d.getUint32(8, Endian.little);
      if (headerSize < 32 || headerSize > 64 * 1024) throw bad();
      const h = 12;
      final v = h + headerSize;
      if (v + 4 > data.length) throw bad();
      final algId = d.getUint32(h + 8, Endian.little);
      final hashId = d.getUint32(h + 12, Endian.little);
      var keyBits = d.getUint32(h + 16, Endian.little);
      if (algId != 0 && algId != 0x6801) {
        throw EncryptionUnsupportedError(
          'Unsupported legacy encryption algorithm 0x'
          '${algId.toRadixString(16)}.',
        );
      }
      if (hashId != 0 && hashId != 0x8004) {
        throw const EncryptionUnsupportedError(
          'Only SHA-1 is supported for RC4 CryptoAPI encryption.',
        );
      }
      if (keyBits == 0) keyBits = 40;
      if (keyBits < 40 || keyBits > 128 || keyBits % 8 != 0) throw bad();
      final saltSize = d.getUint32(v, Endian.little);
      if (saltSize < 1 || saltSize > 64) throw bad();
      var p = v + 4;
      if (p + saltSize + 16 + 4 > data.length) throw bad();
      final salt = Uint8List.fromList(data.sublist(p, p + saltSize));
      p += saltSize;
      final encVerifier = Uint8List.fromList(data.sublist(p, p + 16));
      p += 16;
      final hashSize = d.getUint32(p, Endian.little);
      p += 4;
      if (hashSize != 20 || p + hashSize > data.length) throw bad();
      return LegacyEncryptionInfo(
        kind: LegacyCipherKind.cryptoApi,
        salt: salt,
        encryptedVerifier: encVerifier,
        encryptedVerifierHash: Uint8List.fromList(
          data.sublist(p, p + hashSize),
        ),
        keyBits: keyBits,
      );
    }
    throw EncryptionUnsupportedError(
      'Unsupported legacy encryption version $major.$minor.',
    );
  }
}

/// The keys of one password for one legacy file.
class LegacyCipher {
  LegacyCipher(this.info, String password) {
    switch (info.kind) {
      case LegacyCipherKind.rc4:
        // H0 = MD5(password); H1 = MD5((H0[0..5] + salt) x 16).
        final h0 = OfficeHash.md5.digest(passwordBytes(password));
        final rep = BytesBuilder(copy: false);
        for (var i = 0; i < 16; i++) {
          rep
            ..add(h0.sublist(0, 5))
            ..add(info.salt);
        }
        _base = OfficeHash.md5.digest(rep.toBytes());
      case LegacyCipherKind.cryptoApi:
        // H0 = SHA1(salt + password).
        _base = OfficeHash.sha1.digest([
          ...info.salt,
          ...passwordBytes(password),
        ]);
    }
  }

  final LegacyEncryptionInfo info;
  late final Uint8List _base;

  /// The RC4 key of [block] (the block counter, or a PowerPoint persist id).
  ///
  /// RC4: `MD5(H1[0..5] + LE32(block))`, all 16 bytes. CryptoAPI:
  /// `SHA1(H0 + LE32(block))` cut to `keyBits / 8` bytes; a 40-bit key is
  /// padded with zero bytes to 128 bits.
  Uint8List keyForBlock(int block) {
    switch (info.kind) {
      case LegacyCipherKind.rc4:
        return OfficeHash.md5.digest([
          ...Uint8List.sublistView(_base, 0, 5),
          ...le32(block),
        ]);
      case LegacyCipherKind.cryptoApi:
        final h = OfficeHash.sha1.digest([..._base, ...le32(block)]);
        final n = info.keyBits ~/ 8;
        final key = Uint8List.sublistView(h, 0, n);
        return info.keyBits == 40 ? fitBytes(key, 16, pad: 0) : key;
    }
  }

  /// Checks the password: decrypts the verifier and its hash with the block 0
  /// key stream (one continuous stream) and compares `hash(verifier)`.
  bool verify() {
    final rc4 = Rc4(keyForBlock(0));
    final verifier = Uint8List.fromList(info.encryptedVerifier);
    final hash = Uint8List.fromList(info.encryptedVerifierHash);
    rc4
      ..xor(verifier)
      ..xor(hash);
    final expected = switch (info.kind) {
      LegacyCipherKind.rc4 => OfficeHash.md5.digest(verifier),
      LegacyCipherKind.cryptoApi => OfficeHash.sha1.digest(verifier),
    };
    return bytesEqual(expected, hash, hash.length);
  }

  /// A key stream over a stream that is re-keyed every [blockSize] bytes
  /// (1024 for XLS, 512 for DOC).
  Rc4BlockStream blockStream(int blockSize) =>
      Rc4BlockStream(blockSize: blockSize, keyForBlock: keyForBlock);

  /// A single RC4 stream for [block], not re-keyed (PowerPoint, one persist
  /// object at a time).
  Rc4 streamForBlock(int block) => Rc4(keyForBlock(block));
}
