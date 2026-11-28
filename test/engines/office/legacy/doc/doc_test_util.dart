import 'dart:typed_data';

import 'package:office_viewer/src/engines/office/legacy/doc/doc_to_ir.dart';
import 'package:office_viewer/src/engines/office/limits.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';

import 'doc_writer.dart';

DocReadResult readDoc(DocWriter w) => DocReader().readFile(w.build());

DocReadResult readBytes(Uint8List b) => DocReader().readFile(b);

DocReadResult readWithLimits(Uint8List b, ResourceLimits limits) =>
    DocReader(limits: limits).readFile(b);

String paraText(DocParagraph p) => p.runs.map((r) {
  if (r.tab) return '\t';
  if (r.brKind == DocBreakKind.line) return '\n';
  if (r.brKind == DocBreakKind.page) return '<pb>';
  if (r.field != null) return '{${r.field!.instruction}=${r.field!.fallback}}';
  return r.text;
}).join();

/// Text of every top-level paragraph of [blocks].
List<String> texts(List<DocBodyBlock> blocks) => [
  for (final b in blocks)
    if (b is DocParagraph) paraText(b),
];

List<DocParagraph> paragraphs(List<DocBodyBlock> blocks) => [
  for (final b in blocks)
    if (b is DocParagraph) b,
];

List<DocTable> tables(List<DocBodyBlock> blocks) => [
  for (final b in blocks)
    if (b is DocTable) b,
];
