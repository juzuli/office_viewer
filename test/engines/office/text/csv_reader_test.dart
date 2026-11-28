import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/limits.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_models.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/xlsx_styles.dart';
import 'package:office_viewer/src/engines/office/text/csv_reader.dart';
import 'package:office_viewer/src/engines/office/text/encoding.dart';

Uint8List _u16le(String s, {bool bom = true}) {
  final out = <int>[
    if (bom) ...[0xFF, 0xFE],
  ];
  for (final u in s.codeUnits) {
    out
      ..add(u & 0xFF)
      ..add(u >> 8);
  }
  return Uint8List.fromList(out);
}

Uint8List _u16be(String s, {bool bom = true}) {
  final out = <int>[
    if (bom) ...[0xFE, 0xFF],
  ];
  for (final u in s.codeUnits) {
    out
      ..add(u >> 8)
      ..add(u & 0xFF);
  }
  return Uint8List.fromList(out);
}

String? _text(XlsxSheet s, String ref) => s.cells[ref]?.inlineText;

void main() {
  group('decodeText', () {
    test('UTF-8 BOM is dropped', () {
      final d = decodeText(
        Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('héllo')]),
      );
      expect(d.text, 'héllo');
      expect(d.encoding, TextEncoding.utf8);
      expect(d.hadBom, isTrue);
    });

    test('UTF-16 with BOMs, both byte orders', () {
      expect(decodeText(_u16le('a;b\nä;ß')).text, 'a;b\nä;ß');
      expect(decodeText(_u16be('a;b\nä;ß')).encoding, TextEncoding.utf16be);
    });

    test('UTF-16 without a BOM is detected from the zero bytes', () {
      final le = decodeText(_u16le('name,city\nAnna,Berlin\n', bom: false));
      expect(le.encoding, TextEncoding.utf16le);
      expect(le.text, 'name,city\nAnna,Berlin\n');
      final be = decodeText(_u16be('name,city\nAnna,Berlin\n', bom: false));
      expect(be.encoding, TextEncoding.utf16be);
    });

    test('valid UTF-8 without a BOM', () {
      final d = decodeText(Uint8List.fromList(utf8.encode('日本語,テスト')));
      expect(d.encoding, TextEncoding.utf8);
      expect(d.text, '日本語,テスト');
    });

    test('invalid UTF-8 falls back to Windows-1252', () {
      // "café €" in Windows-1252.
      final d = decodeText(
        Uint8List.fromList([0x63, 0x61, 0x66, 0xE9, 0x20, 0x80]),
      );
      expect(d.encoding, TextEncoding.windows1252);
      expect(d.text, 'café €');
    });

    test('empty input', () {
      expect(decodeText(Uint8List(0)).text, '');
    });
  });

  group('CsvParser (RFC 4180)', () {
    test('quoted fields, escaped quotes, embedded newlines', () {
      final r = CsvParser.records(
        'a,"b,c","say ""hi""","line1\nline2"\r\n1,2,3,4\r\n',
        ',',
      );
      expect(r, [
        ['a', 'b,c', 'say "hi"', 'line1\nline2'],
        ['1', '2', '3', '4'],
      ]);
    });

    test('CRLF, LF and CR all end records; no phantom last record', () {
      expect(CsvParser.records('a,b\r\nc,d\re,f\ng,h\n', ','), [
        ['a', 'b'],
        ['c', 'd'],
        ['e', 'f'],
        ['g', 'h'],
      ]);
    });

    test('trailing empty fields and ragged rows', () {
      expect(CsvParser.records('a,b,\n1\n,,\nx,y,z,w', ','), [
        ['a', 'b', ''],
        ['1'],
        ['', '', ''],
        ['x', 'y', 'z', 'w'],
      ]);
      expect(CsvParser.records('a,b,', ','), [
        ['a', 'b', ''],
      ]);
    });

    test('blank line is a record with one empty field', () {
      expect(CsvParser.records('a\n\nb', ','), [
        ['a'],
        [''],
        ['b'],
      ]);
    });

    test('quote in the middle of a field is literal; text after a closing '
        'quote is kept; an unterminated quote runs to the end', () {
      expect(CsvParser.records('5" pipe,x"y"z,"a"b', ','), [
        ['5" pipe', 'x"y"z', 'ab'],
      ]);
      expect(CsvParser.records('a,"never closed\n1,2', ','), [
        ['a', 'never closed\n1,2'],
      ]);
    });

    test('empty quoted field and a quoted field at the end', () {
      expect(CsvParser.records('"",x,""', ','), [
        ['', 'x', ''],
      ]);
    });
  });

  group('delimiter sniffing', () {
    test('comma, semicolon, tab, pipe', () {
      expect(sniffDelimiter('a,b,c\n1,2,3\n4,5,6\n'), ',');
      expect(sniffDelimiter('a;b;c\n1,5;2,5;3\n4;5;6\n'), ';');
      expect(sniffDelimiter('a\tb\tc\n1\t2\t3\n'), '\t');
      expect(sniffDelimiter('a|b|c\n1|2|3\n'), '|');
    });

    test('delimiters inside quotes do not count', () {
      expect(
        sniffDelimiter('"a;b;c;d",x,y\n"e;f;g;h",1,2\n"i;j;k;l",3,4\n'),
        ',',
      );
    });

    test('a single column defaults to a comma', () {
      expect(sniffDelimiter('one\ntwo\nthree\n'), ',');
    });

    test('a sample cut inside a record does not mislead', () {
      final big = StringBuffer();
      for (var i = 0; i < 20000; i++) {
        big.writeln('$i;value $i;x');
      }
      expect(sniffDelimiter(big.toString()), ';');
    });
  });

  group('CsvReader', () {
    const reader = CsvReader();

    test('builds one sheet named after the file', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('Name,Qty\nBolt,12\nNut,3.5\n')),
        fileName: 'parts/stock.csv',
      );
      final s = r.workbook.sheets.single;
      expect(s.name, 'stock');
      expect(r.delimiter, ',');
      expect(_text(s, 'A1'), 'Name');
      expect(_text(s, 'B2'), '12');
      expect(_text(s, 'B3'), '3.5');
      expect(r.rows, 3);
      expect(r.columns, 2);
      expect(r.truncated, isFalse);
    });

    test('formulas are shown literally and never evaluated', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('=1+1,=SUM(A1:A2)\n+cmd|x,@y\n')),
        fileName: 'f.csv',
      );
      final s = r.workbook.sheets.single;
      expect(_text(s, 'A1'), '=1+1');
      expect(_text(s, 'B1'), '=SUM(A1:A2)');
      expect(_text(s, 'A2'), '+cmd|x');
      expect(s.cells['A1']!.formula, isNull);
      expect(s.cells['A1']!.type, 'inlineStr');
    });

    test('plain numbers are right aligned, text keeps its form', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('007,-12.5,1e3,abc,12abc,1.2.3,\n')),
        fileName: 'n.csv',
      );
      final s = r.workbook.sheets.single;
      final styles = r.workbook.styles;
      XlsxHorizontalAlign align(String ref) =>
          styles.xf(s.cells[ref]!.styleIndex).hAlign;
      expect(align('A1'), XlsxHorizontalAlign.right);
      expect(_text(s, 'A1'), '007');
      expect(align('B1'), XlsxHorizontalAlign.right);
      expect(align('C1'), XlsxHorizontalAlign.right);
      expect(align('D1'), XlsxHorizontalAlign.general);
      expect(align('E1'), XlsxHorizontalAlign.general);
      expect(align('F1'), XlsxHorizontalAlign.general);
    });

    test('decimal comma counts as a number only for other delimiters', () {
      expect(CsvReader.isPlainNumber('3,14'), isFalse);
      expect(CsvReader.isPlainNumber('3,14', decimalComma: true), isTrue);
      expect(CsvReader.isPlainNumber('1,234.5', decimalComma: true), isFalse);
      expect(CsvReader.isPlainNumber(''), isFalse);
      expect(CsvReader.isPlainNumber('-'), isFalse);
      expect(CsvReader.isPlainNumber('.5'), isTrue);
      expect(CsvReader.isPlainNumber('1e'), isFalse);
    });

    test('.tsv forces tab even when commas dominate', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('a,b\tc,d\n1,2\t3,4\n')),
        fileName: 'x.TSV',
      );
      expect(r.delimiter, '\t');
      expect(_text(r.workbook.sheets.single, 'A1'), 'a,b');
      expect(_text(r.workbook.sheets.single, 'B1'), 'c,d');
    });

    test('semicolon CSV in Windows-1252 (Excel, German locale)', () {
      final bytes = Uint8List.fromList([
        ...latin('Name;Preis\nKäse;1,50\nBrötchen;0,30\n'),
      ]);
      final r = reader.read(bytes, fileName: 'preise.csv');
      expect(r.delimiter, ';');
      expect(r.encoding, TextEncoding.windows1252);
      final s = r.workbook.sheets.single;
      expect(_text(s, 'A2'), 'Käse');
      expect(_text(s, 'B2'), '1,50');
      expect(
        r.workbook.styles.xf(s.cells['B2']!.styleIndex).hAlign,
        XlsxHorizontalAlign.right,
      );
    });

    test('UTF-16 CSV with a BOM', () {
      final r = reader.read(_u16le('id\tname\n1\tZoë\n'), fileName: 'u.csv');
      expect(r.encoding, TextEncoding.utf16le);
      expect(_text(r.workbook.sheets.single, 'B2'), 'Zoë');
    });

    test('ragged rows leave blanks', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('a,b,c\n1\n1,2,3,4\n')),
        fileName: 'r.csv',
      );
      final s = r.workbook.sheets.single;
      expect(s.cells.containsKey('B2'), isFalse);
      expect(_text(s, 'D3'), '4');
      expect(r.columns, 4);
    });

    test('empty file gives an empty sheet', () {
      final r = reader.read(Uint8List(0), fileName: 'e.csv');
      expect(r.workbook.sheets.single.cells, isEmpty);
    });

    test('maxSheetCells truncates with a visible notice', () {
      const limits = ResourceLimits(maxSheetCells: 10);
      final sb = StringBuffer();
      for (var r = 0; r < 20; r++) {
        sb.writeln('$r,a$r,b$r');
      }
      final r = const CsvReader(limits: limits).read(
        Uint8List.fromList(utf8.encode(sb.toString())),
        fileName: 'big.csv',
      );
      expect(r.truncated, isTrue);
      final s = r.workbook.sheets.single;
      expect(s.name, 'big${CsvReader.truncatedSuffix}');
      expect(s.truncated, isTrue);
      expect(r.workbook.warnings.single, contains('10'));
      // 10 data cells plus the banner.
      expect(s.cells, hasLength(11));
      final banner = s.cells.values.firstWhere((c) => c.row == r.rows);
      expect(banner.inlineText, CsvReader.truncatedNotice(r.rows));
      expect(r.rows, 4);
    });

    test('column widths follow the content, within bounds', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('x,${'y' * 200}\nlonger text here,z\n')),
        fileName: 'w.csv',
      );
      final w = {
        for (final c in r.workbook.sheets.single.columnWidths)
          c.minCol: c.width,
      };
      expect(w[0], greaterThan(8.43));
      expect(w[1], 60);
    });
  });

  group('through the engine', () {
    test('a CSV opens as a one-sheet spreadsheet', () async {
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          Uint8List.fromList(utf8.encode('a,b\n1,2\n')),
          fileName: 'data.csv',
        ),
      );
      expect(h.format, OfficeFormat.csv);
      expect(h.parts, hasLength(1));
      expect(h.parts.single.kind, PartKind.sheet);
      expect(h.parts.single.name, 'data');
      await h.close();
    });

    test('binary data in a .csv is rejected', () {
      expect(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(
            Uint8List.fromList([0x61, 0x2C, 0x00, 0x01, 0x02, 0x00, 0x0A]),
            fileName: 'x.csv',
          ),
        ),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'm',
            'binary data',
          ),
        ),
      );
    });
  });
}

List<int> latin(String s) => [for (final u in s.codeUnits) u];
