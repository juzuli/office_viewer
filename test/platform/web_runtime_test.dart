// Pure-Dart parts of the engines that must also run under dart2js, where the
// web build parses documents inline:
//
//   flutter test --platform chrome test/platform/web_runtime_test.dart
//
// (Nothing here uses `dart:io` or isolates, so it runs on the VM too.)

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/limits.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';

import '../engines/office/helpers/cfb_writer.dart';
import '../engines/office/helpers/ooxml_zip.dart';

Uint8List _pattern(int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) (i * 31 + 7) & 0xFF]);

Uint8List _pdf(String text) {
  final content = 'BT /F1 12 Tf 10 50 Td ($text) Tj ET';
  final b = StringBuffer('%PDF-1.4\n');
  final offs = <int>[];
  void obj(int n, String body) {
    offs.add(b.length);
    b.write('$n 0 obj\n$body\nendobj\n');
  }

  obj(1, '<< /Type /Catalog /Pages 2 0 R >>');
  obj(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  obj(
    3,
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Contents 4 0 R '
    '/Resources << /Font << /F1 5 0 R >> >> >>',
  );
  obj(4, '<< /Length ${content.length} >>\nstream\n$content\nendstream');
  obj(5, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
  final xref = b.length;
  b.write('xref\n0 6\n0000000000 65535 f \n');
  for (final o in offs) {
    b.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  b.write('trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(latin1.encode(b.toString()));
}

void main() {
  test('CFB: a mini stream and a regular stream round trip', () {
    final streams = {'Mini': _pattern(1000), 'Big': _pattern(20000)};
    final reader = CfbReader.parse(buildCfbFile(streams));
    expect(reader.readStream('Mini'), streams['Mini']);
    expect(reader.readStream('Big'), streams['Big']);
  });

  test('PDF: the Dart layer reads pages and text', () {
    final doc = DartPdfDocument.open(_pdf('Web hello'));
    expect(doc.pageCount, 1);
    expect(doc.pageSizes.single.width, 200);
    expect(doc.text(0).text, contains('Web hello'));
  });

  test('DOCX: the open pipeline runs inline', () async {
    final docx = docxOf(
      body: '<w:p><w:r><w:t>Hello from the pipeline</w:t></w:r></w:p>',
    );
    final outcome = await runOpenPipeline(
      OpenJob(
        source: DocumentSource.bytes(docx, fileName: 'a.docx'),
        limits: ResourceLimits.defaults,
        maxBytes: OpenOptions.defaultMaxBytes,
      ),
    );
    expect(outcome, isA<OpenSuccess>());
    expect((outcome as OpenSuccess).format, OfficeFormat.docx);
  });
}
