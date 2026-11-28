// Mutated OpenDocument packages must fail with typed errors only and finish
// quickly: byte-level damage to the zip, truncated or garbled XML, and
// attribute values replaced by hostile numbers.
@Tags(['fuzz'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/zip_index.dart';
import 'package:office_viewer/src/engines/office/odf/odf_package.dart';
import 'package:office_viewer/src/engines/office/odf/odp_to_ir.dart';
import 'package:office_viewer/src/engines/office/odf/ods_to_ir.dart';
import 'package:office_viewer/src/engines/office/odf/odt_to_ir.dart';

import '../helpers/odf_writer.dart';

void _convertAll(Uint8List bytes) {
  final zip = ZipIndex.parse(bytes);
  final pkg = OdfPackage.open(zip, limits: zip.limits);
  switch (pkg.kind) {
    case OdfKind.text:
      OdtConverter(pkg).convert();
    case OdfKind.spreadsheet:
      OdsConverter(pkg).convert();
    case OdfKind.presentation:
      OdpConverter(pkg).convert();
  }
}

void _typedOnly(Uint8List bytes, String what) {
  try {
    _convertAll(bytes);
  } on OfficeError {
    // typed
  } catch (e, st) {
    fail('$what threw an untyped ${e.runtimeType}: $e\n$st');
  }
}

const _hostile = [
  '-1',
  '0',
  '99999999999',
  '1e400',
  'NaN',
  '',
  'abc',
  '-0.5cm',
  '1000000',
  '2147483648',
  '#zzzzzz',
  '50%',
];

String _garble(String xml, Random rnd) {
  switch (rnd.nextInt(4)) {
    case 0: // truncate
      return xml.substring(0, rnd.nextInt(xml.length));
    case 1: // delete a span
      final a = rnd.nextInt(xml.length);
      final b = min(xml.length, a + 1 + rnd.nextInt(80));
      return xml.substring(0, a) + xml.substring(b);
    default: // hostile attribute values
      final re = RegExp(r'="[^"]*"');
      final ms = re.allMatches(xml).toList();
      if (ms.isEmpty) return xml;
      final sb = StringBuffer();
      var last = 0;
      for (final m in ms) {
        sb.write(xml.substring(last, m.start));
        sb.write(
          rnd.nextInt(6) == 0
              ? '="${_hostile[rnd.nextInt(_hostile.length)]}"'
              : m.group(0),
        );
        last = m.end;
      }
      sb.write(xml.substring(last));
      return sb.toString();
  }
}

Uint8List _flip(Uint8List src, Random rnd) {
  final out = Uint8List.fromList(src);
  for (var i = 0; i < 1 + rnd.nextInt(4); i++) {
    out[rnd.nextInt(out.length)] ^= 1 + rnd.nextInt(255);
  }
  if (rnd.nextInt(4) == 0) {
    return Uint8List.sublistView(out, 0, rnd.nextInt(out.length));
  }
  return out;
}

void main() {
  final rnd = Random(11);

  const textBody =
      '<office:text><text:h text:outline-level="1">T</text:h>'
      '<text:list text:style-name="L"><text:list-item><text:p>a</text:p></text:list-item></text:list>'
      '<table:table><table:table-column table:number-columns-repeated="2"/>'
      '<table:table-row table:number-rows-repeated="2">'
      '<table:table-cell table:number-columns-spanned="2" table:number-rows-spanned="2">'
      '<text:p>x<text:s text:c="2"/>y</text:p></table:table-cell><table:covered-table-cell/>'
      '</table:table-row></table:table>'
      '<text:p text:style-name="P">p<draw:frame svg:width="1cm" svg:height="1cm">'
      '<draw:image xlink:href="Pictures/a.png"/></draw:frame></text:p></office:text>';
  const textAuto =
      '<style:style style:name="P" style:family="paragraph" style:master-page-name="Standard">'
      '<style:paragraph-properties fo:margin-left="1cm" fo:line-height="150%" fo:break-before="page"/>'
      '<style:text-properties fo:font-size="12pt" fo:font-weight="bold"/></style:style>'
      '<text:list-style style:name="L"><text:list-level-style-number text:level="1" '
      'style:num-format="1"><style:list-level-properties text:space-before="1cm" '
      'text:min-label-width="0.5cm"/></text:list-level-style-number></text:list-style>';
  const odsBody =
      '<office:spreadsheet><table:table table:name="S">'
      '<table:table-column table:number-columns-repeated="3" table:style-name="co"/>'
      '<table:table-row table:number-rows-repeated="3"><table:table-cell office:value-type="float" '
      'office:value="1" table:number-columns-repeated="3" table:number-columns-spanned="2"><text:p>1</text:p>'
      '</table:table-cell></table:table-row></table:table></office:spreadsheet>';
  const odpBody =
      '<office:presentation><draw:page draw:name="p" draw:master-page-name="Default">'
      '<draw:frame svg:x="1cm" svg:y="1cm" svg:width="5cm" svg:height="2cm" draw:style-name="G">'
      '<draw:text-box><text:p>hi <text:span text:style-name="T">there</text:span></text:p>'
      '<text:list><text:list-item><text:p>b</text:p></text:list-item></text:list></draw:text-box></draw:frame>'
      '<draw:custom-shape svg:x="1cm" svg:y="4cm" svg:width="3cm" svg:height="3cm" '
      'draw:transform="rotate (0.5) translate (1cm 1cm)"><draw:enhanced-geometry draw:type="ellipse"/>'
      '</draw:custom-shape><draw:line svg:x1="0cm" svg:y1="0cm" svg:x2="3cm" svg:y2="3cm"/>'
      '<draw:frame svg:x="1cm" svg:y="1cm" svg:width="5cm" svg:height="2cm"><table:table>'
      '<table:table-column/><table:table-row><table:table-cell><text:p>c</text:p></table:table-cell>'
      '</table:table-row></table:table></draw:frame></draw:page></office:presentation>';

  final bases = <String, Uint8List>{
    'textutil.odt': File('test/fixtures/odf/sample.odt').readAsBytesSync(),
    'synthetic.odt': odfPackage(
      odtMime,
      content: contentXml(textBody, automatic: textAuto),
      styles: stylesXml(
        automatic: pageLayout('pm'),
        master:
            '<style:master-page style:name="Standard" style:page-layout-name="pm">'
            '<style:header><text:p><text:page-number/></text:p></style:header></style:master-page>',
      ),
      files: {
        'Pictures/a.png': Uint8List.fromList(const [1, 2, 3]),
      },
    ),
    'synthetic.ods': odfPackage(
      odsMime,
      content: contentXml(
        odsBody,
        automatic:
            '<style:style style:name="co" style:family="table-column">'
            '<style:table-column-properties style:column-width="2cm"/></style:style>',
      ),
    ),
    'synthetic.odp': odfPackage(
      odpMime,
      content: contentXml(
        odpBody,
        automatic:
            '<style:style style:name="G" style:family="graphic"><style:graphic-properties '
            'draw:fill="solid" draw:fill-color="#00ff00"/></style:style>'
            '<style:style style:name="T" style:family="text"><style:text-properties fo:font-size="150%"/></style:style>',
      ),
      styles: stylesXml(
        automatic: pageLayout('pm', width: '28cm', height: '15cm'),
        master: '<style:master-page style:name="Default" style:page-layout-name="pm"/>',
      ),
    ),
  };

  for (final e in bases.entries) {
    test('${e.key}: unmodified base converts', () {
      _convertAll(e.value);
    });

    test('${e.key}: zip byte damage gives typed errors only', () {
      for (var i = 0; i < 150; i++) {
        _typedOnly(_flip(e.value, rnd), 'zip mutation $i');
      }
    });

    test('${e.key}: garbled XML gives typed errors only', () {
      // Re-pack the parts with a damaged content.xml / styles.xml.
      final zip = ZipIndex.parse(e.value);
      final content = utf8.decode(zip.read('content.xml')!);
      final styles = zip.contains('styles.xml')
          ? utf8.decode(zip.read('styles.xml')!)
          : null;
      final mime = utf8.decode(zip.read('mimetype')!);
      for (var i = 0; i < 250; i++) {
        final damageStyles = styles != null && rnd.nextInt(4) == 0;
        final bytes = odfPackage(
          mime,
          content: damageStyles ? content : _garble(content, rnd),
          styles: damageStyles ? _garble(styles, rnd) : styles,
          files: {
            for (final n in zip.names)
              if (n.startsWith('Pictures/')) n: zip.read(n)!,
          },
        );
        final sw = Stopwatch()..start();
        _typedOnly(bytes, 'xml mutation $i');
        expect(
          sw.elapsedMilliseconds,
          lessThan(5000),
          reason: 'mutation $i took too long',
        );
      }
    });
  }

  test('deeply nested XML is a limit error, not a stack overflow', () {
    final deep = '<text:span>' * 500;
    final bytes = odfPackage(
      odtMime,
      content: contentXml('<office:text><text:p>$deep</text:p></office:text>'),
    );
    expect(() => _convertAll(bytes), throwsA(isA<ResourceLimitError>()));
  });
}
