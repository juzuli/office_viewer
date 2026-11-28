import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/file.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/structure/page_tree.dart';

void main() {
  final dir = Directory('test/fixtures/pdf/corpus');
  final expected = jsonDecode(
    File('test/fixtures/pdf/corpus/expected_spike.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final e in expected.entries) {
    final name = e.key;
    final exp = e.value as Map<String, dynamic>;
    if (exp['error'] != null) continue;
    test('structure $name', () {
      final bytes = File('${dir.path}/$name').readAsBytesSync();
      final pw = exp['password'] as String?;
      final f = PdfFile.open(bytes, password: pw);
      final pages = readPages(f);
      expect(pages.length, exp['pages']);
      final boxes = exp['mediaBoxes'] as List;
      final rots = exp['rotations'] as List;
      for (var i = 0; i < pages.length; i++) {
        final mb = (boxes[i] as List)
            .map((x) => (x as num).toDouble())
            .toList();
        for (var k = 0; k < 4; k++) {
          expect(pages[i].mediaBox[k], closeTo(mb[k], 0.01), reason: 'page $i');
        }
        expect(pages[i].rotation, rots[i]);
      }
    });
  }
}
