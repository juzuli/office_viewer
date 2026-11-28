// The fidelity scoreboard: renders page/slide/sheet 1 of every corpus file
// through the Office engine, compares it with a reference image and reports
// SSIM. See docs/fidelity.md for usage. Needs `dart:ui`, so it runs under
// `flutter test` (see run_test.dart).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart'
    show OfficeSuiteEngine;

import 'ssim.dart';

/// Pixel width every render and reference is compared at.
const int fidelityWidth = 600;

/// One corpus file.
class CorpusEntry {
  const CorpusEntry({
    required this.name,
    required this.path,
    required this.format,
    required this.reference,
  });

  /// Unique key, also the reference file name.
  final String name;

  /// Repository-relative path.
  final String path;

  /// `docx`, `doc`, `odt`, `xlsx`, `xls`, `ods`, `pptx`, `ppt`, `odp`.
  final String format;

  /// `quicklook` (a frozen macOS Quick Look snapshot of the file) or `self`
  /// (a frozen render of this engine: a regression ratchet, used where Quick
  /// Look cannot render the format or cannot show the feature).
  final String reference;

  String get refPath => 'tool/fidelity/refs/$reference/$name.png';
}

/// Parses `tool/fidelity/corpus.yaml` (a flat list of `key: value` maps).
List<CorpusEntry> loadCorpus([String path = 'tool/fidelity/corpus.yaml']) {
  final entries = <CorpusEntry>[];
  Map<String, String>? cur;
  void flush() {
    final c = cur;
    if (c == null) return;
    final p = c['path']!;
    final name =
        c['name'] ??
        p
            .replaceFirst(RegExp(r'^test/fixtures/'), '')
            .replaceAll(RegExp(r'[/.]'), '_');
    entries.add(
      CorpusEntry(
        name: name,
        path: p,
        format: c['format'] ?? p.split('.').last.toLowerCase(),
        reference: c['reference'] ?? 'self',
      ),
    );
    cur = null;
  }

  for (var line in File(path).readAsLinesSync()) {
    final hash = line.indexOf(' #');
    if (hash >= 0) line = line.substring(0, hash);
    if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
    var body = line.trim();
    if (body.startsWith('- ')) {
      flush();
      cur = {};
      body = body.substring(2);
    }
    final i = body.indexOf(':');
    if (i < 0 || cur == null) continue;
    cur![body.substring(0, i).trim()] = body.substring(i + 1).trim();
  }
  flush();
  return entries;
}

/// A scored corpus entry.
class FidelityResult {
  const FidelityResult(this.entry, this.similarity);
  final CorpusEntry entry;
  final Similarity similarity;
}

Future<GrayImage> _decode(Uint8List png, {int? width}) async {
  final codec = await ui.instantiateImageCodec(png, targetWidth: width);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  final data = await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  final gray = GrayImage.fromRgba(
    image.width,
    image.height,
    data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
  image.dispose();
  codec.dispose();
  return gray;
}

/// Renders part 0 (page 1, slide 1, the top-left of sheet 1) of [entry].
/// Returns the PNG bytes at [fidelityWidth] pixels wide.
Future<Uint8List> renderEntryPng(CorpusEntry entry) async {
  final bytes = File(entry.path).readAsBytesSync();
  final handle = await OfficeSuiteEngine().open(
    DocumentSource.bytes(bytes, fileName: entry.path.split('/').last),
  );
  try {
    final part = handle.parts.first;
    final scale = fidelityWidth / part.size.width;
    var h = part.size.height;
    // Sheets can be arbitrarily tall: compare an A4-shaped window.
    final maxH = part.size.width * 1.4142;
    if (entry.format.startsWith('xls') || entry.format == 'ods') {
      h = h > maxH ? maxH : h;
    }
    final tile = await handle.renderTile(
      TileRequest(
        partIndex: 0,
        region: ui.Rect.fromLTWH(0, 0, part.size.width, h),
        scale: scale,
      ),
    );
    final image = (tile as ImageTile).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    tile.dispose();
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    await handle.close();
  }
}

/// Re-encodes [png] at [fidelityWidth] wide (reference images are stored
/// small).
Future<Uint8List> normalizePng(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png, targetWidth: fidelityWidth);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  codec.dispose();
  return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// Produces the Quick Look snapshot of [entry]; null when Quick Look cannot
/// render it (non-macOS host, unsupported format, or it hung).
Future<Uint8List?> quickLookPng(CorpusEntry entry) async {
  if (!Platform.isMacOS) return null;
  final tmp = Directory.systemTemp.createTempSync('fidelity_ql');
  try {
    final out = '${tmp.path}/ref.png';
    final r = await Process.run('tool/fidelity/quicklook.sh', [
      entry.path,
      out,
      '1600',
      '30',
    ]);
    if (r.exitCode != 0 || !File(out).existsSync()) return null;
    return await normalizePng(File(out).readAsBytesSync());
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

/// Writes the frozen reference for [entry] (see [CorpusEntry.reference]).
/// Returns false when it could not be produced.
Future<bool> refreshReference(CorpusEntry entry) async {
  final Uint8List? png = entry.reference == 'quicklook'
      ? await quickLookPng(entry)
      : await renderEntryPng(entry);
  if (png == null) return false;
  final f = File(entry.refPath)..parent.createSync(recursive: true);
  f.writeAsBytesSync(png);
  return true;
}

/// Scores one entry against its committed reference.
Future<FidelityResult> scoreEntry(CorpusEntry entry) async {
  final ref = File(entry.refPath);
  if (!ref.existsSync()) {
    throw StateError(
      'Missing reference ${entry.refPath}: run '
      'tool/fidelity/fidelity.sh refresh ${entry.name}',
    );
  }
  final render = await _decode(await renderEntryPng(entry));
  final reference = await _decode(ref.readAsBytesSync(), width: fidelityWidth);
  return FidelityResult(entry, compareImages(render, reference));
}

/// `baseline.json`: `{ "entries": { name: {"ssim": .., "mad": ..} } }`.
Map<String, double> loadBaseline([
  String path = 'tool/fidelity/baseline.json',
]) {
  final f = File(path);
  if (!f.existsSync()) return {};
  final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  final entries = json['entries'] as Map<String, dynamic>;
  return {
    for (final e in entries.entries)
      e.key: ((e.value as Map<String, dynamic>)['ssim'] as num).toDouble(),
  };
}

String baselineJson(List<FidelityResult> results) {
  final entries = <String, Object>{
    for (final r in results)
      r.entry.name: {
        'format': r.entry.format,
        'reference': r.entry.reference,
        'ssim': double.parse(r.similarity.ssim.toStringAsFixed(4)),
        'mad': double.parse(r.similarity.meanAbsDiff.toStringAsFixed(4)),
      },
  };
  return '${const JsonEncoder.withIndent('  ').convert({'width': fidelityWidth, 'entries': entries})}\n';
}

/// The markdown scoreboard written to `docs/fidelity.md`.
String scoreboardMarkdown(
  List<FidelityResult> results,
  Map<String, double> previous,
) {
  final b = StringBuffer()
    ..writeln(
      '<!-- Generated by tool/fidelity/fidelity.sh update; do not edit. -->',
    )
    ..writeln()
    ..writeln('## Scoreboard')
    ..writeln()
    ..writeln(
      'SSIM is computed on the windows that hold ink in either image, after '
      'both are reduced to 200 px wide (1.0 = identical). `quicklook` rows compare with '
      'a frozen macOS Quick Look snapshot; `self` rows compare with a frozen '
      'render of this engine (a regression ratchet, not a measure of '
      'correctness).',
    )
    ..writeln()
    ..writeln('| File | Format | Reference | SSIM | Mean abs diff | Prev |')
    ..writeln('|---|---|---|---|---|---|');
  for (final r in results) {
    final prev = previous[r.entry.name];
    b.writeln(
      '| `${r.entry.path.replaceFirst('test/fixtures/', '')}` | '
      '${r.entry.format} | ${r.entry.reference} | '
      '${r.similarity.ssim.toStringAsFixed(3)} | '
      '${r.similarity.meanAbsDiff.toStringAsFixed(3)} | '
      '${prev == null ? '-' : prev.toStringAsFixed(3)} |',
    );
  }
  final byFormat = <String, List<FidelityResult>>{};
  for (final r in results) {
    (byFormat[r.entry.format] ??= []).add(r);
  }
  b
    ..writeln()
    ..writeln('| Format | Files | Mean SSIM | Quick Look mean |')
    ..writeln('|---|---|---|---|');
  for (final e in byFormat.entries) {
    double mean(Iterable<FidelityResult> rs) => rs.isEmpty
        ? double.nan
        : rs.map((r) => r.similarity.ssim).reduce((a, c) => a + c) / rs.length;
    final ql = e.value.where((r) => r.entry.reference == 'quicklook');
    b.writeln(
      '| ${e.key} | ${e.value.length} | ${mean(e.value).toStringAsFixed(3)} | '
      '${ql.isEmpty ? '-' : mean(ql).toStringAsFixed(3)} |',
    );
  }
  return b.toString();
}
