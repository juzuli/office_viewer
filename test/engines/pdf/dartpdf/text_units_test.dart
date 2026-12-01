// Unit tests for the pieces of the text layer: glyph names, base encodings,
// standard-14 metrics, CMaps and text normalisation.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/objects.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/text/cmap.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/text/encodings.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/text/normalize.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/text/std14_metrics.dart';

void main() {
  group('glyph names', () {
    test('AGL names, uniXXXX, uXXXX, suffixes and ligature components', () {
      expect(glyphNameToUnicode('A'), 'A');
      expect(glyphNameToUnicode('eacute'), 'é');
      expect(glyphNameToUnicode('germandbls'), 'ß');
      expect(glyphNameToUnicode('space'), ' ');
      expect(glyphNameToUnicode('Euro'), '€');
      expect(glyphNameToUnicode('fi'), 'ﬁ');
      expect(glyphNameToUnicode('uni0416'), 'Ж');
      expect(glyphNameToUnicode('uni00410042'), 'AB');
      expect(glyphNameToUnicode('u1F600'), '\u{1F600}');
      expect(glyphNameToUnicode('a.alt'), 'a');
      expect(glyphNameToUnicode('f_i'), 'fi');
      expect(glyphNameToUnicode('alpha'), 'α');
      expect(glyphNameToUnicode('.notdef'), isNull);
      expect(glyphNameToUnicode('g123'), isNull);
      expect(glyphNameToUnicode('uniD800'), isNull); // surrogate
    });
  });

  group('base encodings', () {
    test('WinAnsi, MacRoman, Standard, PDFDoc spot checks', () {
      expect(winAnsiEncodingTable[0x80], 0x20ac);
      expect(winAnsiEncodingTable[0xe9], 0xe9);
      expect(winAnsiEncodingTable[0xA0], 0x20);
      expect(macRomanEncodingTable[0x8E], 0xe9);
      expect(macRomanEncodingTable[0xDB], 0xA4);
      expect(standardEncodingTable[0x27], 0x2019); // quoteright
      expect(standardEncodingTable[0x60], 0x2018);
      expect(standardEncodingTable[0xAE], 0xFB01);
      expect(pdfDocEncodingTable[0x80], 0x2022);
      expect(symbolEncodingTable[0x61], 0x3b1); // alpha
      expect(zapfEncodingTable[0x21], 0x2701);
      expect(baseEncodingByName('WinAnsiEncoding'), isNotNull);
      expect(baseEncodingByName('Nope'), isNull);
    });
  });

  group('standard 14 metrics', () {
    test('aliases and widths (1/1000 em)', () {
      expect(
        Std14Metrics.canonicalName('ABCDEF+Arial-BoldMT'),
        'Helvetica-Bold',
      );
      expect(
        Std14Metrics.canonicalName('TimesNewRomanPS-ItalicMT'),
        'Times-Italic',
      );
      expect(Std14Metrics.canonicalName('CourierNew'), 'Courier');
      expect(Std14Metrics.canonicalName('Calibri'), isNull);
      expect(Std14Metrics.widthForUnicode('Helvetica', 0x41), 667);
      expect(Std14Metrics.widthForUnicode('Helvetica', 0x20), 278);
      expect(Std14Metrics.widthForUnicode('Helvetica-Bold', 0x41), 722);
      expect(Std14Metrics.widthForUnicode('Times-Roman', 0x41), 722);
      expect(Std14Metrics.widthForUnicode('Times-Roman', 0x61), 444);
      expect(Std14Metrics.widthForUnicode('Courier', 0x4D), 600);
      expect(Std14Metrics.widthForUnicode('Helvetica', 0x2022), 350); // bullet
      expect(Std14Metrics.widthForCode('Symbol', 0x61), 631); // alpha
    });
  });

  group('CMap', () {
    CMap parse(String s) => CMap.parse(Uint8List.fromList(latin1.encode(s)));

    test('codespace, bfchar, bfrange (string and array forms)', () {
      final c = parse(
        '1 begincodespacerange <0000> <FFFF> endcodespacerange '
        '2 beginbfchar <0001> <0041> <0002> <D83DDE00> endbfchar '
        '2 beginbfrange <0010> <0012> <0061> <0020> <0021> [<0058> <0059>] endbfrange',
      );
      expect(c.codespace.single, (2, 0, 0xFFFF));
      expect(c.toUnicode(1, 2), 'A');
      expect(c.toUnicode(2, 2), '\u{1F600}');
      expect(c.toUnicode(0x11, 2), 'b');
      expect(c.toUnicode(0x12, 2), 'c');
      expect(c.toUnicode(0x21, 2), 'Y');
      expect(c.toUnicode(0x99, 2), isNull);
    });

    test('mixed-width codespace splits strings', () {
      final c = parse(
        '2 begincodespacerange <00> <7F> <8140> <9FFC> endcodespacerange',
      );
      final s = Uint8List.fromList([0x41, 0x81, 0x40, 0x42]);
      expect(c.nextCode(s, 0), (0x41, 1));
      expect(c.nextCode(s, 1), (0x8140, 2));
      expect(c.nextCode(s, 3), (0x42, 1));
    });

    test('cidrange / cidchar', () {
      final c = parse(
        '1 begincodespacerange <0000> <FFFF> endcodespacerange '
        '1 begincidrange <0100> <01FF> 500 endcidrange '
        '1 begincidchar <0300> 9 endcidchar',
      );
      expect(c.toCid(0x0100, 2), 500);
      expect(c.toCid(0x0110, 2), 516);
      expect(c.toCid(0x0300, 2), 9);
      expect(c.toCid(0x0400, 2), isNull);
    });

    test('garbage never throws', () {
      expect(() => parse('beginbfrange <00'), returnsNormally);
      expect(() => parse('<<<<>>>> [ [ ] endbfchar'), returnsNormally);
    });
  });

  group('text normalisation', () {
    test('ligatures and CJK radicals', () {
      expect(normalizeGlyphText('ﬁ'), 'fi');
      expect(normalizeGlyphText('ﬃ'), 'ffi');
      expect(normalizeGlyphText('⽂'), isNot('⽂')); // Kangxi radical
      expect(normalizeGlyphText('⽂').length, 1);
      expect(normalizeGlyphText('abc'), 'abc');
      expect(normalizeGlyphText('中'), '中');
    });
  });

  group('PDF text strings', () {
    test('PDFDoc, UTF-16BE/LE and UTF-8 with BOM', () {
      expect(decodePdfText(Uint8List.fromList([0x41, 0x80, 0xA0])), 'A•€');
      expect(
        decodePdfText(Uint8List.fromList([0xFE, 0xFF, 0x00, 0x48, 0x00, 0x69])),
        'Hi',
      );
      expect(decodePdfText(Uint8List.fromList([0xFF, 0xFE, 0x48, 0x00])), 'H');
      expect(
        decodePdfText(Uint8List.fromList([0xEF, 0xBB, 0xBF, 0xC3, 0xA9])),
        'é',
      );
    });
  });
}
