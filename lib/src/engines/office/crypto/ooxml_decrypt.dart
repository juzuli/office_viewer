import 'dart:typed_data';

import '../../../errors.dart';
import '../container/cfb_reader.dart';
import '../limits.dart';
import 'agile.dart';
import 'encryption_info.dart';
import 'key_derivation.dart';
import 'standard.dart';

/// The password Excel uses for "read-only" workbooks that open without a
/// prompt. The pipeline tries it silently when no password was given.
const String velvetSweatshop = 'VelvetSweatshop';

/// Decrypts a password-protected OOXML package held in a compound file
/// (`EncryptionInfo` + `EncryptedPackage` streams) and returns the plain zip
/// bytes, which then go through the normal package pipeline.
///
/// * Standard and Agile encryption are supported ([StandardDecryptor],
///   [AgileDecryptor]); extensible encryption is
///   [EncryptionUnsupportedError].
/// * A password that does not match the verifier is [IncorrectPasswordError].
/// * An Agile package whose HMAC does not match, with a correct password, is
///   [CorruptDocumentError] (`integrity check failed`), not a wrong password.
/// * `spinCount` above 10 000 000, a declared size beyond
///   `ResourceLimits.maxUncompressedBytes` or beyond the stream are refused.
Uint8List decryptOoxmlPackage(
  CfbReader cfb,
  String password, {
  ResourceLimits limits = ResourceLimits.defaults,
  CancelProbe? shouldCancel,
}) {
  final infoBytes = cfb.readStream('EncryptionInfo', maxBytes: 1 << 20);
  final package = cfb.readStream(
    'EncryptedPackage',
    maxBytes: limits.maxUncompressedBytes + 8,
  );
  if (infoBytes == null || package == null) {
    throw const CorruptDocumentError(
      'The encrypted package lacks its EncryptionInfo or EncryptedPackage.',
    );
  }
  return decryptOoxmlStreams(
    infoBytes,
    package,
    password,
    limits: limits,
    shouldCancel: shouldCancel,
  );
}

/// [decryptOoxmlPackage] over the two streams (for tests and tools).
Uint8List decryptOoxmlStreams(
  Uint8List infoBytes,
  Uint8List package,
  String password, {
  ResourceLimits limits = ResourceLimits.defaults,
  CancelProbe? shouldCancel,
}) {
  final info = parseEncryptionInfo(infoBytes, limits: limits);
  switch (info) {
    case StandardEncryptionInfo():
      final key = StandardDecryptor.deriveKey(
        info,
        password,
        shouldCancel: shouldCancel,
      );
      if (!StandardDecryptor.verify(info, key)) {
        throw const IncorrectPasswordError();
      }
      return StandardDecryptor.decryptPackage(
        key,
        package,
        maxBytes: limits.maxUncompressedBytes,
      );
    case AgileEncryptionInfo():
      final key = AgileDecryptor.secretKey(
        info,
        password,
        shouldCancel: shouldCancel,
      );
      AgileDecryptor.verifyIntegrity(info, key, package);
      return AgileDecryptor.decryptPackage(
        info,
        key,
        package,
        maxBytes: limits.maxUncompressedBytes,
      );
  }
}
