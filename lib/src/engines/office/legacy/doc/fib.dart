import 'dart:typed_data';

import '../../../../errors.dart';

/// Positions of the structures in the table stream that the reader uses
/// (`FibRgFcLcb97` pair indices, [MS-DOC] section 2.5.1).
abstract final class FibPair {
  static const stshf = 1;
  static const plcffndRef = 2;
  static const plcffndTxt = 3;
  static const plcfSed = 6;
  static const plcfHdd = 11;
  static const plcfBteChpx = 12;
  static const plcfBtePapx = 13;
  static const sttbfFfn = 15;
  static const plcfFldMom = 16;
  static const plcfFldHdr = 17;
  static const plcfFldFtn = 18;
  static const sttbfBkmk = 21;
  static const plcfBkf = 22;
  static const plcfBkl = 23;
  static const dop = 31;
  static const clx = 33;
  static const plcfendRef = 46;
  static const plcfendTxt = 47;
  static const plfLst = 73;
  static const plfLfo = 74;
}

/// One `fc`/`lcb` pair: an offset and a byte length in the table stream.
class FcLcb {
  const FcLcb(this.fc, this.lcb);

  final int fc;
  final int lcb;

  bool get isEmpty => lcb == 0;

  @override
  String toString() => 'FcLcb(fc: $fc, lcb: $lcb)';
}

/// The File Information Block ([MS-DOC] 2.5): `FibBase`, `FibRgLw97` and the
/// `FibRgFcLcb97` pairs of a Word 97-2003 document.
///
/// [parse] is strict about what makes the file readable at all: the magic
/// number and `nFib` (Word 6/95 is [UnsupportedFormatError]), encryption
/// ([PasswordRequiredError] for RC4/CryptoAPI unless `allowEncrypted`,
/// [UnsupportedFormatError] for the XOR obfuscation), and a FIB that fits in the stream
/// ([CorruptDocumentError]).
class Fib {
  Fib({
    required this.nFib,
    required this.lid,
    required this.fComplex,
    required this.fEncrypted,
    required this.fObfuscated,
    required this.fWhichTblStm,
    required this.fExtChar,
    required this.fcMin,
    required this.fcMac,
    required this.ccpText,
    required this.ccpFtn,
    required this.ccpHdd,
    required this.ccpAtn,
    required this.ccpEdn,
    required this.ccpTxbx,
    required this.ccpHdrTxbx,
    required this.pairs,
  });

  /// `wIdent` of a Word 97+ document.
  static const int magic = 0xA5EC;

  /// `nFib` of Word 97, the oldest supported version.
  static const int word97 = 0x00C1;

  final int nFib;
  final int lid;

  /// The file was fast saved: text can be spread over many pieces.
  final bool fComplex;
  final bool fEncrypted;
  final bool fObfuscated;

  /// True: the table stream is `1Table`, otherwise `0Table`.
  final bool fWhichTblStm;
  final bool fExtChar;

  /// First and one-past-last file offsets of the text (informational).
  final int fcMin;
  final int fcMac;

  final int ccpText;
  final int ccpFtn;
  final int ccpHdd;
  final int ccpAtn;
  final int ccpEdn;
  final int ccpTxbx;
  final int ccpHdrTxbx;

  /// `FibRgFcLcb97` pairs (index by [FibPair]); missing pairs read as empty.
  final List<FcLcb> pairs;

  String get tableStreamName => fWhichTblStm ? '1Table' : '0Table';

  FcLcb pair(int index) => index < pairs.length ? pairs[index] : _none;

  static const FcLcb _none = FcLcb(0, 0);

  /// Characters of all stories together.
  int get ccpAll =>
      ccpText + ccpFtn + ccpHdd + ccpAtn + ccpEdn + ccpTxbx + ccpHdrTxbx;

  /// First CP of the footnote story.
  int get footnoteStart => ccpText;

  /// First CP of the header/footer story.
  int get headerStart => ccpText + ccpFtn;

  /// First CP of the endnote story.
  int get endnoteStart => ccpText + ccpFtn + ccpHdd + ccpAtn;

  /// Reads the FIB at the start of the `WordDocument` stream.
  ///
  /// With [allowEncrypted] an RC4/CryptoAPI document is not refused: the
  /// caller decrypts the streams first (`decryptDocStreams`) and parses the
  /// FIB again; the fields past the clear FIB base are still ciphertext, so
  /// only [fEncrypted], [fObfuscated] and the table stream choice are
  /// meaningful in that first parse.
  static Fib parse(Uint8List word, {bool allowEncrypted = false}) {
    if (word.length < 34) {
      throw const CorruptDocumentError(
        'The Word document stream is too short.',
      );
    }
    final d = ByteData.sublistView(word);
    int u16(int o) => d.getUint16(o, Endian.little);
    int u32(int o) => d.getUint32(o, Endian.little);
    int i32(int o) => d.getInt32(o, Endian.little);

    final ident = u16(0);
    final nFib = u16(2);
    if (ident == 0xA5DC ||
        ident == 0xA5DB ||
        (ident == magic && nFib < word97)) {
      throw const UnsupportedFormatError('Word 6/95 is not supported');
    }
    if (ident != magic) {
      throw const CorruptDocumentError('Not a Word document (bad FIB).');
    }
    final flags = u16(10);
    final fComplex = flags & 0x0004 != 0;
    final fEncrypted = flags & 0x0100 != 0;
    final fWhichTblStm = flags & 0x0200 != 0;
    final fExtChar = flags & 0x1000 != 0;
    final fObfuscated = flags & 0x8000 != 0;
    if (fEncrypted) {
      if (fObfuscated) {
        throw const UnsupportedFormatError(
          'XOR-obfuscated Word documents are not supported',
        );
      }
      if (!allowEncrypted) throw const PasswordRequiredError();
      return Fib(
        nFib: nFib,
        lid: 0,
        fComplex: fComplex,
        fEncrypted: true,
        fObfuscated: false,
        fWhichTblStm: fWhichTblStm,
        fExtChar: fExtChar,
        fcMin: 0,
        fcMac: 0,
        ccpText: 0,
        ccpFtn: 0,
        ccpHdd: 0,
        ccpAtn: 0,
        ccpEdn: 0,
        ccpTxbx: 0,
        ccpHdrTxbx: 0,
        pairs: const [],
      );
    }
    final lid = u16(6);
    final fcMin = u32(24);
    final fcMac = u32(28);

    // csw, FibRgW97 (csw words), cslw, FibRgLw97 (cslw dwords), cbRgFcLcb.
    var pos = 32;
    final csw = u16(pos);
    pos += 2 + csw * 2;
    if (csw < 14 || pos + 2 > word.length) throw _short();
    final cslw = u16(pos);
    final lwStart = pos + 2;
    pos = lwStart + cslw * 4;
    if (cslw < 22 || pos + 2 > word.length) throw _short();
    int lw(int i) => i32(lwStart + i * 4);
    final ccpText = lw(3);
    final ccpFtn = lw(4);
    final ccpHdd = lw(5);
    final ccpAtn = lw(7);
    final ccpEdn = lw(8);
    final ccpTxbx = lw(9);
    final ccpHdrTxbx = lw(10);
    for (final v in [
      ccpText,
      ccpFtn,
      ccpHdd,
      ccpAtn,
      ccpEdn,
      ccpTxbx,
      ccpHdrTxbx,
    ]) {
      if (v < 0) {
        throw const CorruptDocumentError('Negative story length in the FIB.');
      }
    }
    final cbRgFcLcb = u16(pos);
    final pairStart = pos + 2;
    final avail = (word.length - pairStart) ~/ 8;
    final count = cbRgFcLcb < avail ? cbRgFcLcb : avail;
    if (count < FibPair.clx + 1) throw _short();
    final pairs = <FcLcb>[
      for (var i = 0; i < count; i++)
        FcLcb(u32(pairStart + i * 8), u32(pairStart + i * 8 + 4)),
    ];
    return Fib(
      nFib: nFib,
      lid: lid,
      fComplex: fComplex,
      fEncrypted: fEncrypted,
      fObfuscated: fObfuscated,
      fWhichTblStm: fWhichTblStm,
      fExtChar: fExtChar,
      fcMin: fcMin,
      fcMac: fcMac,
      ccpText: ccpText,
      ccpFtn: ccpFtn,
      ccpHdd: ccpHdd,
      ccpAtn: ccpAtn,
      ccpEdn: ccpEdn,
      ccpTxbx: ccpTxbx,
      ccpHdrTxbx: ccpHdrTxbx,
      pairs: pairs,
    );
  }

  static CorruptDocumentError _short() =>
      const CorruptDocumentError('The FIB is truncated.');
}
