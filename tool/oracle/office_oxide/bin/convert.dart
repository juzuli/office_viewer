// Converts a legacy DOC/XLS/PPT file to OOXML with Office Oxide.
//
//   dart run bin/convert.dart <input.doc|xls|ppt> <output.docx|xlsx|pptx>
//
// Used to produce reference files for the legacy-reader parity tests (P5).
// Needs the native library: the committed macOS arm64 prebuild, or
// OFFICE_OXIDE_LIB=/path/to/liboffice_oxide.{dylib,so}.
import 'dart:io';

import 'package:office_oxide_oracle/office_oxide_oracle.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('usage: dart run bin/convert.dart <in> <out>');
    exit(64);
  }
  final input = File(args[0]);
  final output = File(args[1]);
  final format = LegacyFormat.fromName(input.path);
  if (format == null) {
    stderr.writeln('${input.path}: expected a .doc, .xls or .ppt file');
    exit(64);
  }
  if (!input.existsSync()) {
    stderr.writeln('${input.path}: no such file');
    exit(66);
  }
  try {
    final bytes = await LegacyConverter().convert(
      await input.readAsBytes(),
      format,
    );
    await output.writeAsBytes(bytes);
    stdout.writeln('${input.path} -> ${output.path} (${bytes.length} bytes)');
  } on LegacyConvertException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  } on StateError catch (e) {
    stderr.writeln(e);
    exit(69);
  }
}
