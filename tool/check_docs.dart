// Docs drift check. Run from the repo root:
//
//   dart run tool/check_docs.dart
//
// Fails (exit 1) when README.md disagrees with the code about:
//   * which formats exist (`OfficeFormat` in lib/src/format.dart),
//   * which formats each built-in engine claims (`formats` of the engines
//     listed in lib/src/engines/defaults.dart),
//   * engine class names in the README Engines table,
//   * the built-in registration order (PDF -> Office),
//   * the support matrix and the "not supported yet" lines,
//   * the Dart SDK floor in the Requirements table,
//   * the pubspec description length (pub.dev wants 60-180 characters),
//   * leftovers of the old multi-package layout (packages/, engine packages).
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

/// The enum value names of `enum OfficeFormat` (enhanced enum: each value may
/// carry constructor arguments, so values are the identifiers that start an
/// entry, found by depth-0 commas).
Set<String> _formatNames(String src) {
  final start = src.indexOf('enum OfficeFormat');
  if (start < 0) {
    _fail('lib/src/format.dart: could not find `enum OfficeFormat`');
    return {};
  }
  final open = src.indexOf('{', start);
  final names = <String>{};
  var depth = 0;
  var token = StringBuffer();
  var first = true;
  for (var i = open + 1; i < src.length; i++) {
    final c = src[i];
    if (c == '(' || c == '[') depth++;
    if (c == ')' || c == ']') depth--;
    if (depth == 0 && (c == ',' || c == ';')) {
      final name = RegExp(r'^\s*([a-z]+)')
          .firstMatch(token.toString())
          ?.group(1);
      if (name != null) names.add(name);
      token = StringBuffer();
      first = false;
      if (c == ';') break;
      continue;
    }
    token.write(c);
  }
  if (first) _fail('lib/src/format.dart: could not parse `enum OfficeFormat`');
  return names;
}

class _Engine {
  _Engine(this.className, this.id, this.formats);
  final String className;
  final String id;
  final Set<String> formats;
}

/// `PdfEngine(), OfficeSuiteEngine()` from builtInEngines(), in order.
List<String> _builtInClassNames(String defaultsSrc) {
  final m = RegExp(
    r'builtInEngines\(\)\s*=>\s*\[(.*?)\];',
    dotAll: true,
  ).firstMatch(defaultsSrc);
  if (m == null) {
    _fail('lib/src/engines/defaults.dart: no builtInEngines() list');
    return const [];
  }
  return RegExp(r'(\w+)\(\)')
      .allMatches(m.group(1)!)
      .map((x) => x.group(1)!)
      .toList();
}

_Engine? _loadEngine(String className, String sourcePath) {
  final src = _read(sourcePath);
  final id = RegExp(r"String get id => '([^']+)';").firstMatch(src)?.group(1);
  if (id == null) {
    _fail('$sourcePath: could not find `String get id`');
    return null;
  }
  final m = RegExp(
    r'Set<OfficeFormat> get formats\s*(?:=>|\{)\s*(?:return\s*)?(?:const\s*)?\{(.*?)\}',
    dotAll: true,
  ).firstMatch(src);
  if (m == null) {
    _fail('$sourcePath: could not find `Set<OfficeFormat> get formats`');
    return null;
  }
  final formats = RegExp(
    r'OfficeFormat\.([a-z]+)',
  ).allMatches(m.group(1)!).map((x) => x.group(1)!).toSet()..remove('unknown');
  return _Engine(className, id, formats);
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
  final pubspec = _read('pubspec.yaml');
  final formats = _formatNames(_read('lib/src/format.dart'));

  // --- Built-in engines ----------------------------------------------------
  const engineFiles = {
    'PdfEngine': 'lib/src/engines/pdf/pdf_engine.dart',
    'OfficeSuiteEngine': 'lib/src/engines/office/office_engine.dart',
  };
  final builtInNames = _builtInClassNames(
    _read('lib/src/engines/defaults.dart'),
  );
  final engines = <_Engine>[];
  for (final name in builtInNames) {
    final path = engineFiles[name];
    if (path == null) {
      _fail('tool/check_docs.dart does not know the built-in engine `$name`');
      continue;
    }
    final e = _loadEngine(name, path);
    if (e != null) engines.add(e);
  }
  final supported = <String>{for (final e in engines) ...e.formats};

  for (final e in engines) {
    for (final f in e.formats) {
      if (!formats.contains(f)) {
        _fail('${e.className}: formats claims unknown format `$f`');
      }
    }
  }

  // --- Engines table -------------------------------------------------------
  // | `PdfEngine` | pdf | notes |
  final seen = <String>{};
  for (final row in RegExp(
    r'^\|\s*`(\w+Engine)`\s*\|\s*([^|]+?)\s*\|',
    multiLine: true,
  ).allMatches(readme)) {
    final cls = row.group(1)!;
    seen.add(cls);
    final engine = engines.where((e) => e.className == cls).firstOrNull;
    if (engine == null) {
      _fail('README Engines table lists unknown engine `$cls`');
      continue;
    }
    final doc = _splitFormats(row.group(2)!);
    if (doc.length != engine.formats.length ||
        !doc.containsAll(engine.formats)) {
      _fail(
        'README Engines table: `$cls` lists ${doc.toList()..sort()} but '
        'formats claims ${engine.formats.toList()..sort()}',
      );
    }
  }
  for (final e in engines) {
    if (!seen.contains(e.className)) {
      _fail('README Engines table is missing `${e.className}`');
    }
  }

  // --- Support matrix ------------------------------------------------------
  // | **PDF** | ✓ | ✓ |   and   | **Word (DOCX)** | ✓ | ✓ |
  final matrixExts = <String>{};
  for (final m in RegExp(
    r'^\|\s*\*\*(?:[^*]*\(([A-Z]+)\)|(PDF))\*\*\s*\|',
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

  // Formats README lists as unsupported must really be unsupported. Every
  // Limitations bullet of the form `**Label** (FMT, FMT) ...` is checked, so
  // a format moving from unsupported to supported only needs its bullet
  // updated, not this tool.
  final limitationsStart = readme.indexOf('### Limitations');
  if (limitationsStart < 0) {
    _fail('README has no "### Limitations" section');
  } else {
    final nextHeading = readme.indexOf('\n#', limitationsStart + 1);
    final limitations = readme.substring(
      limitationsStart,
      nextHeading < 0 ? readme.length : nextHeading,
    );
    final bullets = RegExp(r'\*\*([^*]+)\*\*\s*\(([^)]*)\)');
    for (final m in bullets.allMatches(limitations)) {
      for (final f in _splitFormats(m.group(2)!)) {
        if (supported.contains(f)) {
          _fail(
            'README lists `$f` as unsupported (${m.group(1)}) but an engine '
            'claims it',
          );
        }
      }
    }
  }

  // --- Registry order ------------------------------------------------------
  const canonical = ['PdfEngine', 'OfficeSuiteEngine'];
  if (builtInNames.join(',') != canonical.join(',')) {
    _fail(
      'built-in engine order is $builtInNames, README documents '
      '${canonical.join(' -> ')}',
    );
  }
  if (!RegExp(r'PDF\s*(?:→|->)\s*Office').hasMatch(readme)) {
    _fail('README no longer states the built-in order (PDF → Office)');
  }

  // --- Install is one package ----------------------------------------------
  for (final stale in [
    'flutter pub add office_viewer_engine',
    'package:office_viewer_engine_',
    'PdfOfficeEngine',
    'DartOfficeEngine',
    'ConvertOfficeEngine',
  ]) {
    if (readme.contains(stale)) {
      _fail('README still mentions the old multi-package API (`$stale`)');
    }
  }
  if (Directory('packages').existsSync()) {
    _fail('packages/ still exists: the repo is one package now');
  }
  if (!readme.contains('flutter pub add office_viewer')) {
    _fail('README has no `flutter pub add office_viewer` install line');
  }

  // --- Dart SDK floor ------------------------------------------------------
  final sdk = RegExp(r'''sdk:\s*["']?(?:\^|>=)([0-9.]+)''')
      .firstMatch(pubspec)
      ?.group(1);
  final readmeDart = RegExp(
    r'^\|\s*Dart\s*\|\s*`(?:\^|>=)([0-9.]+)',
    multiLine: true,
  ).firstMatch(readme)?.group(1);
  if (sdk == null) {
    _fail('pubspec.yaml: no sdk floor found');
  } else if (readmeDart != sdk) {
    _fail('README Requirements Dart floor `$readmeDart` != pubspec `$sdk`');
  }

  // --- pubspec description -------------------------------------------------
  final description = RegExp(
    r'^description:\s*(.+)$',
    multiLine: true,
  ).firstMatch(pubspec)?.group(1)?.trim();
  if (description == null) {
    _fail('pubspec.yaml: no description');
  } else if (description.length < 60 || description.length > 180) {
    _fail(
      'pubspec.yaml description is ${description.length} characters; '
      'pub.dev wants 60-180',
    );
  }

  if (_errors.isEmpty) {
    stdout.writeln(
      'docs OK: ${engines.length} built-in engines '
      '(${builtInNames.join(' -> ')}), '
      'formats {${(supported.toList()..sort()).join(', ')}}',
    );
    return;
  }
  stderr.writeln('Docs drift found:');
  for (final e in _errors) {
    stderr.writeln('  - $e');
  }
  exit(1);
}
