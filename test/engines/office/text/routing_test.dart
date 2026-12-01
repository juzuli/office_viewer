// Detection and registry routing for the P8 formats: text names, ODF zips and
// the rule that head bytes (%PDF, zip, CFB) win over names.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';

import '../helpers/odf_writer.dart';

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FormatDetection', () {
    test('text names route to csv / txt, whatever the text is', () {
      FormatDetection d(String name, String text) =>
          FormatDetection.detect(head: _utf8(text), fileName: name);
      expect(d('a.csv', 'a,b\n1,2').format, OfficeFormat.csv);
      expect(d('a.TSV', 'a\tb').format, OfficeFormat.csv);
      expect(d('a.txt', 'hello').format, OfficeFormat.txt);
      expect(d('a.text', 'hello').format, OfficeFormat.txt);
      expect(d('server.log', '2026-01-01 started').format, OfficeFormat.txt);
    });

    test('head bytes beat the name', () {
      final pdf = _utf8('%PDF-1.7\n');
      expect(
        FormatDetection.detect(head: pdf, fileName: 'a.csv').format,
        OfficeFormat.pdf,
      );
      final odt = odfPackage(odtMime, content: contentXml('<office:text/>'));
      expect(
        FormatDetection.detect(head: odt, fileName: 'a.txt').format,
        OfficeFormat.odt,
      );
      expect(
        FormatDetection.detect(head: odt, fileName: 'a.docx').format,
        OfficeFormat.odt,
      );
      final ods = odfPackage(
        odsMime,
        content: contentXml('<office:spreadsheet/>'),
      );
      expect(FormatDetection.detect(head: ods).format, OfficeFormat.ods);
      final odp = odfPackage(
        odpMime,
        content: contentXml('<office:presentation/>'),
      );
      expect(FormatDetection.detect(head: odp).format, OfficeFormat.odp);
    });
  });

  group('registry', () {
    final reg = OfficeEngineRegistry.withDefaults();

    test('every new format is supported with an extension for pickers', () {
      for (final ext in [
        'csv',
        'tsv',
        'txt',
        'text',
        'log',
        'odt',
        'ods',
        'odp',
      ]) {
        expect(reg.isSupportedExtension(ext), isTrue, reason: ext);
      }
      expect(reg.isSupportedExtension('unknownext'), isFalse);
    });

    test('opens a CSV, a TXT, an ODT, an ODS and an ODP end to end', () async {
      Future<OfficeDocumentHandle> open(Uint8List b, String name) =>
          reg.open(DocumentSource.bytes(b, fileName: name));
      final csv = await open(_utf8('a;b\n1;2\n'), 'x.csv');
      expect(csv.format, OfficeFormat.csv);
      final txt = await open(_utf8('one\ntwo\n'), 'x.log');
      expect(txt.format, OfficeFormat.txt);
      final odt = await open(
        File('test/fixtures/odf/sample.odt').readAsBytesSync(),
        'renamed.bin',
      );
      expect(odt.format, OfficeFormat.odt);
      final ods = await open(
        odfPackage(odsMime, content: contentXml('<office:spreadsheet/>')),
        'x.ods',
      );
      expect(ods.format, OfficeFormat.ods);
      final odp = await open(
        odfPackage(odpMime, content: contentXml('<office:presentation/>')),
        'x.odp',
      );
      expect(odp.format, OfficeFormat.odp);
      for (final h in [csv, txt, odt, ods, odp]) {
        await h.close();
      }
    });

    test('an unknown name with binary content is still unrecognised', () {
      expect(
        () => reg.open(
          DocumentSource.bytes(
            Uint8List.fromList(List.filled(64, 0)),
            fileName: 'blob.bin',
          ),
        ),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });
  });
}
