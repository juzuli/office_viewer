import 'dart:typed_data';

import '../objects.dart';
import 'flate.dart';
import 'simple_filters.dart';

/// Resolves indirect references (see `PdfFile.resolve`).
typedef Resolver = PdfObject Function(PdfObject? o);

/// The result of running a stream's filter chain.
final class DecodedStream {
  const DecodedStream(this.bytes, this.pendingFilter, this.pendingParams);

  final Uint8List bytes;

  /// Name of the first filter that was not applied (an image codec such as
  /// `DCTDecode`), or null when the data is fully decoded.
  final String? pendingFilter;
  final PdfDict? pendingParams;
}

String _canonical(String n) => switch (n) {
  'Fl' => 'FlateDecode',
  'LZW' => 'LZWDecode',
  'AHx' => 'ASCIIHexDecode',
  'A85' => 'ASCII85Decode',
  'RL' => 'RunLengthDecode',
  'CCF' => 'CCITTFaxDecode',
  'DCT' => 'DCTDecode',
  _ => n,
};

/// Reads the `/Filter` (+ `/DecodeParms`) entries of [dict] as parallel lists.
({List<String> filters, List<PdfDict?> params}) filterChain(
  PdfDict dict,
  Resolver resolve,
) {
  final f = resolve(dict['Filter'] ?? dict['F']);
  final p = resolve(dict['DecodeParms'] ?? dict['DP']);
  final names = <String>[];
  final params = <PdfDict?>[];
  if (f is PdfName) {
    names.add(_canonical(f.value));
    final pd = p is PdfArray ? resolve(p.items.isEmpty ? null : p.items[0]) : p;
    params.add(pd is PdfDict ? pd : null);
  } else if (f is PdfArray) {
    for (var i = 0; i < f.items.length; i++) {
      final n = resolve(f.items[i]);
      if (n is! PdfName) continue;
      names.add(_canonical(n.value));
      PdfObject? pd;
      if (p is PdfArray && i < p.items.length) {
        pd = resolve(p.items[i]);
      } else if (p is PdfDict && f.items.length == 1) {
        pd = p;
      }
      params.add(pd is PdfDict ? pd : null);
    }
  }
  return (filters: names, params: params);
}

int _int(Resolver r, PdfDict? d, String k, int def) {
  final v = d == null ? null : r(d[k]);
  return v is PdfNum ? v.intValue : def;
}

/// Runs the filter chain of [s]. Image codecs stop the chain (their name is
/// reported in [DecodedStream.pendingFilter]). Corrupt data never throws
/// except for [PdfLimitException].
DecodedStream decodeStream(
  PdfStream s,
  Resolver resolve, {
  PdfLimits limits = PdfLimits.defaults,
  Uint8List? input,
}) {
  var data = input ?? s.decryptedRaw;
  final chain = filterChain(s.dict, resolve);
  for (var i = 0; i < chain.filters.length; i++) {
    final name = chain.filters[i];
    final parms = chain.params[i];
    switch (name) {
      case 'FlateDecode':
        data = inflate(data, maxBytes: limits.maxStreamBytes);
        data = _predict(data, parms, resolve);
      case 'LZWDecode':
        data = lzwDecode(
          data,
          earlyChange: _int(resolve, parms, 'EarlyChange', 1),
          maxBytes: limits.maxStreamBytes,
        );
        data = _predict(data, parms, resolve);
      case 'ASCIIHexDecode':
        data = asciiHexDecode(data);
      case 'ASCII85Decode':
        data = ascii85Decode(data);
      case 'RunLengthDecode':
        data = runLengthDecode(data, maxBytes: limits.maxStreamBytes);
      case 'Crypt':
        break; // handled by the security layer
      default:
        return DecodedStream(data, name, parms);
    }
  }
  return DecodedStream(data, null, null);
}

Uint8List _predict(Uint8List data, PdfDict? parms, Resolver r) {
  final predictor = _int(r, parms, 'Predictor', 1);
  if (predictor < 2) return data;
  return applyPredictor(
    data,
    predictor: predictor,
    colors: _int(r, parms, 'Colors', 1),
    bitsPerComponent: _int(r, parms, 'BitsPerComponent', 8),
    columns: _int(r, parms, 'Columns', 1),
  );
}
