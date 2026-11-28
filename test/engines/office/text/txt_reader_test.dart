import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/fonts/font_families.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';
import 'package:office_viewer/src/engines/office/text/encoding.dart';
import 'package:office_viewer/src/engines/office/text/txt_reader.dart';

List<String> _lines(TxtResult r) => [
  for (final b in r.document.body)
    if (b is DocParagraph) b.runs.map((x) => x.text).join(),
];

void main() {
  const reader = TxtReader();

  group('TxtReader', () {
    test('newlines are normalised and one line is one paragraph', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('one\r\ntwo\rthree\n\nfive\n')),
      );
      expect(_lines(r), ['one', 'two', 'three', '', 'five']);
      expect(r.lines, 5);
    });

    test('monospace family, Letter page', () {
      final r = reader.read(Uint8List.fromList(utf8.encode('x')));
      final p = r.document.body.single as DocParagraph;
      expect(p.runs.single.style.fontFamily, BundledFonts.mono);
      expect(p.runs.single.style.fontSizePt, TxtReader.fontSizePt);
      final s = r.document.sections.single;
      expect(s.pageWidthPt, 612);
      expect(s.pageHeightPt, 792);
    });

    test('tabs expand to eight-column stops; spaces are kept', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('a\tb\n    indented\n\t\tx')),
      );
      expect(_lines(r), ['a       b', '    indented', '                x']);
    });

    test('a form feed starts a new page', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('p1\fp2\nstill p2')),
      );
      final paras = r.document.body.cast<DocParagraph>().toList();
      expect(paras.map((p) => p.pageBreakBefore), [false, true, false]);
    });

    test('empty input is one empty paragraph', () {
      final r = reader.read(Uint8List(0));
      expect(_lines(r), ['']);
    });

    test('UTF-8, UTF-16 and Windows-1252', () {
      expect(_lines(reader.read(Uint8List.fromList(utf8.encode('héllo ✓')))), [
        'héllo ✓',
      ]);
      final u16 = Uint8List.fromList([
        0xFF, 0xFE, //
        for (final c in 'äb'.codeUnits) ...[c & 0xFF, c >> 8],
      ]);
      final r16 = reader.read(u16);
      expect(r16.encoding, TextEncoding.utf16le);
      expect(_lines(r16), ['äb']);
      final r1252 = reader.read(Uint8List.fromList([0x63, 0xE9, 0x80]));
      expect(r1252.encoding, TextEncoding.windows1252);
      expect(_lines(r1252), ['cé€']);
    });

    test('NUL bytes mean binary data', () {
      expect(
        () => reader.read(Uint8List.fromList([0x61, 0x62, 0x00, 0x63])),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'message',
            'binary data',
          ),
        ),
      );
    });

    test('a high control-character ratio means binary data', () {
      final bytes = Uint8List.fromList([
        for (var i = 0; i < 400; i++) i % 2 == 0 ? 0x01 : 0x41,
      ]);
      expect(() => reader.read(bytes), throwsA(isA<UnsupportedFormatError>()));
    });

    test('a few stray controls are stripped, not rejected', () {
      final r = reader.read(
        Uint8List.fromList(utf8.encode('${'plain text ' * 50}\x1b[0m end')),
      );
      expect(_lines(r).single, isNot(contains('\x1b')));
    });

    test('a very long line is hard wrapped into bounded paragraphs', () {
      final huge = 'x' * (2 * 1024 * 1024);
      final r = reader.read(Uint8List.fromList(utf8.encode(huge)));
      final paras = _lines(r);
      expect(paras.length, greaterThan(100));
      expect(paras.every((p) => p.length <= TxtReader.maxLineChars), isTrue);
      expect(paras.join().length, huge.length);
      expect(r.lines, 1);
    });

    test('hard wrap prefers a space near the limit and loses nothing', () {
      final words = List.generate(5000, (i) => 'w$i').join(' ');
      final r = reader.read(Uint8List.fromList(utf8.encode(words)));
      expect(_lines(r).join(), words);
      expect(_lines(r).first.endsWith(' '), isTrue);
    });
  });

  group('through the engine', () {
    test('a .txt opens as a paginated document', () async {
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          Uint8List.fromList(
            utf8.encode(List.generate(300, (i) => 'line $i').join('\n')),
          ),
          fileName: 'notes.txt',
        ),
      );
      expect(h.format, OfficeFormat.txt);
      expect(h.parts, isNotEmpty);
      expect(h.parts.first.size.width, 612);
      await h.close();
    });

    test('a binary .txt is UnsupportedFormatError', () {
      expect(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(
            Uint8List.fromList(List.filled(64, 0)),
            fileName: 'x.txt',
          ),
        ),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('.log and .text names are plain text too', () {
      expect(OfficeFormat.fromName('server.log'), OfficeFormat.txt);
      expect(OfficeFormat.fromName('NOTES.TEXT'), OfficeFormat.txt);
    });
  });
}
