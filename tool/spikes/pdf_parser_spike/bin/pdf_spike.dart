// Runs the spike parser over the corpus and compares with expected.json.
//   dart run bin/pdf_spike.dart <corpus_dir> [--runs 5]
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pdf_parser_spike/pdf_lite.dart';

void fuzz(List<File> files, int perFile) {
  // Deterministic mutation fuzz: truncation and random byte flips. Goal: no
  // exception other than PdfParseError (so the caller can fall back to
  // render-only), and no pathological run time.
  final rnd = _Lcg(42);
  var parsed = 0, graceful = 0, other = 0, total = 0;
  var maxMs = 0.0;
  final kinds = <String, int>{};
  for (final f in files) {
    final orig = f.readAsBytesSync();
    for (var i = 0; i < perFile; i++) {
      final b = Uint8List.fromList(orig);
      Uint8List input = b;
      if (i.isEven) {
        input = Uint8List.sublistView(
          b,
          0,
          (b.length * (0.5 + 0.5 * rnd.next())).floor(),
        );
      } else {
        for (var k = 0; k < 10; k++) {
          b[(rnd.next() * b.length).floor()] = (rnd.next() * 256).floor();
        }
      }
      total++;
      final sw = Stopwatch()..start();
      try {
        PdfLite.summarize(input);
        parsed++;
      } on PdfParseError {
        graceful++;
      } catch (e) {
        other++;
        kinds[e.runtimeType.toString()] =
            (kinds[e.runtimeType.toString()] ?? 0) + 1;
      }
      sw.stop();
      if (sw.elapsedMicroseconds / 1000 > maxMs)
        maxMs = sw.elapsedMicroseconds / 1000;
    }
  }
  stdout.writeln(
    'fuzz: $total mutated inputs: parsed $parsed, '
    'PdfParseError (graceful) $graceful, other exceptions $other $kinds; '
    'slowest ${maxMs.toStringAsFixed(1)} ms',
  );
}

class _Lcg {
  _Lcg(this.s);
  int s;
  double next() {
    s = (s * 1103515245 + 12345) & 0x7fffffff;
    return s / 0x80000000;
  }
}

void main(List<String> args) {
  final dir = Directory(args.isEmpty ? '../pdf_corpus' : args[0]);
  final runs = args.contains('--runs')
      ? int.parse(args[args.indexOf('--runs') + 1])
      : 5;
  final expected = jsonDecode(
    File('${dir.path}/expected.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final files =
      dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.pdf'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  if (args.contains('--fuzz')) {
    fuzz(files, 20);
    return;
  }
  var ok = 0, repaired = 0, totalBytes = 0;
  final times = <double>[];
  final failures = <String>[];
  stdout.writeln(
    '${'file'.padRight(38)} ${'size'.padLeft(8)} ${'pages'.padLeft(5)} '
    '${'ms'.padLeft(7)}  result',
  );
  for (final f in files) {
    final name = f.uri.pathSegments.last;
    final bytes = Uint8List.fromList(f.readAsBytesSync());
    final exp = expected[name] as Map<String, dynamic>?;
    PdfSummary? s;
    String? err;
    try {
      s = PdfLite.summarize(bytes); // warm-up + result
    } catch (e) {
      err = '$e';
    }
    var ms = double.nan;
    if (s != null) {
      final sw = Stopwatch()..start();
      for (var i = 0; i < runs; i++) {
        PdfLite.summarize(bytes);
      }
      sw.stop();
      ms = sw.elapsedMicroseconds / 1000 / runs;
    }
    String verdict;
    if (s == null) {
      verdict = 'FAIL: $err';
    } else if (exp == null) {
      verdict = 'no expectation';
    } else {
      final problems = <String>[];
      if (s.pages.length != exp['pages']) {
        problems.add('pages ${s.pages.length} != ${exp['pages']}');
      }
      final rots = (exp['rotations'] as List).cast<int>();
      final boxes = (exp['mediaBoxes'] as List)
          .map((b) => (b as List).map((x) => (x as num).toDouble()).toList())
          .toList();
      for (var i = 0; i < s.pages.length && i < rots.length; i++) {
        if (s.pages[i].rotation != rots[i]) {
          problems.add('rot[$i] ${s.pages[i].rotation} != ${rots[i]}');
        }
        for (var k = 0; k < 4; k++) {
          if ((s.pages[i].mediaBox[k] - boxes[i][k]).abs() > 0.01) {
            problems.add('box[$i] ${s.pages[i].mediaBox} != ${boxes[i]}');
            break;
          }
        }
        if (problems.length > 3) break;
      }
      if (s.encrypted != (exp['encrypted'] as bool)) {
        problems.add('encrypted ${s.encrypted} != ${exp['encrypted']}');
      }
      verdict = problems.isEmpty
          ? 'OK${s.repaired ? ' (repair)' : ''}${s.encrypted ? ' (encrypted)' : ''}'
          : 'MISMATCH ${problems.join('; ')}';
    }
    final pass = verdict.startsWith('OK');
    if (pass) {
      ok++;
      if (s!.repaired) repaired++;
      times.add(ms);
      totalBytes += bytes.length;
    } else {
      failures.add(name);
    }
    stdout.writeln(
      '${'${name.padRight(38)} ${bytes.length.toString().padLeft(8)} '
          '${(s?.pages.length ?? '-').toString().padLeft(5)} '
          '${ms.isNaN ? '-' : ms.toStringAsFixed(2)}'.padRight(0)}  $verdict',
    );
  }
  times.sort();
  double pct(double p) =>
      times.isEmpty ? double.nan : times[((times.length - 1) * p).round()];
  stdout.writeln('');
  stdout.writeln(
    'corpus: ${files.length} files; parsed correctly: $ok '
    '(${(100 * ok / files.length).toStringAsFixed(1)}%); of which via repair: $repaired',
  );
  stdout.writeln(
    'time per file (mean of $runs runs, successful files): '
    'median ${pct(0.5).toStringAsFixed(2)} ms, p95 ${pct(0.95).toStringAsFixed(2)} ms, '
    'max ${times.isEmpty ? "-" : times.last.toStringAsFixed(2)} ms; '
    '${(totalBytes / 1048576).toStringAsFixed(2)} MB total',
  );
  if (failures.isNotEmpty) stdout.writeln('failures: ${failures.join(", ")}');
  stdout.writeln(
    'threshold >= 95% => ${ok / files.length >= 0.95 ? "GO" : "NO-GO"}',
  );
}
