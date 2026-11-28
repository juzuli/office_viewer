// P9a: sections (per-section page geometry, continuous breaks, parity
// breaks), multi-column text, first-page and even-page headers and footers.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/display_list_util.dart';
import 'helpers/ooxml_zip.dart';

const _lorem =
    'The quick brown fox jumps over the lazy dog while the five boxing '
    'wizards jump quickly and a pack of liquor jugs sits on the table. ';

String _p(String text) => '<w:p><w:r><w:t>$text</w:t></w:r></w:p>';

String _sect(
  String inner, {
  int w = 12240,
  int h = 15840,
  String? orient,
  int margin = 1440,
  String type = '',
}) =>
    '<w:sectPr>$inner${type.isEmpty ? '' : '<w:type w:val="$type"/>'}'
    '<w:pgSz w:w="$w" w:h="$h"${orient == null ? '' : ' w:orient="$orient"'}/>'
    '<w:pgMar w:top="$margin" w:right="$margin" w:bottom="$margin" '
    'w:left="$margin" w:header="720" w:footer="720"/></w:sectPr>';

/// A paragraph that ends a section.
String _end(String sect) => '<w:p><w:pPr>$sect</w:pPr></w:p>';

DocxPaginator _paginate(
  String body, {
  required String sectPr,
  Map<String, String> parts = const {},
  List<(String, String, String)> rels = const [],
  String? settings,
}) {
  final bytes = docxOf(
    body: body,
    sectPr: sectPr,
    rels: rels,
    extra: {
      for (final e in parts.entries) e.key: e.value,
      if (settings != null)
        'word/settings.xml':
            '<w:settings xmlns:w="$wNs">$settings</w:settings>',
    },
  );
  return DocxPaginator(
    const DocxParser().parse(PackageReader.open(bytes)),
    FontRegistry.instance,
  )..runToCompletion();
}

String _hdr(String text) =>
    '<w:hdr xmlns:w="$wNs"><w:p><w:r><w:t>$text</w:t></w:r></w:p></w:hdr>';
String _ftr(String text) =>
    '<w:ftr xmlns:w="$wNs"><w:p><w:r><w:t>$text</w:t></w:r></w:p></w:ftr>';

List<PlacedText> _texts(DocxPaginator p, int page) => [
  for (final t in placedTexts(p.pages[page].display))
    if (t.text.isNotEmpty) t,
];

String _headerText(DocxPaginator p, int page) {
  final t = _texts(p, page).where((t) => t.rect.top < 72).toList();
  return t.isEmpty ? '' : t.first.text;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('sections', () {
    test('each section has its own page size, orientation and margins', () {
      final p = _paginate(
        _p('portrait') +
            _end(_sect('', margin: 1440)) +
            _p('landscape') +
            _end(
              _sect('', w: 15840, h: 12240, orient: 'landscape', margin: 720),
            ) +
            _p('a5'),
        sectPr: _sect('', w: 8400, h: 11900, margin: 1080),
      );
      expect(p.pageCount, 3);
      expect(p.pages[0].size, const Size(612, 792));
      expect(p.pages[1].size, const Size(792, 612));
      expect(p.pages[2].size, const Size(420, 595));
      expect(_texts(p, 0).single.rect.left, 72);
      expect(_texts(p, 1).single.rect.left, 36);
      expect(_texts(p, 2).single.rect.left, 54);
    });

    test('a continuous break keeps the next section on the same page', () {
      final p = _paginate(
        _p('before') + _end(_sect('')) + _p('after'),
        sectPr: _sect('', type: 'continuous'),
      );
      expect(p.pageCount, 1);
      final texts = _texts(p, 0).map((t) => t.text).toList();
      expect(texts, containsAll(['before', 'after']));
    });

    test('an oddPage break inserts a blank page to land on an odd page', () {
      final p = _paginate(
        _p('one') + _end(_sect('')) + _p('three'),
        sectPr: _sect('', type: 'oddPage'),
      );
      expect(p.pageCount, 3);
      expect(_texts(p, 1), isEmpty);
      expect(_texts(p, 2).single.text, 'three');
    });

    test('an evenPage break lands on page 2', () {
      final p = _paginate(
        _p('one') + _end(_sect('')) + _p('two'),
        sectPr: _sect('', type: 'evenPage'),
      );
      expect(p.pageCount, 2);
      expect(_texts(p, 1).single.text, 'two');
    });
  });

  group('columns', () {
    String cols(String attrs, [String children = '']) =>
        '<w:cols $attrs>$children</w:cols>';

    test('text fills the first column, then the second, then a new page', () {
      final body = [for (var i = 0; i < 90; i++) _p('para $i $_lorem')].join();
      final p = _paginate(body, sectPr: _sect(cols('w:num="2" w:space="720"')));
      // 468 pt text width, 36 pt gap: columns are 216 pt wide.
      final lefts = <double>{};
      for (final t in _texts(p, 0)) {
        lefts.add(t.rect.left.roundToDouble());
        expect(t.rect.width, closeTo(216, 0.5));
      }
      expect(lefts, {72.0, 324.0});
      // Two columns hold twice as much per page as one.
      final single = _paginate(body, sectPr: _sect(''));
      expect(p.pageCount, lessThan(single.pageCount));
      final first = _texts(p, 0).where((t) => t.rect.left < 100).toList();
      final second = _texts(p, 0).where((t) => t.rect.left > 300).toList();
      expect(first, isNotEmpty);
      expect(second, isNotEmpty);
      // Column 2 restarts at the top of the text area.
      expect(second.first.rect.top, closeTo(72, 1));
      expect(first.last.rect.bottom, lessThanOrEqualTo(720.5));
    });

    test('unequal columns use their own widths and gaps', () {
      final body = [for (var i = 0; i < 90; i++) _p('para $i $_lorem')].join();
      final p = _paginate(
        body,
        sectPr: _sect(
          cols(
            'w:num="2" w:equalWidth="0"',
            '<w:col w:w="2880" w:space="360"/><w:col w:w="6120"/>',
          ),
        ),
      );
      final widths = {
        for (final t in _texts(p, 0)) t.rect.left.round(): t.rect.width.round(),
      };
      expect(widths[72], 144);
      expect(widths[72 + 144 + 18], 306);
    });

    test('a separator rule is drawn between the columns', () {
      final body = [for (var i = 0; i < 90; i++) _p('para $i $_lorem')].join();
      final p = _paginate(
        body,
        sectPr: _sect(cols('w:num="2" w:space="720" w:sep="1"')),
      );
      final rules = p.pages.first.ops.whereType<FillRectOp>().where(
        (o) => o.rect.width <= 1 && o.rect.height > 100,
      );
      expect(rules, hasLength(1));
      expect(rules.single.rect.center.dx, closeTo(72 + 216 + 18, 0.5));
    });

    test('a column break moves the text to the next column', () {
      final p = _paginate(
        [
          _p('left'),
          '<w:p><w:r><w:br w:type="column"/></w:r><w:r><w:t>right</w:t></w:r></w:p>',
        ].join(),
        sectPr: _sect(cols('w:num="2" w:space="720"')),
      );
      expect(p.pageCount, 1);
      final left = _texts(p, 0).firstWhere((t) => t.text == 'left');
      final right = _texts(p, 0).firstWhere((t) => t.text == 'right');
      expect(right.rect.left, closeTo(324, 0.5));
      expect(right.rect.top, closeTo(left.rect.top, 1));
    });

    test('a continuous section switches to columns below the heading', () {
      final p = _paginate(
        _p('Heading') +
            _end(_sect('')) +
            [for (var i = 0; i < 12; i++) _p('col $i $_lorem')].join(),
        sectPr: _sect(cols('w:num="2" w:space="720"'), type: 'continuous'),
      );
      expect(p.pageCount, 1);
      final heading = _texts(p, 0).firstWhere((t) => t.text == 'Heading');
      expect(heading.rect.width, closeTo(468, 0.5));
      final body = _texts(p, 0).where((t) => t.text.startsWith('col'));
      for (final t in body) {
        expect(t.rect.top, greaterThan(heading.rect.bottom - 1));
        expect(t.rect.width, closeTo(216, 0.5));
      }
    });

    test('a table inside a column is as wide as the column', () {
      final p = _paginate(
        '<w:tbl><w:tblPr><w:tblW w:w="5000" w:type="pct"/></w:tblPr>'
        '<w:tblGrid><w:gridCol w:w="2000"/><w:gridCol w:w="2000"/></w:tblGrid>'
        '<w:tr><w:tc><w:p><w:r><w:t>a</w:t></w:r></w:p></w:tc>'
        '<w:tc><w:p><w:r><w:t>b</w:t></w:r></w:p></w:tc></w:tr></w:tbl>',
        sectPr: _sect(cols('w:num="2" w:space="720"')),
      );
      final b = _texts(p, 0).firstWhere((t) => t.text == 'b');
      expect(b.rect.left, lessThan(72 + 216));
    });
  });

  group('headers and footers', () {
    final rels = [
      ('rId10', 'header', 'header1.xml'),
      ('rId11', 'header', 'header2.xml'),
      ('rId12', 'header', 'header3.xml'),
      ('rId13', 'footer', 'footer1.xml'),
      ('rId14', 'footer', 'footer2.xml'),
    ];
    final parts = {
      'word/header1.xml': _hdr('DEFAULT HEADER'),
      'word/header2.xml': _hdr('FIRST HEADER'),
      'word/header3.xml': _hdr('EVEN HEADER'),
      'word/footer1.xml': _ftr('DEFAULT FOOTER'),
      'word/footer2.xml': _ftr('FIRST FOOTER'),
    };
    String refs({bool first = false, bool even = false}) =>
        '<w:headerReference w:type="default" r:id="rId10"/>'
        '${first ? '<w:headerReference w:type="first" r:id="rId11"/>' : ''}'
        '${even ? '<w:headerReference w:type="even" r:id="rId12"/>' : ''}'
        '<w:footerReference w:type="default" r:id="rId13"/>'
        '${first ? '<w:footerReference w:type="first" r:id="rId14"/>' : ''}'
        '${first ? '<w:titlePg/>' : ''}';

    String pages(int n) => [
      for (var i = 0; i < n; i++) ...[
        _p('Body $i'),
        if (i < n - 1) '<w:p><w:r><w:br w:type="page"/></w:r></w:p>',
      ],
    ].join();

    test('titlePg: the first page uses the first header and footer', () {
      final p = _paginate(
        pages(3),
        sectPr: _sect(refs(first: true)),
        parts: parts,
        rels: rels,
      );
      expect(p.pageCount, 3);
      expect(_headerText(p, 0), 'FIRST HEADER');
      expect(_headerText(p, 1), 'DEFAULT HEADER');
      expect(_headerText(p, 2), 'DEFAULT HEADER');
      String footer(int i) =>
          _texts(p, i).firstWhere((t) => t.rect.top > 700).text;
      expect(footer(0), 'FIRST FOOTER');
      expect(footer(1), 'DEFAULT FOOTER');
    });

    test('without titlePg the first header is ignored', () {
      final sect = _sect(
        '<w:headerReference w:type="default" r:id="rId10"/>'
        '<w:headerReference w:type="first" r:id="rId11"/>',
      );
      final p = _paginate(pages(2), sectPr: sect, parts: parts, rels: rels);
      expect(_headerText(p, 0), 'DEFAULT HEADER');
    });

    test('titlePg with no first header leaves the first page blank', () {
      final sect = _sect(
        '<w:headerReference w:type="default" r:id="rId10"/><w:titlePg/>',
      );
      final p = _paginate(pages(2), sectPr: sect, parts: parts, rels: rels);
      expect(_headerText(p, 0), '');
      expect(_headerText(p, 1), 'DEFAULT HEADER');
    });

    test('evenAndOddHeaders: even pages use the even header', () {
      final p = _paginate(
        pages(4),
        sectPr: _sect(refs(even: true)),
        parts: parts,
        rels: rels,
        settings: '<w:evenAndOddHeaders/>',
      );
      expect(_headerText(p, 0), 'DEFAULT HEADER');
      expect(_headerText(p, 1), 'EVEN HEADER');
      expect(_headerText(p, 2), 'DEFAULT HEADER');
      expect(_headerText(p, 3), 'EVEN HEADER');
    });

    test('without evenAndOddHeaders the even header is ignored', () {
      final p = _paginate(
        pages(2),
        sectPr: _sect(refs(even: true)),
        parts: parts,
        rels: rels,
      );
      expect(_headerText(p, 1), 'DEFAULT HEADER');
    });

    test('each section starts with its own first-page header', () {
      final p = _paginate(
        _p('s1') +
            _end(
              _sect(
                '<w:headerReference w:type="default" r:id="rId10"/><w:titlePg/>'
                '<w:headerReference w:type="first" r:id="rId11"/>',
              ),
            ) +
            _p('s2'),
        sectPr: _sect(
          '<w:headerReference w:type="default" r:id="rId12"/><w:titlePg/>'
          '<w:headerReference w:type="first" r:id="rId11"/>',
        ),
        parts: parts,
        rels: rels,
      );
      expect(p.pageCount, 2);
      expect(_headerText(p, 0), 'FIRST HEADER');
      expect(_headerText(p, 1), 'FIRST HEADER');
    });

    test('a header taller than the top margin pushes the body down', () {
      final tall =
          '<w:hdr xmlns:w="$wNs">${[for (var i = 0; i < 6; i++) _p('Header line $i')].join()}</w:hdr>';
      final p = _paginate(
        _p('Body'),
        sectPr: _sect('<w:headerReference w:type="default" r:id="rId10"/>'),
        parts: {'word/header1.xml': tall},
        rels: [('rId10', 'header', 'header1.xml')],
      );
      final body = _texts(p, 0).firstWhere((t) => t.text == 'Body');
      final header = _texts(
        p,
        0,
      ).firstWhere((t) => t.text.startsWith('Header line'));
      expect(body.rect.top, greaterThanOrEqualTo(header.rect.bottom - 1));
      expect(body.rect.top, greaterThan(72 + 20));
    });
  });
}
