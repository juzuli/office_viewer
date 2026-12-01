import 'dart:typed_data';

import 'fib.dart';
import 'hdd.dart';

/// One footnote or endnote: the CP of its reference mark in the main text,
/// whether it is auto-numbered and the CP range of its text.
class NoteRef {
  const NoteRef({required this.refCp, required this.auto, required this.text});

  final int refCp;

  /// `FRD.nAuto` non-zero: the mark is a generated number; otherwise the
  /// author typed a custom mark that is the reference character itself.
  final bool auto;

  /// Absolute CP range of the note text (relative to the sub-document start
  /// plus [storyStart] at parse time).
  final CpRange text;
}

/// Footnotes (`PlcffndRef` / `PlcffndTxt`) and endnotes (`PlcfendRef` /
/// `PlcfendTxt`): `FRD` flags at the reference CPs, and the text boundaries in
/// the footnote/endnote sub-document.
List<NoteRef> parseNotes(
  Uint8List table,
  FcLcb ref,
  FcLcb txt, {
  required int storyStart,
  required int storyLength,
}) {
  if (ref.lcb < 4 || txt.lcb < 4) return const [];
  if (ref.fc + ref.lcb > table.length || txt.fc + txt.lcb > table.length) {
    return const [];
  }
  final d = ByteData.sublistView(table);
  final n = (ref.lcb - 4) ~/ 6;
  final dataBase = ref.fc + (n + 1) * 4;
  final txtCount = txt.lcb ~/ 4;
  final out = <NoteRef>[];
  for (var i = 0; i < n; i++) {
    if (i + 1 >= txtCount) break;
    final refCp = d.getUint32(ref.fc + i * 4, Endian.little);
    final nAuto = d.getInt16(dataBase + i * 2, Endian.little);
    var a = d.getUint32(txt.fc + i * 4, Endian.little);
    var b = d.getUint32(txt.fc + (i + 1) * 4, Endian.little);
    if (a > storyLength) continue;
    if (b > storyLength) b = storyLength;
    if (b < a) b = a;
    out.add(
      NoteRef(
        refCp: refCp,
        auto: nAuto != 0,
        text: CpRange(storyStart + a, storyStart + b),
      ),
    );
  }
  return out;
}
