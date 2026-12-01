// Converts a legacy .ppt to PPTX with Office Oxide and dumps the structure the
// pure-Dart PPT reader is compared against (slide count, per-slide text
// paragraphs and shape counts) as JSON.
//
//   dart run bin/dump_ppt.dart <input.ppt> [output.json]
//
// Without an output path the JSON goes to stdout. The expected files under
// `test/fixtures/legacy/expected/` are produced by
// `regenerate_ppt_expected.sh`.
//
// Needs the native library (committed macOS arm64 prebuild, or
// OFFICE_OXIDE_LIB).
import 'dart:convert';
import 'dart:io';

import 'package:office_oxide_oracle/office_oxide_oracle.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.length > 2) {
    stderr.writeln('usage: dart run bin/dump_ppt.dart <in.ppt> [out.json]');
    exit(64);
  }
  final input = File(args[0]);
  if (!input.existsSync()) {
    stderr.writeln('${input.path}: no such file');
    exit(66);
  }
  try {
    final pptx = await LegacyConverter().convert(
      await input.readAsBytes(),
      LegacyFormat.ppt,
    );
    final json = const JsonEncoder.withIndent('  ').convert(dumpPptx(pptx));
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
