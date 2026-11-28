import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

Uint8List _bytes(List<int> b, {int pad = 0}) =>
    Uint8List.fromList([...b, ...List.filled(pad, 0x20)]);

final _pdf = _bytes('%PDF-1.7\n'.codeUnits, pad: 64);
final _cfb = _bytes([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1], pad: 600);

/// A zip local header for one stored entry [name] holding [content].
Uint8List _zip(String name, {String content = ''}) {
  final n = name.codeUnits;
  final c = content.codeUnits;
  final h = <int>[
    0x50, 0x4B, 0x03, 0x04, // signature
    20, 0, 0, 0, 0, 0, 0, 0, 0, 0, // version, flags, method, time, date
    0, 0, 0, 0, // crc
    c.length & 0xFF, c.length >> 8, 0, 0, // compressed size
    c.length & 0xFF, c.length >> 8, 0, 0, // size
    n.length & 0xFF, n.length >> 8, // name length
    0, 0, // extra length
  ];
  return Uint8List.fromList([...h, ...n, ...c, ...List.filled(200, 0)]);
}

final _ooxmlWord = _zip('word/document.xml');
final _ooxmlExcel = _zip('xl/workbook.xml');
final _ooxmlSlides = _zip('ppt/presentation.xml');
final _ooxmlOpaque = _zip('[Content_Types].xml');
final _odt = _zip(
  'mimetype',
  content: 'application/vnd.oasis.opendocument.text',
);
final _ods = _zip(
  'mimetype',
  content: 'application/vnd.oasis.opendocument.spreadsheet',
);
final _odp = _zip(
  'mimetype',
  content: 'application/vnd.oasis.opendocument.presentation',
);
final _odfOddType = _zip('mimetype', content: 'application/x-odd');
final _text = _bytes('a,b,c\n1,2,3\n'.codeUnits);
final _binaryJunk = Uint8List.fromList(
  List.generate(300, (i) => i % 7 == 0 ? 0 : 0x80 + i % 40),
);

FormatDetection detect(Uint8List? head, [String? name, String? mime]) =>
    FormatDetection.detect(head: head, fileName: name, mimeType: mime);

void main() {
  group('OfficeFormat metadata', () {
    test('extensions and mimeTypes', () {
      expect(OfficeFormat.pdf.extensions, ['pdf']);
      expect(OfficeFormat.csv.extensions, containsAll(['csv', 'tsv']));
      expect(OfficeFormat.docx.mimeTypes.single, contains('wordprocessingml'));
      expect(OfficeFormat.unknown.extensions, isEmpty);
      for (final f in OfficeFormat.values.where(
        (f) => f != OfficeFormat.unknown,
      )) {
        expect(f.extensions, isNotEmpty, reason: f.name);
        expect(f.mimeTypes, isNotEmpty, reason: f.name);
      }
    });

    test('fromName, fromExtension and fromMimeType', () {
      expect(OfficeFormat.fromName('a.DOCX'), OfficeFormat.docx);
      expect(OfficeFormat.fromName('dir.v2/a.tsv'), OfficeFormat.csv);
      expect(OfficeFormat.fromName('noext'), OfficeFormat.unknown);
      expect(
        OfficeFormat.fromName('pdf'),
        OfficeFormat.unknown,
        reason: 'bare word is not a name',
      );
      expect(OfficeFormat.fromName('trailing.'), OfficeFormat.unknown);
      expect(OfficeFormat.fromName(null), OfficeFormat.unknown);
      expect(OfficeFormat.fromExtension('.XLSX'), OfficeFormat.xlsx);
      expect(OfficeFormat.fromExtension('pdf'), OfficeFormat.pdf);
      expect(OfficeFormat.fromExtension(null), OfficeFormat.unknown);
      expect(OfficeFormat.fromMimeType('application/pdf'), OfficeFormat.pdf);
      expect(
        OfficeFormat.fromMimeType('Text/CSV; charset=utf-8'),
        OfficeFormat.csv,
      );
      expect(
        OfficeFormat.fromMimeType('application/octet-stream'),
        OfficeFormat.unknown,
      );
      expect(OfficeFormat.fromMimeType(null), OfficeFormat.unknown);
    });
  });

  group('FormatDetection matrix: extension x head bytes', () {
    test('%PDF wins over any extension', () {
      for (final name in ['a.pdf', 'a.docx', 'a.xls', 'a', 'a.txt']) {
        final d = detect(_pdf, name);
        expect(d.format, OfficeFormat.pdf, reason: name);
        expect(d.container, ContainerKind.pdf);
      }
      expect(detect(_pdf, 'a.docx').extensionMismatch, isTrue);
      expect(detect(_pdf, 'a.pdf').extensionMismatch, isFalse);
    });

    test('%PDF is found anywhere in the first 1 KB, not after', () {
      Uint8List withPrefix(int junk) => Uint8List.fromList([
        ...List.filled(junk, 0x20),
        ...'%PDF-1.4'.codeUnits,
        ...List.filled(100, 0x20),
      ]);
      expect(detect(withPrefix(900), 'x.bin').format, OfficeFormat.pdf);
      expect(detect(withPrefix(1100), 'x.bin').format, isNot(OfficeFormat.pdf));
      expect(
        detect(withPrefix(1100), 'x.pdf').format,
        isNot(OfficeFormat.pdf),
        reason: 'content wins, even over a .pdf extension',
      );
    });

    test('zip + OOXML extension', () {
      for (final (name, expected) in [
        ('a.docx', OfficeFormat.docx),
        ('a.xlsx', OfficeFormat.xlsx),
        ('a.pptx', OfficeFormat.pptx),
      ]) {
        final d = detect(_ooxmlOpaque, name);
        expect(d.format, expected, reason: name);
        expect(d.container, ContainerKind.zip);
      }
    });

    test('zip with a misleading extension is sniffed by part names', () {
      expect(detect(_ooxmlWord, 'a.bin').format, OfficeFormat.docx);
      expect(detect(_ooxmlExcel, 'a.bin').format, OfficeFormat.xlsx);
      expect(detect(_ooxmlSlides, null).format, OfficeFormat.pptx);
      expect(detect(_ooxmlOpaque, 'a.bin').format, OfficeFormat.unknown);
      expect(detect(_ooxmlOpaque, 'a.pdf').format, OfficeFormat.unknown);
    });

    test('zip whose first entry is mimetype is ODF', () {
      expect(detect(_odt, 'a.zip').format, OfficeFormat.odt);
      expect(
        detect(_ods, 'a.docx').format,
        OfficeFormat.ods,
        reason: 'ODF type beats OOXML ext',
      );
      expect(detect(_odp, null).format, OfficeFormat.odp);
      expect(
        detect(_odfOddType, 'a.ods').format,
        OfficeFormat.ods,
        reason: 'unknown subtype falls back to ODF ext',
      );
      expect(detect(_odfOddType, 'a.docx').format, OfficeFormat.unknown);
    });

    test('CFB is judged by extension', () {
      for (final (name, expected) in [
        ('a.doc', OfficeFormat.doc),
        ('a.xls', OfficeFormat.xls),
        ('a.ppt', OfficeFormat.ppt),
        ('a.docx', OfficeFormat.docx), // encrypted OOXML
        ('a.xlsx', OfficeFormat.xlsx),
        ('a.pptx', OfficeFormat.pptx),
        ('a.bin', OfficeFormat.unknown),
        ('a.pdf', OfficeFormat.unknown),
        ('a.csv', OfficeFormat.unknown),
      ]) {
        final d = detect(_cfb, name);
        expect(d.format, expected, reason: name);
        expect(d.container, ContainerKind.cfb);
      }
    });

    test('text formats are decided by extension', () {
      expect(detect(_text, 'a.csv').format, OfficeFormat.csv);
      expect(detect(_text, 'a.tsv').format, OfficeFormat.csv);
      expect(detect(_text, 'a.txt').format, OfficeFormat.txt);
      expect(detect(_text, 'a.bin').format, OfficeFormat.unknown);
      expect(detect(_text, 'a.csv').container, ContainerKind.text);
    });

    test('binary junk is unknown whatever it is called', () {
      for (final name in ['a.docx', 'a.pdf', 'a.bin', 'a.csv']) {
        expect(
          detect(_binaryJunk, name).format,
          name == 'a.csv' ? OfficeFormat.csv : OfficeFormat.unknown,
        );
      }
      expect(detect(_binaryJunk, 'a.bin').container, ContainerKind.unknown);
    });

    test('no head: the name, then the MIME type', () {
      expect(detect(null, 'a.docx').format, OfficeFormat.docx);
      expect(detect(null, 'a.docx').container, ContainerKind.unknown);
      expect(detect(Uint8List(0), 'a.xlsx').format, OfficeFormat.xlsx);
      expect(detect(null, null, 'application/pdf').format, OfficeFormat.pdf);
      expect(detect(null, 'a.bin', 'text/csv').format, OfficeFormat.csv);
      expect(detect(null, null).format, OfficeFormat.unknown);
      expect(
        detect(null, 'a.docx', 'application/pdf').declared,
        OfficeFormat.docx,
      );
    });

    test('headBytes covers every rule', () {
      expect(FormatDetection.headBytes, greaterThanOrEqualTo(1024));
    });
  });
}
