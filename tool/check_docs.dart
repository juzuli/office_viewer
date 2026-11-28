// Docs drift check. Run from the repo root:
//
//   dart run tool/check_docs.dart
//
// Fails (exit 1) when README.md disagrees with the code about:
//   * which formats exist (`OfficeFormat` in lib/src/format.dart),
//   * which formats each engine claims (`supports()` of the three engines),
//   * engine ids / package names mentioned in the Engines table,
//   * the registration order (PDF -> Convert -> Dart),
//   * the Dart SDK floor in the Requirements table.
//
// It is deliberately simple: text/regex based, no analyzer, no Flutter, no
// network, and deterministic. Add a check here when a doc claim drifts.

import 'dart:io';

final _errors = <String>[];

void _fail(String message) => _errors.add(message);

String _read(String path) {
  final f = File(path);
  if (!f.existsSync()) {
    _fail('missing file: $path');
    return '';
  }
  return f.readAsStringSync();
}

Set<String> _formatNames(String src) {
  final m = RegExp(r'enum OfficeFormat \{([^;]*);').firstMatch(src);
  if (m == null) {
    _fail('lib/src/format.dart: could not find `enum OfficeFormat`');
    return {};
  }
  return m
      .group(1)!
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toSet();
}

Set<String> _formatsIn(String src) =>
    RegExp(r'OfficeFormat\.([a-z]+)')
        .allMatches(src)
        .map((m) => m.group(1)!)
        .toSet();

/// Text of `bool supports(OfficeFormat format) { ... }` up to its closing
/// brace at the same indentation.
String _supportsBody(String src, String file) {
  final m = RegExp(
    r'bool supports\(OfficeFormat format\)\s*\{(.*?)\n  \}',
    dotAll: true,
  ).firstMatch(src);
  if (m == null) {
    _fail('$file: could not find supports()');
    return '';
  }
  return m.group(1)!;
}

class _Engine {
  _Engine(this.package, this.id, this.formats);
  final String package;
  final String id;
  final Set<String> formats;
}

_Engine? _loadEngine({
  required String package,
  required String file,
  required String idFile,
  Set<String> Function(String supportsBody, String pkgDir)? resolve,
}) {
  final dir = 'packages/$package';
  final src = _read('$dir/$file');
  final idSrc = idFile == file ? src : _read('$dir/$idFile');
  final id = RegExp(r"String get id => '([^']+)';").firstMatch(idSrc)?.group(1);
  if (id == null) {
    _fail('$dir/$idFile: could not find `String get id`');
    return null;
  }
  final body = _supportsBody(src, '$dir/$file');
  final formats = resolve != null ? resolve(body, dir) : _formatsIn(body);
  formats.remove('unknown');
  return _Engine(package, id, formats);
}

/// "docx/xlsx/pptx" or "pdf" -> {docx, xlsx, pptx}.
Set<String> _splitFormats(String cell) => cell
    .replaceAll('`', '')
    .split(RegExp(r'[/,\s]+'))
    .map((e) => e.trim().toLowerCase())
    .where((e) => e.isNotEmpty)
    .toSet();

void main() {
  final root = Directory.current;
  if (!File('${root.path}/pubspec.yaml').existsSync() ||
      !File('${root.path}/README.md').existsSync()) {
    stderr.writeln('Run from the repo root: dart run tool/check_docs.dart');
    exit(2);
  }

  final readme = _read('README.md');
  final formats = _formatNames(_read('lib/src/format.dart'));

  final engines = <_Engine>[
    ?_loadEngine(
      package: 'office_viewer_engine_pdf',
      file: 'lib/src/engine.dart',
      idFile: 'lib/src/engine.dart',
    ),
    ?_loadEngine(
      package: 'office_viewer_engine_convert',
      file: 'lib/src/convert_office_engine.dart',
      idFile: 'lib/src/convert_office_engine.dart',
      // Convert delegates to LegacyConverter.targetFormats (the map keys).
      resolve: (body, dir) {
        final conv = _read('$dir/lib/src/legacy_converter.dart');
        final m = RegExp(
          r'targetFormats\s*=\s*\{(.*?)\};',
          dotAll: true,
        ).firstMatch(conv);
        if (m == null) {
          _fail('$dir/lib/src/legacy_converter.dart: no targetFormats map');
          return <String>{};
        }
        return RegExp(r'OfficeFormat\.([a-z]+)\s*:')
            .allMatches(m.group(1)!)
            .map((x) => x.group(1)!)
            .toSet();
      },
    ),
    ?_loadEngine(
      package: 'office_viewer_engine_dart',
      file: 'lib/src/engine/dart_office_engine.dart',
      idFile: 'lib/src/engine/dart_office_engine.dart',
    ),
  ];

  final supported = <String>{for (final e in engines) ...e.formats};

  // Sanity: engines only claim formats that exist.
  for (final e in engines) {
    for (final f in e.formats) {
      if (!formats.contains(f)) {
        _fail('${e.package}: supports() claims unknown format `$f`');
      }
    }
  }

  // --- Engines table -------------------------------------------------------
  // | `office_viewer_engine_pdf` | pdf | notes |
  final tableRows = RegExp(
    r'^\|\s*`(office_viewer_engine_[a-z]+)`\s*\|\s*([^|]+?)\s*\|',
    multiLine: true,
  ).allMatches(readme);
  final seenPackages = <String>{};
  for (final row in tableRows) {
    final pkg = row.group(1)!;
    seenPackages.add(pkg);
    final engine = engines.where((e) => e.package == pkg).firstOrNull;
    if (engine == null) {
      _fail('README Engines table lists unknown package `$pkg`');
      continue;
    }
    final doc = _splitFormats(row.group(2)!);
    if (doc.length != engine.formats.length ||
        !doc.containsAll(engine.formats)) {
      _fail(
        'README Engines table: `$pkg` lists ${doc.toList()..sort()} but '
        'supports() claims ${engine.formats.toList()..sort()}',
      );
    }
  }
  for (final e in engines) {
    if (!seenPackages.contains(e.package)) {
      _fail('README Engines table is missing `${e.package}`');
    }
    if (!readme.contains('pub.dev/packages/${e.package}')) {
      _fail('README has no pub.dev link for `${e.package}`');
    }
  }

  // Every package directory is an engine we know about.
  final pkgDir = Directory('packages');
  if (pkgDir.existsSync()) {
    for (final d in pkgDir.listSync().whereType<Directory>()) {
      final name = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!engines.any((e) => e.package == name)) {
        _fail('packages/$name has no engine entry in tool/check_docs.dart');
      }
    }
  }

  // --- Support matrix ------------------------------------------------------
  // | **PDF** | ✓ | ✓ |   and   | **Word (DOCX)** | ✓ | ✓ |
  final matrixExts = <String>{};
  for (final m in RegExp(
    r'^\|\s*\*\*(?:[^*]*\(([A-Z]+)\)|([A-Z]+))\*\*\s*\|',
    multiLine: true,
  ).allMatches(readme)) {
    matrixExts.add((m.group(1) ?? m.group(2)!).toLowerCase());
  }
  for (final ext in matrixExts) {
    if (!formats.contains(ext)) {
      _fail('README support matrix mentions `$ext`, not an OfficeFormat');
    } else if (!supported.contains(ext)) {
      _fail('README support matrix mentions `$ext`, but no engine supports it');
    }
  }
  for (final f in supported) {
    if (!matrixExts.contains(f)) {
      _fail('README support matrix is missing `$f` (an engine supports it)');
    }
  }

  // Formats README lists as unsupported must really be unsupported.
  final limitation = RegExp(r'\*\*OpenDocument / plain text\*\*\s*\(([^)]*)\)')
      .firstMatch(readme);
  if (limitation != null) {
    for (final f in _splitFormats(limitation.group(1)!)) {
      if (supported.contains(f)) {
        _fail('README lists `$f` as unsupported but an engine claims it');
      }
    }
  }

  // --- Registry order ------------------------------------------------------
  // Canonical order is the order engines must be registered in.
  const canonical = ['pdf', 'convert', 'dart'];
  final ids = engines.map((e) => e.id).toList();
  for (final id in canonical) {
    if (!ids.contains(id)) _fail('expected an engine with id `$id`');
  }
  // Prose: "PDF -> Convert (optional) -> Dart" (any arrow style).
  final prose = RegExp(
    r'\b(PDF|Convert|Dart)\b(?:\s*\(optional\))?\s*(?:→|->)\s*'
    r'\b(PDF|Convert|Dart)\b(?:\s*\(optional\))?'
    r'(?:\s*(?:→|->)\s*\b(PDF|Convert|Dart)\b)?',
  );
  var proseCount = 0;
  for (final m in prose.allMatches(readme)) {
    final seq = [
      for (var i = 1; i <= 3; i++)
        if (m.group(i) != null) m.group(i)!.toLowerCase(),
    ];
    // Only full or partial sequences that keep the canonical relative order.
    final idx = seq.map(canonical.indexOf).toList();
    final sorted = [...idx]..sort();
    if (idx.contains(-1) || idx.join() != sorted.join()) {
      _fail(
        'README registry order `${m.group(0)}` is not PDF → Convert → Dart',
      );
    }
    proseCount++;
  }
  if (proseCount == 0) {
    _fail('README no longer states the registry order (PDF → Convert → Dart)');
  }
  // Code: ..register(PdfOfficeEngine()) ..register(ConvertOfficeEngine()) ...
  // Every code block that registers 2+ engines must keep canonical order.
  for (final block in RegExp(
    r'```dart(.*?)```',
    dotAll: true,
  ).allMatches(readme)) {
    final regs = RegExp(r'\.register\((Pdf|Convert|Dart)OfficeEngine\(')
        .allMatches(block.group(1)!)
        .map((m) => m.group(1)!.toLowerCase())
        .toList();
    if (regs.length < 2) continue;
    final idx = regs.map(canonical.indexOf).toList();
    final sorted = [...idx]..sort();
    if (idx.join() != sorted.join()) {
      _fail(
        'README code registers engines as $regs, expected $canonical order',
      );
    }
  }

  // --- Dart SDK floor ------------------------------------------------------
  final sdk = RegExp(r'''sdk:\s*["']?>=([0-9.]+)''')
      .firstMatch(_read('pubspec.yaml'))
      ?.group(1);
  final readmeDart = RegExp(
    r'^\|\s*Dart\s*\|\s*`>=([0-9.]+)',
    multiLine: true,
  ).firstMatch(readme)?.group(1);
  if (sdk == null) {
    _fail('pubspec.yaml: no sdk floor found');
  } else if (readmeDart != sdk) {
    _fail('README Requirements Dart floor `$readmeDart` != pubspec `$sdk`');
  }

  if (_errors.isEmpty) {
    stdout.writeln(
      'docs OK: ${engines.length} engines, formats {${(supported.toList()..sort()).join(', ')}}, '
      'registry order ${canonical.join(' -> ')}',
    );
    return;
  }
  stderr.writeln('Docs drift found:');
  for (final e in _errors) {
    stderr.writeln('  - $e');
  }
  exit(1);
}
