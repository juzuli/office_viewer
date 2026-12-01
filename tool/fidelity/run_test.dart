// Fidelity scoreboard runner. Use the wrapper `tool/fidelity/fidelity.sh`;
// this file is the `flutter test` entry it drives (dart:ui is needed).
//
// Environment:
//   FIDELITY_MODE    check (default) | update | refresh | dump
//   FIDELITY_FILTER  only entries whose name contains this substring
//
// check    scores the corpus against the committed references, prints the
//          scoreboard and the change against baseline.json.
// update   as check, then rewrites tool/fidelity/baseline.json and the
//          scoreboard section of docs/fidelity.md.
// refresh  re-creates the frozen references of the selected entries (Quick
//          Look snapshots on macOS, engine renders for `self`).
// dump     writes build/fidelity/<name>.render.png and .ref.png to eyeball.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'fidelity.dart';

const _marker = '<!-- scoreboard:begin -->';
const _markerEnd = '<!-- scoreboard:end -->';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mode = Platform.environment['FIDELITY_MODE'] ?? 'check';
  final filter = Platform.environment['FIDELITY_FILTER'] ?? '';
  final entries = [
    for (final e in loadCorpus())
      if (filter.isEmpty || e.name.contains(filter)) e,
  ];

  test('fidelity $mode (${entries.length} files)', () async {
    if (mode == 'refresh') {
      for (final e in entries) {
        final ok = await refreshReference(e);
        // ignore: avoid_print
        print('${ok ? 'refreshed' : 'FAILED   '} ${e.refPath}');
      }
      return;
    }
    if (mode == 'dump') {
      // Writes the engine render next to the reference for eyeballing.
      for (final e in entries) {
        final dir = Directory('build/fidelity')..createSync(recursive: true);
        File('${dir.path}/${e.name}.render.png')
            .writeAsBytesSync(await renderEntryPng(e));
        final ref = File(e.refPath);
        if (ref.existsSync()) ref.copySync('${dir.path}/${e.name}.ref.png');
        // ignore: avoid_print
        print('wrote ${dir.path}/${e.name}.render.png');
      }
      return;
    }
    final previous = loadBaseline();
    final results = <FidelityResult>[];
    for (final e in entries) {
      results.add(await scoreEntry(e));
    }
    final md = scoreboardMarkdown(results, previous);
    // ignore: avoid_print
    print(md);
    if (mode == 'update') {
      final all = filter.isEmpty
          ? results
          : [
              ...results,
              for (final e in loadCorpus())
                if (!e.name.contains(filter)) await scoreEntry(e),
            ];
      File('tool/fidelity/baseline.json').writeAsStringSync(baselineJson(all));
      final full = filter.isEmpty ? md : scoreboardMarkdown(all, previous);
      final doc = File('docs/fidelity.md');
      final text = doc.readAsStringSync();
      final a = text.indexOf(_marker);
      final z = text.indexOf(_markerEnd);
      doc.writeAsStringSync(
        '${text.substring(0, a + _marker.length)}\n$full\n${text.substring(z)}',
      );
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
