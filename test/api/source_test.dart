import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

void main() {
  group('DocumentSource', () {
    test('file: fileName is the basename of the path', () {
      expect(
        const DocumentSource.file('/a/b/report.docx').fileName,
        'report.docx',
      );
      expect(
        const DocumentSource.file(r'C:\docs\report.docx').fileName,
        'report.docx',
      );
      expect(const DocumentSource.file('report.docx').fileName, 'report.docx');
      expect(const DocumentSource.file('/a/b/dir/').fileName, 'dir');
    });

    test('file: an explicit fileName wins but is still a basename', () {
      const s = DocumentSource.file('/tmp/x1f3a', fileName: 'Budget.xlsx');
      expect(s.fileName, 'Budget.xlsx');
      const t = DocumentSource.file(
        '/tmp/x1f3a',
        fileName: '/etc/secret/Budget.xlsx',
      );
      expect(t.fileName, 'Budget.xlsx');
    });

    test('bytes: fileName is optional and never a path', () {
      final bytes = Uint8List(1);
      expect(DocumentSource.bytes(bytes).fileName, isNull);
      expect(DocumentSource.bytes(bytes, fileName: 'a.pdf').fileName, 'a.pdf');
      expect(
        DocumentSource.bytes(bytes, fileName: '/x/y/a.pdf').fileName,
        'a.pdf',
      );
    });

    test('mimeType is carried', () {
      final bytes = Uint8List(1);
      expect(
        DocumentSource.bytes(bytes, mimeType: 'application/pdf').mimeType,
        'application/pdf',
      );
      expect(
        const DocumentSource.file('a', mimeType: 'text/csv').mimeType,
        'text/csv',
      );
      expect(const DocumentSource.file('a').mimeType, isNull);
    });

    test('extension is lower-case without the dot', () {
      expect(const DocumentSource.file('A.DOCX').extension, 'docx');
      expect(const DocumentSource.file('noext').extension, isNull);
      expect(const DocumentSource.file('.hidden').extension, isNull);
      expect(const DocumentSource.file('trailing.').extension, isNull);
      expect(DocumentSource.bytes(Uint8List(1)).extension, isNull);
    });

    test('is a sealed pair of FileSource / BytesSource', () {
      String kind(DocumentSource s) => switch (s) {
        FileSource(:final path) => 'file:$path',
        BytesSource(:final bytes) => 'bytes:${bytes.length}',
      };
      expect(kind(const DocumentSource.file('p')), 'file:p');
      expect(kind(DocumentSource.bytes(Uint8List(3))), 'bytes:3');
    });
  });
}
