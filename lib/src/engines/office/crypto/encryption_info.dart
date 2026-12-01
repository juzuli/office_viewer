import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../../../errors.dart';
import '../limits.dart';
import '../ooxml/xml/guarded_parse.dart';
import 'key_derivation.dart';

// The `EncryptionInfo` stream of a password-protected OOXML package
// ([MS-OFFCRYPTO] 2.3.4): Standard (versions 3.2 / 4.2, a binary header),
// Agile (4.4, an XML descriptor) and the extensible form (3.3 / 4.3, not
// supported). Every number in it is untrusted.

/// The parsed `EncryptionInfo` of a package.
sealed class EncryptionInfo {
  const EncryptionInfo();
}

/// Standard encryption (CryptoAPI based, `EncryptionInfo` 3.2 / 4.2, also
/// 2.2): SHA-1, 50 000 iterations, AES (ECB) or RC4.
class StandardEncryptionInfo extends EncryptionInfo {
  const StandardEncryptionInfo({
    required this.versionMajor,
    required this.versionMinor,
    required this.flags,
    required this.algorithmId,
    required this.keyBits,
    required this.salt,
    required this.encryptedVerifier,
    required this.verifierHashSize,
    required this.encryptedVerifierHash,
  });

  final int versionMajor;
  final int versionMinor;

  /// `EncryptionHeader.Flags` (`fCryptoAPI` 0x04, `fAES` 0x20, ...).
  final int flags;

  /// `ALG_ID`: 0x660E / 0x660F / 0x6610 AES-128/192/256, 0x6801 RC4.
  final int algorithmId;
  final int keyBits;
  final Uint8List salt;
  final Uint8List encryptedVerifier;

  /// Length of the SHA-1 verifier hash (20).
  final int verifierHashSize;
  final Uint8List encryptedVerifierHash;

  bool get isAes => algorithmId >= 0x660E && algorithmId <= 0x6610;
  bool get isRc4 => algorithmId == 0x6801;
}

/// One cipher/hash parameter set of an Agile descriptor (`keyData` and the
/// password `encryptedKey` element share these attributes).
class AgileParams {
  const AgileParams({
    required this.saltSize,
    required this.blockSize,
    required this.keyBits,
    required this.hashSize,
    required this.hash,
    required this.salt,
  });

  final int saltSize;
  final int blockSize;
  final int keyBits;
  final int hashSize;
  final OfficeHash hash;
  final Uint8List salt;
}

/// Agile encryption (`EncryptionInfo` 4.4): an XML descriptor with a password
/// key encryptor and an HMAC integrity record.
class AgileEncryptionInfo extends EncryptionInfo {
  const AgileEncryptionInfo({
    required this.keyData,
    required this.passwordKey,
    required this.spinCount,
    required this.encryptedVerifierHashInput,
    required this.encryptedVerifierHashValue,
    required this.encryptedKeyValue,
    this.encryptedHmacKey,
    this.encryptedHmacValue,
  });

  /// Parameters of the package data (`keyData`).
  final AgileParams keyData;

  /// Parameters of the password key encryptor (`p:encryptedKey`).
  final AgileParams passwordKey;
  final int spinCount;
  final Uint8List encryptedVerifierHashInput;
  final Uint8List encryptedVerifierHashValue;
  final Uint8List encryptedKeyValue;

  /// `dataIntegrity`; absent in files by writers that skip the integrity
  /// record.
  final Uint8List? encryptedHmacKey;
  final Uint8List? encryptedHmacValue;
}

const int _maxHeaderBytes = 64 * 1024;

/// Parses the bytes of an `EncryptionInfo` stream.
///
/// * 3.2 / 4.2 (and 2.2): [StandardEncryptionInfo].
/// * 4.4: [AgileEncryptionInfo] (the XML is size, depth and element guarded).
/// * 3.3 / 4.3 (extensible) or anything else: [EncryptionUnsupportedError].
/// * A damaged structure: [CorruptDocumentError].
EncryptionInfo parseEncryptionInfo(
  Uint8List bytes, {
  ResourceLimits limits = ResourceLimits.defaults,
}) {
  if (bytes.length < 8) {
    throw const CorruptDocumentError('The encryption info is truncated.');
  }
  final d = ByteData.sublistView(bytes);
  final major = d.getUint16(0, Endian.little);
  final minor = d.getUint16(2, Endian.little);
  if (minor == 4 && major == 4) return _parseAgile(bytes, limits);
  if (minor == 2 && (major == 2 || major == 3 || major == 4)) {
    return _parseStandard(bytes, major, minor);
  }
  if (minor == 3 && (major == 3 || major == 4)) {
    throw const EncryptionUnsupportedError(
      'Extensible encryption providers are not supported.',
    );
  }
  throw EncryptionUnsupportedError(
    'Unsupported encryption version $major.$minor.',
  );
}

StandardEncryptionInfo _parseStandard(Uint8List bytes, int major, int minor) {
  final d = ByteData.sublistView(bytes);
  CorruptDocumentError bad() =>
      const CorruptDocumentError('The Standard encryption header is damaged.');
  if (bytes.length < 12) throw bad();
  final flags = d.getUint32(4, Endian.little);
  final headerSize = d.getUint32(8, Endian.little);
  // Header: Flags, SizeExtra, AlgID, AlgIDHash, KeySize, ProviderType,
  // Reserved1, Reserved2 (8 DWORDs), then the CSP name.
  if (headerSize < 32 || headerSize > _maxHeaderBytes) throw bad();
  const headerStart = 12;
  final verifierStart = headerStart + headerSize;
  if (verifierStart + 4 > bytes.length) throw bad();
  final hflags = d.getUint32(headerStart, Endian.little);
  final algId = d.getUint32(headerStart + 8, Endian.little);
  final hashId = d.getUint32(headerStart + 12, Endian.little);
  var keySize = d.getUint32(headerStart + 16, Endian.little);
  if ((hflags & 0x10) != 0) {
    // fExternal: the data is stored outside the package.
    throw const EncryptionUnsupportedError(
      'Externally stored encrypted data is not supported.',
    );
  }
  if (hashId != 0 && hashId != 0x8004) {
    throw const EncryptionUnsupportedError(
      'Only SHA-1 is supported for Standard encryption.',
    );
  }
  final isAes = algId >= 0x660E && algId <= 0x6610;
  if (!isAes && algId != 0x6801) {
    throw EncryptionUnsupportedError(
      'Unsupported encryption algorithm 0x${algId.toRadixString(16)}.',
    );
  }
  if (isAes) {
    final expect = switch (algId) {
      0x660E => 128,
      0x660F => 192,
      _ => 256,
    };
    if (keySize == 0) keySize = expect;
    if (keySize != expect) throw bad();
  } else {
    if (keySize == 0) keySize = 40;
    if (keySize < 40 || keySize > 128 || keySize % 8 != 0) throw bad();
  }
  final saltSize = d.getUint32(verifierStart, Endian.little);
  if (saltSize < 1 || saltSize > 64) throw bad();
  var p = verifierStart + 4;
  if (p + saltSize + 16 + 4 > bytes.length) throw bad();
  final salt = Uint8List.fromList(bytes.sublist(p, p + saltSize));
  p += saltSize;
  final encVerifier = Uint8List.fromList(bytes.sublist(p, p + 16));
  p += 16;
  final hashSize = d.getUint32(p, Endian.little);
  p += 4;
  if (hashSize != 20) throw bad();
  final encHashLen = isAes ? 32 : 20;
  if (p + encHashLen > bytes.length) throw bad();
  final encHash = Uint8List.fromList(bytes.sublist(p, p + encHashLen));
  return StandardEncryptionInfo(
    versionMajor: major,
    versionMinor: minor,
    flags: flags,
    algorithmId: algId,
    keyBits: keySize,
    salt: salt,
    encryptedVerifier: encVerifier,
    verifierHashSize: hashSize,
    encryptedVerifierHash: encHash,
  );
}

AgileEncryptionInfo _parseAgile(Uint8List bytes, ResourceLimits limits) {
  // 4 bytes of version, 4 bytes of reserved flags, then the XML.
  if (bytes.length < 9 || bytes.length > _maxHeaderBytes) {
    throw const CorruptDocumentError('The Agile encryption info is damaged.');
  }
  final xmlBytes = Uint8List.sublistView(bytes, 8);
  final XmlDocument doc;
  try {
    guardXmlBytes(xmlBytes, limits, name: 'EncryptionInfo');
    doc = XmlDocument.parse(
      utf8.decode(_trimNul(xmlBytes), allowMalformed: true),
    );
  } on ResourceLimitError {
    rethrow;
  } on XmlException catch (e) {
    throw CorruptDocumentError(
      'The Agile encryption descriptor is not valid XML.',
      cause: e,
    );
  }
  XmlElement? child(XmlElement? e, String name) {
    if (e == null) return null;
    for (final c in e.childElements) {
      if (c.name.local == name) return c;
    }
    return null;
  }

  final root = doc.rootElement;
  if (root.name.local != 'encryption') {
    throw const CorruptDocumentError(
      'The Agile encryption descriptor is empty.',
    );
  }
  final keyDataEl = child(root, 'keyData');
  final integrity = child(root, 'dataIntegrity');
  final encryptors = child(root, 'keyEncryptors');
  XmlElement? passwordEl;
  var otherEncryptor = false;
  if (encryptors != null) {
    for (final ke in encryptors.childElements) {
      if (ke.name.local != 'keyEncryptor') continue;
      final uri = ke.getAttribute('uri') ?? '';
      if (uri.endsWith('/keyEncryptors/password')) {
        passwordEl = child(ke, 'encryptedKey');
      } else {
        otherEncryptor = true;
      }
    }
  }
  if (keyDataEl == null) {
    throw const CorruptDocumentError('The Agile descriptor lacks keyData.');
  }
  if (passwordEl == null) {
    throw EncryptionUnsupportedError(
      otherEncryptor
          ? 'This document is protected with a certificate, not a password.'
          : 'The document has no password key encryptor.',
    );
  }

  AgileParams params(XmlElement e, String what) {
    int intAttr(String name) {
      final v = int.tryParse(e.getAttribute(name) ?? '');
      if (v == null) {
        throw CorruptDocumentError('$what: bad or missing "$name".');
      }
      return v;
    }

    final cipher = e.getAttribute('cipherAlgorithm');
    final chaining = e.getAttribute('cipherChaining');
    if (cipher != 'AES') {
      throw EncryptionUnsupportedError(
        'Unsupported cipher "${cipher ?? '?'}" (only AES).',
      );
    }
    if (chaining != 'ChainingModeCBC') {
      throw EncryptionUnsupportedError(
        'Unsupported cipher chaining "${chaining ?? '?'}" (only CBC).',
      );
    }
    final hashName = e.getAttribute('hashAlgorithm');
    final hash = OfficeHash.fromName(hashName);
    if (hash == null) {
      throw EncryptionUnsupportedError(
        'Unsupported hash algorithm "${hashName ?? '?'}".',
      );
    }
    final saltSize = intAttr('saltSize');
    final blockSize = intAttr('blockSize');
    final keyBits = intAttr('keyBits');
    final hashSize = intAttr('hashSize');
    if (saltSize < 16 || saltSize > 64) {
      throw CorruptDocumentError('$what: salt size $saltSize is out of range.');
    }
    if (blockSize != 16) {
      throw CorruptDocumentError('$what: AES block size must be 16.');
    }
    if (keyBits != 128 && keyBits != 192 && keyBits != 256) {
      throw CorruptDocumentError('$what: key size $keyBits is not valid.');
    }
    if (hashSize != hash.size) {
      throw CorruptDocumentError('$what: hash size does not match the hash.');
    }
    final salt = decodeBase64Attr(e.getAttribute('saltValue'), '$what salt');
    if (salt.length != saltSize) {
      throw CorruptDocumentError('$what: salt length does not match.');
    }
    return AgileParams(
      saltSize: saltSize,
      blockSize: blockSize,
      keyBits: keyBits,
      hashSize: hashSize,
      hash: hash,
      salt: salt,
    );
  }

  final keyData = params(keyDataEl, 'keyData');
  final password = params(passwordEl, 'encryptedKey');
  final spin = int.tryParse(passwordEl.getAttribute('spinCount') ?? '');
  if (spin == null || spin < 0) {
    throw const CorruptDocumentError('The Agile descriptor lacks spinCount.');
  }
  if (spin > maxSpinCount) {
    throw ResourceLimitError(
      'spinCount $spin exceeds the limit ($maxSpinCount).',
      limit: 'spinCount',
      actual: spin,
      max: maxSpinCount,
    );
  }
  Uint8List b64(XmlElement e, String name) =>
      decodeBase64Attr(e.getAttribute(name), name);
  return AgileEncryptionInfo(
    keyData: keyData,
    passwordKey: password,
    spinCount: spin,
    encryptedVerifierHashInput: b64(passwordEl, 'encryptedVerifierHashInput'),
    encryptedVerifierHashValue: b64(passwordEl, 'encryptedVerifierHashValue'),
    encryptedKeyValue: b64(passwordEl, 'encryptedKeyValue'),
    encryptedHmacKey: integrity == null
        ? null
        : decodeBase64Attr(
            integrity.getAttribute('encryptedHmacKey'),
            'encryptedHmacKey',
          ),
    encryptedHmacValue: integrity == null
        ? null
        : decodeBase64Attr(
            integrity.getAttribute('encryptedHmacValue'),
            'encryptedHmacValue',
          ),
  );
}

Uint8List _trimNul(Uint8List b) {
  var end = b.length;
  while (end > 0 && b[end - 1] == 0) {
    end--;
  }
  return Uint8List.sublistView(b, 0, end);
}
