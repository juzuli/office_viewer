// Parity of the pure-Dart PPT reader against the dev-only Office Oxide oracle,
// and against an independent record scan of the same file.
//
// The oracle (tool/oracle/office_oxide) converts each fixture to PPTX; its JSON
// dump (slide count, per-slide text paragraphs, shape counts) is committed
// under test/fixtures/legacy/expected/, so this test needs no native library.
// Regenerate with tool/oracle/office_oxide/regenerate_ppt_expected.sh.
//
// Office Oxide's PowerPoint conversion is lossy, so the comparison is
// normalised (and each quirk is asserted, so a better oracle build shows up):
//
//   * Slide count: it emits one slide for sample.ppt (5 slides) and merges the
//     text of every later slide of the synthetic deck (hidden slides
//     included) into a second one; slides without text vanish (shapes_deck
//     has none). Its count is therefore compared as an upper bound, and the
//     real slide count is taken from an independent scan of the
//     SlideListWithText records.
//   * Text: it writes the master's sample text ("Click to edit Master ...")
//     as slide text for sample.ppt, repeats titles, adds `Slide N` labels and
//     `*` field markers, and double encodes non-ASCII text (UTF-8 read as
//     Latin-1). The comparison undoes the encoding, drops labels and markers,
//     splits at paragraph marks and compares unique paragraphs against the
//     text of the reader's slides and masters.
//   * Shapes: it only counts shapes that carry text, from slides it kept, so
//     shape and text-box counts are compared against an independent scan of
//     the OfficeArt records (one count per non-group shape of each slide
//     container), which must agree with the reader within 2%.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_records.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_model.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_records.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_text.dart';

String _fixMojibake(String s) {
  if (s.codeUnits.every((c) => c < 0x80)) return s;
  if (s.codeUnits.any((c) => c > 0xFF)) return s;
  try {
    return utf8.decode(latin1.encode(s));
  } on FormatException {
    return s;
  }
}

/// The oracle's paragraphs, normalised: mojibake undone, split at `\r`/`\n`,
/// `*` markers and `Slide N` labels dropped, unique.
Set<String> _oracleParagraphs(Map<String, Object?> oracle) {
  final out = <String>{};
  for (final s in (oracle['slides'] as List).cast<Map<String, Object?>>()) {
    for (final p in (s['paragraphs'] as List).cast<String>()) {
      for (final line in _fixMojibake(p).split(RegExp(r'[\r\n\u000B]'))) {
        final t = line.trim();
        if (t.isEmpty || t == '*' || RegExp(r'^Slide \d+$').hasMatch(t)) {
          continue;
        }
        out.add(t);
      }
    }
  }
  return out;
}

Set<String> _splitParagraphs(Iterable<String> texts) => {
  for (final t in texts)
    for (final line in t.split(RegExp(r'[\r\n\u000B]')))
      if (line.trim().isNotEmpty && line.trim() != '*') line.trim(),
};

/// Every paragraph of the reader's slides and masters.
Set<String> _ourParagraphs(PptPresentation ppt) {
  final texts = <String>[];
  void walk(List<PptShape> shapes) {
    for (final s in shapes) {
      for (final p in s.text?.paragraphs ?? const <PptParagraph>[]) {
        texts.add(p.text);
      }
      walk(s.children);
    }
  }

  for (final s in ppt.slides) {
    walk(s.shapes);
  }
  for (final m in ppt.masters) {
    walk(m.shapes);
  }
  return _splitParagraphs(texts);
}

/// Independent scan: the paragraphs of every text atom in the stream (slide
/// containers, the slide lists, masters), without the persist directory.
Set<String> _scannedParagraphs(Uint8List stream) {
  final texts = <String>[];
  void walk(List<OdRecord> records) {
    for (final r in records) {
      if (r.type == PptType.textCharsAtom || r.type == PptType.textBytesAtom) {
        texts.add(pptRecordText(r));
      } else if (r.isContainer) {
        walk(r.children);
      }
    }
  }

  walk(OdRecords.read(stream, 0, stream.length));
  return _splitParagraphs(texts);
}

/// Independent scan: slide persist atoms of the slide list (inst 0).
int _scannedSlideCount(Uint8List stream) {
  var n = 0;
  void walk(List<OdRecord> records) {
    for (final r in records) {
      if (r.type == PptType.slideListWithText && r.inst == 0) {
        n += r.childrenOfType(PptType.slidePersistAtom).length;
      } else if (r.type == PptType.document) {
        walk(r.children);
      }
    }
  }

  walk(OdRecords.read(stream, 0, stream.length));
  return n;
}

/// Independent scan: non-group, non-background shapes in each top-level slide
/// container, in stream order.
List<int> _scannedShapeCounts(Uint8List stream) {
  final out = <int>[];
  for (final r in OdRecords.read(stream, 0, stream.length)) {
    if (r.type != PptType.slide) continue;
    var n = 0;
    void walk(List<OdRecord> records) {
      for (final c in records) {
        if (c.type == OdType.spContainer) {
          final fsp = c.child(OdType.sp);
          if (fsp != null && fsp.length >= 8) {
            final flags = ByteData.sublistView(fsp.data)
                .getUint32(4, Endian.little);
            if (flags & (0x1 | 0x4 | 0x400) == 0) n++;
          }
        } else if (c.isContainer) {
          walk(c.children);
        }
      }
    }

    walk(r.children);
    out.add(n);
  }
  return out;
}

int _shapeCount(List<PptShape> shapes) => [
  for (final s in shapes)
    if (s.isGroup) _shapeCount(s.children) else 1,
].fold(0, (a, b) => a + b);

void main() {
  Map<String, Object?> expected(String name) =>
      jsonDecode(File('test/fixtures/legacy/expected/$name').readAsStringSync())
          as Map<String, Object?>;

  final fixtures = {
    'sample.ppt': ('test/fixtures/legacy/sample.ppt', 'sample.ppt.json'),
    'text_deck.ppt': (
      'test/fixtures/legacy/synthetic/text_deck.ppt',
      'synthetic_text_deck.ppt.json',
    ),
    'shapes_deck.ppt': (
      'test/fixtures/legacy/synthetic/shapes_deck.ppt',
      'synthetic_shapes_deck.ppt.json',
    ),
  };

  for (final e in fixtures.entries) {
    group(e.key, () {
      final bytes = File(e.value.$1).readAsBytesSync();
      final cfb = CfbReader.parse(bytes);
      final stream = cfb.readStream('PowerPoint Document')!;
      final ppt = PptReader().readFile(bytes);
      final oracle = expected(e.value.$2);
      final oracleSlides = (oracle['slides'] as List)
          .cast<Map<String, Object?>>();

      test('slide count: equals the record scan, bounds the oracle', () {
        final scanned = _scannedSlideCount(stream);
        // ignore: avoid_print
        print(
          '${e.key}: slides reader ${ppt.slides.length}, scan $scanned, '
          'oracle ${oracleSlides.length}',
        );
        expect(ppt.slides.length, scanned);
        // Oxide never reports more slides than there are (quirk: it drops or
        // merges slides).
        expect(oracleSlides.length, lessThanOrEqualTo(ppt.slides.length));
      });

      test('text: >= 99% of the oracle text is in the reader text', () {
        final theirs = _oracleParagraphs(oracle);
        final ours = _ourParagraphs(ppt);
        var total = 0, matched = 0;
        final missing = <String>[];
        for (final p in theirs) {
          total += p.length;
          if (ours.contains(p)) {
            matched += p.length;
          } else {
            missing.add(p);
          }
        }
        final pct = total == 0 ? 100.0 : 100 * matched / total;
        // ignore: avoid_print
        print(
          '${e.key}: oracle text ${theirs.length} paragraphs, $total chars, '
          '${pct.toStringAsFixed(1)}% found in the reader text '
          '(${ours.length} paragraphs)',
        );
        expect(missing, isEmpty);
        expect(pct, greaterThanOrEqualTo(99));
      });

      test('text: the reader finds >= 99% of the text a record scan finds', () {
        final scanned = _scannedParagraphs(stream);
        final ours = _ourParagraphs(ppt);
        var total = 0, matched = 0;
        for (final p in scanned) {
          total += p.length;
          if (ours.contains(p)) matched += p.length;
        }
        final pct = total == 0 ? 100.0 : 100 * matched / total;
        // ignore: avoid_print
        print(
          '${e.key}: scan ${scanned.length} paragraphs, $total chars, '
          '${pct.toStringAsFixed(1)}% in the reader text',
        );
        expect(pct, greaterThanOrEqualTo(99));
      });

      test('shapes: the reader agrees with the record scan within 2%', () {
        if (e.key == 'text_deck.ppt') {
          // Two edits leave a superseded copy of a slide in the stream.
          return;
        }
        final scanned = _scannedShapeCounts(stream);
        final ours = [for (final s in ppt.slides) _shapeCount(s.shapes)];
        // ignore: avoid_print
        print('${e.key}: shapes per slide reader $ours, scan $scanned');
        expect(ours.length, scanned.length);
        final a = ours.fold(0, (x, y) => x + y);
        final b = scanned.fold(0, (x, y) => x + y);
        expect((a - b).abs(), lessThanOrEqualTo((b * 0.02).ceil()));
      });

      test('oracle quirk: its shape counts cover only shapes with text', () {
        for (final s in oracleSlides) {
          expect(s['shapes'], s['textShapes'], reason: 'no empty shapes');
          expect(s['pictures'], 0, reason: 'it drops pictures');
        }
      });
    });
  }
}
