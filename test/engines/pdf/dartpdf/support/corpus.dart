import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const String corpusDir = 'test/fixtures/pdf/corpus';

/// The reference dump produced by `tool/oracle/pdf/dump_pdfkit.swift`.
Map<String, dynamic> loadExpected() =>
    jsonDecode(File('$corpusDir/expected.json').readAsStringSync())
        as Map<String, dynamic>;

/// User passwords of every encrypted fixture: `passwords.json` (Quartz and
/// PDFKit files) merged with the user passwords of `enc_passwords.json`.
Map<String, String> loadPasswords() {
  final out = (jsonDecode(
    File('$corpusDir/passwords.json').readAsStringSync(),
  ) as Map).cast<String, String>();
  final enc = jsonDecode(
    File('$corpusDir/enc_passwords.json').readAsStringSync(),
  ) as Map;
  for (final e in enc.entries) {
    final user = (e.value as Map)['user'] as String;
    if (user.isNotEmpty) out[e.key as String] = user;
  }
  return out;
}

Uint8List readCorpus(String name) =>
    Uint8List.fromList(File('$corpusDir/$name').readAsBytesSync());

/// Fixtures the Dart layer must refuse (public-key and unknown handlers).
const unsupportedEncryption = {'enc_pubsec.pdf', 'enc_unknown_handler.pdf'};

/// Files PDFKit could open (and unlock) and the Dart layer supports.
List<String> expectedFiles(Map<String, dynamic> expected) => [
  for (final e in expected.entries)
    if ((e.value as Map)['error'] == null &&
        !unsupportedEncryption.contains(e.key))
      e.key,
];

bool _isWhite(int c) =>
    c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0xA0 || c == 0x0C;

/// Non-whitespace UTF-16 units of [s] with their offsets, ligatures expanded.
({List<int> units, List<int> offsets}) significant(String s) {
  final units = <int>[];
  final offsets = <int>[];
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (_isWhite(c)) continue;
    if (c >= 0xFB00 && c <= 0xFB06) {
      const exp = {
        0xFB00: 'ff',
        0xFB01: 'fi',
        0xFB02: 'fl',
        0xFB03: 'ffi',
        0xFB04: 'ffl',
        0xFB05: 'st',
        0xFB06: 'st',
      };
      for (final u in exp[c]!.codeUnits) {
        units.add(u);
        offsets.add(i);
      }
      continue;
    }
    units.add(c);
    offsets.add(i);
  }
  return (units: units, offsets: offsets);
}

/// Greedy alignment of two unit sequences with local resynchronisation.
/// Returns matched index pairs `(refIndex, oursIndex)`.
List<(int, int)> align(List<int> ref, List<int> ours) {
  final out = <(int, int)>[];
  var i = 0, j = 0;
  const window = 64;
  while (i < ref.length && j < ours.length) {
    if (ref[i] == ours[j]) {
      out.add((i, j));
      i++;
      j++;
      continue;
    }
    // Look ahead in both for the nearest resync point.
    var bestI = -1, bestJ = -1, bestCost = 1 << 30;
    for (var d = 1; d <= window; d++) {
      // skip d units in ours
      if (j + d < ours.length && ours[j + d] == ref[i] && d < bestCost) {
        bestI = i;
        bestJ = j + d;
        bestCost = d;
      }
      if (i + d < ref.length && ref[i + d] == ours[j] && d < bestCost) {
        bestI = i + d;
        bestJ = j;
        bestCost = d;
      }
      if (bestCost <= d) break;
    }
    if (bestI < 0) {
      i++;
      j++;
    } else {
      i = bestI;
      j = bestJ;
    }
  }
  return out;
}

/// Fraction of [ref] units also present in [ours] (multiset intersection).
double multisetRecall(List<int> ref, List<int> ours) {
  if (ref.isEmpty) return 1;
  final counts = <int, int>{};
  for (final u in ours) {
    counts[u] = (counts[u] ?? 0) + 1;
  }
  var hit = 0;
  for (final u in ref) {
    final c = counts[u] ?? 0;
    if (c > 0) {
      hit++;
      counts[u] = c - 1;
    }
  }
  return hit / ref.length;
}

double iou(
  double al,
  double at,
  double ar,
  double ab,
  double bl,
  double bt,
  double br,
  double bb,
) {
  final il = al > bl ? al : bl;
  final it = at > bt ? at : bt;
  final ir = ar < br ? ar : br;
  final ib = ab < bb ? ab : bb;
  final iw = ir - il, ih = ib - it;
  final inter = (iw > 0 && ih > 0) ? iw * ih : 0.0;
  final ua = (ar - al) * (ab - at) + (br - bl) * (bb - bt) - inter;
  if (ua <= 0) return 0;
  return inter / ua;
}
