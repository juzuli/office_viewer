import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// AES-CBC without padding handling. A trailing partial block of [data] is
/// dropped.
Uint8List aesCbcNoPad(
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

/// PDF AES decryption: the first 16 bytes are the IV and PKCS#5 padding is
/// removed. Malformed input yields as much plaintext as can be recovered.
Uint8List pdfAesDecrypt(Uint8List key, Uint8List data) {
  if (data.length < 32) return Uint8List(0);
  final iv = Uint8List.fromList(Uint8List.sublistView(data, 0, 16));
  final body = Uint8List.sublistView(data, 16);
  final plain = aesCbcNoPad(key, iv, body, encrypt: false);
  if (plain.isEmpty) return plain;
  final pad = plain[plain.length - 1];
  if (pad >= 1 && pad <= 16 && pad <= plain.length) {
    return Uint8List.sublistView(plain, 0, plain.length - pad);
  }
  return plain;
}
