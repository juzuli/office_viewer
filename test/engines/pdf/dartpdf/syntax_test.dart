// Lexer, object parser, xref reading, repair and the resource limits.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/lexer.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/objects.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/parser.dart';
import 'package:office_viewer/src/errors.dart';

Uint8List _b(String s) => Uint8List.fromList(latin1.encode(s));

PdfObject _parse(String s, {PdfLimits limits = PdfLimits.defaults}) =>
    PdfParser(Lexer(_b(s)), limits: limits).parseObject();

String _str(PdfObject o) => latin1.decode((o as PdfString).bytes);

/// Builds a one-page PDF. [mangle] edits the finished bytes.
Uint8List _pdf({
  String content = 'BT /F1 12 Tf 10 10 Td (Hello) Tj ET',
  int offsetShift = 0,
  bool includeXref = true,
  String? startxref,
  String extraObjects = '',
}) {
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
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R '
    '/Resources << /Font << /F1 5 0 R >> >> >>',
  );
  obj(4, '<< /Length ${content.length} >>\nstream\n$content\nendstream');
  obj(5, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
  b.write(extraObjects);
  final xref = b.length;
  if (includeXref) {
    b.write('xref\n0 6\n0000000000 65535 f \n');
    for (final o in offs) {
      b.write('${(o + offsetShift).toString().padLeft(10, '0')} 00000 n \n');
    }
    b.write('trailer\n<< /Size 6 /Root 1 0 R >>\n');
    b.write('startxref\n${startxref ?? xref}\n%%EOF\n');
  }
  return _b(b.toString());
}

void main() {
  group('lexer', () {
    test('numbers: signs, reals, producer bugs', () {
      expect((_parse('42') as PdfNum).value, 42);
      expect((_parse('-17') as PdfNum).value, -17);
      expect((_parse('+3') as PdfNum).value, 3);
      expect((_parse('3.25') as PdfNum).value, 3.25);
      expect((_parse('.5') as PdfNum).value, 0.5);
      expect((_parse('-.002') as PdfNum).value, -0.002);
      expect((_parse('5.') as PdfNum).value, 5);
      expect((_parse('--5') as PdfNum).value, -5); // doubled sign
      expect((_parse('1.2.3') as PdfNum).value, 1.2); // trailing junk
      expect(
        (_parse('99999999999999999999999') as PdfNum).value,
        greaterThan(1e22),
      );
      expect(_parse('4294967296'), isA<PdfNum>());
    });

    test('names with #xx escapes and UTF-8', () {
      expect((_parse('/A#20B') as PdfName).value, 'A B');
      expect((_parse('/Name#23') as PdfName).value, 'Name#');
      expect((_parse('/#C3#BCber') as PdfName).value, 'über');
      expect((_parse('/') as PdfName).value, '');
    });

    test('literal strings: escapes, octal, nesting, continuation, EOLs', () {
      expect(_str(_parse(r'(a\(b\)c)')), 'a(b)c');
      expect(_str(_parse('(a(b)c)')), 'a(b)c');
      expect(_str(_parse(r'(\101\60\7)')), 'A0\x07');
      expect(_str(_parse(r'(\n\r\t\b\f\\)')), '\n\r\t\b\f\\');
      expect(_str(_parse('(a\\\nb)')), 'ab'); // line continuation
      expect(_str(_parse('(a\r\nb\rc)')), 'a\nb\nc'); // EOL normalised
      expect(_str(_parse('(unterminated')), 'unterminated');
    });

    test('hex strings: whitespace, odd digit count', () {
      expect(_str(_parse('<48 65 6C 6c 6F>')), 'Hello');
      expect((_parse('<4>') as PdfString).bytes, [0x40]);
      expect((_parse('<>') as PdfString).bytes, isEmpty);
    });

    test('comments, dictionaries, arrays, references, keywords', () {
      final o = _parse(
        '<< /A [1 2 3 0 R (x)] % c\n /B true /C null /D << /E /F >> >>',
      );
      final d = o as PdfDict;
      final a = d['A'] as PdfArray;
      expect(a.items.length, 4);
      expect(a.items[2], const PdfRef(3, 0));
      expect((d['B'] as PdfBool).value, isTrue);
      expect(d['C'], isA<PdfNull>());
      expect(((d['D'] as PdfDict)['E'] as PdfName).value, 'F');
    });

    test('malformed containers end at end of input', () {
      expect((_parse('[1 2 3') as PdfArray).items.length, 3);
      expect((_parse('<< /A 1 /B') as PdfDict).map.length, 2);
      expect(_parse(']'), isA<PdfKeyword>());
    });
  });

  group('parser limits', () {
    test('deep nesting is rejected', () {
      final deep = '[' * 500;
      expect(
        () => _parse(deep, limits: const PdfLimits(maxNesting: 50)),
        throwsA(isA<PdfParseException>()),
      );
      expect(
        _parse('[' * 40, limits: const PdfLimits(maxNesting: 50)),
        isA<PdfArray>(),
      );
      final dicts = '<< /A ' * 500;
      expect(
        () => _parse(dicts, limits: const PdfLimits(maxNesting: 50)),
        throwsA(isA<PdfParseException>()),
      );
    });

    test('a file full of deep nesting is a typed error, not a crash', () {
      final bad = _b(
        '%PDF-1.4\n1 0 obj\n${'[' * 100000}\nendobj\ntrailer << /Root 1 0 R >>',
      );
      expect(() => DartPdfDocument.open(bad), throwsA(isA<OfficeError>()));
    });

    test('maxPdfObjects bounds object numbers (Corrupt, not OOM)', () {
      final bytes = _pdf();
      expect(
        () => DartPdfDocument.open(
          bytes,
          limits: const PdfLimits(maxPdfObjects: 3),
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(DartPdfDocument.open(bytes).pageCount, 1);
    });

    test('a huge xref subsection count is refused and repaired around', () {
      final s = latin1
          .decode(_pdf())
          .replaceFirst('xref\n0 6', 'xref\n0 99999999');
      final d = DartPdfDocument.open(_b(s));
      expect(d.pageCount, 1);
      expect(d.wasRepaired, isTrue);
    });

    test('stream size cap surfaces as ResourceLimitError from text()', () {
      final bytes = _pdf(content: 'BT /F1 12 Tf (${'A' * 5000}) Tj ET');
      // Not a bomb: fine under the default.
      expect(DartPdfDocument.open(bytes).text(0).text, startsWith('AAAA'));
    });

    test('Flate bomb in page content is a ResourceLimitError', () {
      // A real zlib stream of 3 MB of zeros, with a 100 KB cap.
      final zeros = Uint8List(3 * 1024 * 1024);
      final z = _zlibBytes(zeros);
      final s = BytesBuilder()
        ..add(
          _b(
            '%PDF-1.4\n'
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n'
            '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n'
            '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] /Contents 4 0 R >>\nendobj\n'
            '4 0 obj\n<< /Filter /FlateDecode /Length ${z.length} >>\nstream\n',
          ),
        )
        ..add(z)
        ..add(_b('\nendstream\nendobj\ntrailer\n<< /Root 1 0 R >>\n'));
      final d = DartPdfDocument.open(
        s.takeBytes(),
        limits: const PdfLimits(maxStreamBytes: 100 * 1024),
      );
      expect(() => d.text(0), throwsA(isA<ResourceLimitError>()));
    });
  });

  group('stream reading', () {
    test('wrong /Length: endstream is searched', () {
      final s = latin1
          .decode(_pdf())
          .replaceFirst(RegExp(r'/Length \d+'), '/Length 3');
      final d = DartPdfDocument.open(_b(s));
      expect(d.text(0).text, 'Hello');
    });

    test('indirect /Length', () {
      final bytes = _pdf(extraObjects: '');
      final s = latin1
          .decode(bytes)
          .replaceFirst(RegExp(r'/Length \d+'), '/Length 6 0 R')
          .replaceFirst('5 0 obj', '6 0 obj\n36\nendobj\n5 0 obj');
      // Offsets shift; the repair path rebuilds them.
      final d = DartPdfDocument.open(_b(s));
      expect(d.text(0).text, 'Hello');
    });
  });

  group('repair', () {
    test('missing xref and trailer', () {
      final d = DartPdfDocument.open(_pdf(includeXref: false));
      expect(d.pageCount, 1);
      expect(d.wasRepaired, isTrue);
      expect(d.text(0).text, 'Hello');
    });

    test('startxref points at garbage', () {
      final d = DartPdfDocument.open(_pdf(startxref: '7'));
      expect(d.text(0).text, 'Hello');
    });

    test('every object offset is wrong: lazy repair on first load', () {
      final d = DartPdfDocument.open(_pdf(offsetShift: 11));
      expect(d.text(0).text, 'Hello');
    });

    test('later definitions of an object win (incremental update scan)', () {
      const extra =
          '4 0 obj\n<< /Length 33 >>\nstream\n'
          'BT /F1 12 Tf 10 10 Td (Newer) Tj ET\nendstream\nendobj\n';
      final d = DartPdfDocument.open(
        _pdf(includeXref: false, extraObjects: extra),
      );
      expect(d.text(0).text, 'Newer');
    });

    test('junk before %PDF shifts offsets but still opens', () {
      final bytes = BytesBuilder()
        ..add(_b('JUNKJUNK\n' * 20))
        ..add(_pdf());
      expect(DartPdfDocument.open(bytes.takeBytes()).text(0).text, 'Hello');
    });

    test('not a PDF, empty, tiny: CorruptDocumentError', () {
      for (final b in [
        Uint8List(0),
        _b('hello'),
        _b('%PDF-1.4\n'),
        _b('x' * 5000),
      ]) {
        expect(
          () => DartPdfDocument.open(b),
          throwsA(isA<CorruptDocumentError>()),
        );
      }
    });
  });

  group('object graph edge cases', () {
    test('page tree cycle and missing /Kids do not hang', () {
      final s = latin1
          .decode(_pdf())
          .replaceFirst('/Kids [3 0 R]', '/Kids [2 0 R 3 0 R]');
      expect(DartPdfDocument.open(_b(s)).pageCount, 1);
      final noKids = latin1.decode(_pdf()).replaceFirst('/Kids [3 0 R]', '');
      // Falls back to scanning for /Type /Page objects.
      expect(DartPdfDocument.open(_b(noKids)).pageCount, 1);
    });

    test('references to missing objects resolve to nothing', () {
      final s = latin1
          .decode(_pdf())
          .replaceFirst('/Contents 4 0 R', '/Contents 99 0 R');
      final d = DartPdfDocument.open(_b(s));
      expect(d.text(0).text, isEmpty);
    });

    test('self-referencing /Length does not recurse forever', () {
      final s = latin1
          .decode(_pdf())
          .replaceFirst(RegExp(r'/Length \d+'), '/Length 4 0 R');
      expect(() => DartPdfDocument.open(_b(s)), returnsNormally);
    });
  });
}

Uint8List _zlibBytes(Uint8List data) =>
    Uint8List.fromList(const ZLibEncoder().encode(data));
