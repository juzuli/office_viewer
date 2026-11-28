// Converts a legacy .xls to XLSX with Office Oxide and dumps the structure the
// pure-Dart XLS reader is compared against (sheet names, typed cell values
// with number formats, merged ranges) as JSON.
//
//   dart run bin/dump_xls.dart <input.xls> [output.json]
//
// Without an output path the JSON goes to stdout. The expected files under
// `test/fixtures/legacy/expected/` were produced with:
//
//   dart run bin/dump_xls.dart ../../../test/fixtures/legacy/sample.xls \
//     ../../../test/fixtures/legacy/expected/sample.xls.json
//
// Needs the native library (committed macOS arm64 prebuild, or
// OFFICE_OXIDE_LIB).
import 'dart:convert';
import 'dart:io';

import 'package:office_oxide_oracle/office_oxide_oracle.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.length > 2) {
    stderr.writeln('usage: dart run bin/dump_xls.dart <in.xls> [out.json]');
    exit(64);
  }
  final input = File(args[0]);
  if (!input.existsSync()) {
    stderr.writeln('${input.path}: no such file');
    exit(66);
  }
  try {
    final xlsx = await LegacyConverter().convert(
      await input.readAsBytes(),
      LegacyFormat.xls,
    );
    final json = const JsonEncoder.withIndent('  ').convert(dumpXlsx(xlsx));
    if (args.length == 2) {
      await File(args[1]).writeAsString('$json\n');
      stdout.writeln('${input.path} -> ${args[1]}');
    } else {
      stdout.writeln(json);
    }
  } on LegacyConvertException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  } on StateError catch (e) {
    stderr.writeln(e);
    exit(69);
  }
}
