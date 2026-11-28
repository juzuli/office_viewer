import 'dart:typed_data';

import '../../../errors.dart';
import 'ooxml_decrypt.dart' show velvetSweatshop;
import 'rc4_cryptoapi.dart';

// Stream-level decryption for the binary formats. Each function returns
// decrypted **copies** with the file structure unchanged (same offsets, same
// lengths), so the normal readers run on the result as if the file had never
// been encrypted. A stream that is not encrypted is returned as it is.

/// BIFF record ids that are never encrypted ([MS-XLS] 2.2.10 "Encryption"):
/// BOF, FilePass, UsrExcl, FileLock, InterfaceHdr, RRDInfo and RRDHead.
const Set<int> _neverEncrypted = {
  0x0809, // BOF
  0x002F, // FILEPASS
  0x0194, // USREXCL
  0x0195, // FILELOCK
  0x00E1, // INTERFACEHDR
  0x0196, // RRDINFO
  0x0138, // RRDHEAD
};

const int _boundSheet8 = 0x0085;
const int _eof = 0x000A;
const int _filePass = 0x002F;

/// XLS block size of the RC4 key stream.
const int xlsBlockSize = 1024;

/// DOC block size of the RC4 key stream.
const int docBlockSize = 512;

/// Bytes at the start of the `WordDocument` stream (the FIB base) that stay
/// plain text in an encrypted document.
const int docClearHeaderBytes = 68;

/// Decrypts the BIFF8 workbook [stream] when it holds a `FILEPASS` record.
///
/// The records after `FILEPASS` are decrypted record by record; the key stream
/// is addressed by the **offset in the stream** (block = offset / 1024), so the
/// bytes that are not encrypted (record headers, the never-encrypted records
/// and the `lbPlyPos` field of `BOUNDSHEET8`) simply are not touched.
///
/// With no [password] the default Excel password `VelvetSweatshop` is tried;
/// when it does not fit the result is [PasswordRequiredError]. A given
/// password that does not fit is [IncorrectPasswordError]. XOR obfuscation
/// is [UnsupportedFormatError].
Uint8List decryptXlsStream(Uint8List stream, {String? password}) {
  final d = ByteData.sublistView(stream);
  // Find FILEPASS in the globals substream.
  var pos = 0;
  var filePassAt = -1;
  var records = 0;
  while (pos + 4 <= stream.length && records++ < 200000) {
    final id = d.getUint16(pos, Endian.little);
    final len = d.getUint16(pos + 2, Endian.little);
    if (id == _filePass) {
      filePassAt = pos;
      break;
    }
    if (id == _eof) break;
    pos += 4 + len;
  }
  if (filePassAt < 0) return stream;
  final len = d.getUint16(filePassAt + 2, Endian.little);
  final dataStart = filePassAt + 4;
  if (len < 2 || dataStart + len > stream.length) {
    throw const CorruptDocumentError('The FILEPASS record is damaged.');
  }
  final type = d.getUint16(dataStart, Endian.little);
  if (type == 0) {
    throw const UnsupportedFormatError(
      'Excel files with XOR obfuscation are not supported.',
    );
  }
  final LegacyEncryptionInfo info;
  try {
    info = LegacyEncryptionInfo.parse(
      Uint8List.sublistView(stream, dataStart + 2, dataStart + len),
    );
  } on CorruptDocumentError {
    // Nothing to check a password against: with none given, ask for one (the
    // header is reported as damaged once a password is tried).
    if (password == null) throw const PasswordRequiredError();
    rethrow;
  }
  final cipher = _checkedCipher(info, password);
  final out = Uint8List.fromList(stream);
  final ks = cipher.blockStream(xlsBlockSize);
  pos = dataStart + len;
  while (pos + 4 <= out.length) {
    final id = d.getUint16(pos, Endian.little);
    var n = d.getUint16(pos + 2, Endian.little);
    var start = pos + 4;
    if (start + n > out.length) n = out.length - start;
    if (!_neverEncrypted.contains(id)) {
      if (id == _boundSheet8) {
        // lbPlyPos stays plain; the key stream still counts it.
        start += n < 4 ? n : 4;
        n -= n < 4 ? n : 4;
      }
      ks.xorAt(out, start, n, start);
    }
    pos += 4 + (d.getUint16(pos + 2, Endian.little));
  }
  return out;
}

LegacyCipher _checkedCipher(LegacyEncryptionInfo info, String? password) {
  final cipher = LegacyCipher(info, password ?? velvetSweatshop);
  if (!cipher.verify()) {
    if (password == null) throw const PasswordRequiredError();
    throw const IncorrectPasswordError();
  }
  return cipher;
}

/// The three streams of a Word document after decryption.
class DocStreams {
  const DocStreams(this.word, this.table, this.data);

  final Uint8List word;
  final Uint8List table;
  final Uint8List data;
}

/// Decrypts a Word 97-2003 document when its FIB says `fEncrypted`.
///
/// The `EncryptionHeader` sits at the start of the table stream (`lKey` bytes
/// long). `WordDocument` is encrypted from byte 68 on, the table stream after
/// its header and the `Data` stream entirely; all use 512-byte RC4 blocks
/// addressed by stream offset. The returned `WordDocument` has `fEncrypted`
/// cleared. Without a [password] the result is [PasswordRequiredError];
/// XOR obfuscation is [UnsupportedFormatError].
DocStreams decryptDocStreams({
  required Uint8List word,
  required Uint8List table,
  required Uint8List data,
  String? password,
}) {
  if (word.length < 34) return DocStreams(word, table, data);
  final d = ByteData.sublistView(word);
  final flags = d.getUint16(10, Endian.little);
  if (flags & 0x0100 == 0) return DocStreams(word, table, data);
  if (flags & 0x8000 != 0) {
    throw const UnsupportedFormatError(
      'XOR-obfuscated Word documents are not supported',
    );
  }
  if (password == null) throw const PasswordRequiredError();
  final lKey = d.getUint32(14, Endian.little);
  final info = LegacyEncryptionInfo.parse(table);
  final cipher = LegacyCipher(info, password);
  if (!cipher.verify()) throw const IncorrectPasswordError();

  final w = Uint8List.fromList(word);
  if (w.length > docClearHeaderBytes) {
    cipher
        .blockStream(docBlockSize)
        .xorAt(
          w,
          docClearHeaderBytes,
          w.length - docClearHeaderBytes,
          docClearHeaderBytes,
        );
  }
  ByteData.sublistView(w).setUint16(10, flags & ~0x0100, Endian.little);

  final t = Uint8List.fromList(table);
  final tStart = lKey < t.length ? lKey : t.length;
  if (tStart < t.length) {
    cipher
        .blockStream(docBlockSize)
        .xorAt(t, tStart, t.length - tStart, tStart);
  }

  final dt = Uint8List.fromList(data);
  if (dt.isNotEmpty) {
    cipher.blockStream(docBlockSize).xorAt(dt, 0, dt.length, 0);
  }
  return DocStreams(w, t, dt);
}
