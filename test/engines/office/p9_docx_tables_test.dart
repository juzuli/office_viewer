// P9a: DOCX table fidelity: per-cell borders, vertical alignment, cell
// margins, nested tables, vertical merges, rows that split across pages and
// repeated header rows.
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';

import 'helpers/display_list_util.dart';
import 'helpers/ooxml_zip.dart';

String _cell(String text, {String pr = '', int w = 3000}) =>
    '<w:tc><w:tcPr><w:tcW w:w="$w" w:type="dxa"/>$pr</w:tcPr>'
    '<w:p><w:r><w:t>$text</w:t></w:r></w:p></w:tc>';

String _tbl(
  String rows, {
  String pr = '',
  List<int> grid = const [3000, 3000],
}) =>
    '<w:tbl><w:tblPr>$pr</w:tblPr><w:tblGrid>'
    '${grid.map((w) => '<w:gridCol w:w="$w"/>').join()}</w:tblGrid>$rows</w:tbl>';

String _row(List<String> cells, {String pr = ''}) =>
    '<w:tr>${pr.isEmpty ? '' : '<w:trPr>$pr</w:trPr>'}${cells.join()}</w:tr>';

DocxDocument _doc(Uint8List bytes) =>
    const DocxParser().parse(PackageReader.open(bytes));

DocxPaginator _paginate(String body) {
  final p = DocxPaginator(_doc(docxOf(body: body)), FontRegistry.instance)
    ..runToCompletion();
  return p;
}

DocTable _table(String body) =>
    _doc(docxOf(body: body)).body.whereType<DocTable>().first;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('parsing', () {
    test('tcBorders, vAlign and tcMar reach the cell', () {
      final t = _table(
        _tbl(
          _row([
            _cell(
              'A',
              pr:
                  '<w:tcBorders><w:top w:val="single" w:sz="16" w:color="FF0000"/>'
                  '<w:left w:val="nil"/><w:bottom w:val="double" w:sz="4" w:color="0000FF"/>'
                  '</w:tcBorders><w:vAlign w:val="center"/>'
                  '<w:tcMar><w:left w:w="200" w:type="dxa"/><w:top w:w="100" w:type="dxa"/></w:tcMar>',
            ),
          ]),
          grid: const [3000],
        ),
      );
      final c = t.rows.single.cells.single;
      expect(c.borders.top!.widthPt, 2);
      expect(c.borders.top!.color, const Color(0xFFFF0000));
      expect(c.borders.left!.style, DocBorderStyle.none);
      expect(c.borders.bottom!.style, DocBorderStyle.double_);
      expect(c.borders.right, isNull);
      expect(c.verticalAlign, DocVerticalAlign.center);
      expect(c.margins!.left, 10);
      expect(c.margins!.top, 5);
    });

    test(
      'trPr: header, cantSplit and exact height; tblPr: jc, ind, tblCellMar',
      () {
        final t = _table(
          _tbl(
            _row(
              [_cell('H')],
              pr: '<w:tblHeader/><w:cantSplit/><w:trHeight w:val="600" w:hRule="exact"/>',
            ),
            pr:
                '<w:jc w:val="center"/><w:tblInd w:w="720" w:type="dxa"/>'
                '<w:tblW w:w="2500" w:type="pct"/>'
                '<w:tblCellMar><w:left w:w="40" w:type="dxa"/></w:tblCellMar>',
            grid: const [3000],
          ),
        );
        final r = t.rows.single;
        expect(r.isHeader, isTrue);
        expect(r.cantSplit, isTrue);
        expect(r.heightExact, isTrue);
        expect(r.heightPt, 30);
        expect(t.alignment, DocTableAlign.center);
        expect(t.indentPt, 36);
        expect(t.widthPct, closeTo(0.5, 1e-9));
        expect(t.cellMargins!.left, 2);
      },
    );
  });

  group('layout', () {
    test('a grid narrower than the text area is not stretched', () {
      final p = _paginate(
        _tbl(
          _row([_cell('Left'), _cell('Right')]),
          pr: '<w:tblBorders><w:top w:val="single" w:sz="4"/></w:tblBorders>',
        ),
      );
      final texts = placedTexts(p.pages.first.display);
      final right = texts.firstWhere((t) => t.text == 'Right');
      // Columns are 150 pt: the second column starts at 72 + 150 + padding.
      expect(right.rect.left, closeTo(72 + 150 + 5.4, 1));
    });

    test('a centred table sits in the middle of the text area', () {
      final p = _paginate(
        _tbl(
          _row([_cell('Mid', w: 2000)]),
          pr: '<w:jc w:val="center"/>',
          grid: const [2000],
        ),
      );
      final t = placedTexts(p.pages.first.display).single;
      // 468 pt text width, 100 pt table: left edge at 72 + 184.
      expect(t.rect.left, closeTo(72 + 184 + 5.4, 1));
    });

    test('vertical alignment shifts the cell text inside a tall row', () {
      String body(String v) => _tbl(
        _row([
          _cell('Tall', pr: '<w:vAlign w:val="top"/>'),
          _cell('X', pr: '<w:vAlign w:val="$v"/>'),
        ], pr: '<w:trHeight w:val="1600" w:hRule="atLeast"/>'),
      );
      double y(String v) =>
          placedTexts(_paginate(body(v)).pages.first.display)
              .firstWhere((t) => t.text == 'X')
              .rect
              .top;
      final top = y('top');
      expect(y('center'), greaterThan(top + 20));
      expect(y('bottom'), greaterThan(y('center') + 20));
    });

    test('cell margins set the text inset and the row height', () {
      final p = _paginate(
        _tbl(
          _row([
            _cell(
              'Pad',
              pr:
                  '<w:tcMar><w:top w:w="200" w:type="dxa"/>'
                  '<w:left w:w="400" w:type="dxa"/>'
                  '<w:bottom w:w="200" w:type="dxa"/></w:tcMar>',
            ),
          ]),
          grid: const [3000],
        ),
      );
      final t = placedTexts(p.pages.first.display).single;
      expect(t.rect.left, closeTo(72 + 20, 0.5));
      expect(t.rect.top, closeTo(72 + 10, 0.5));
    });

    test('a nested table is laid out inside its cell', () {
      final inner = _tbl(
        _row([_cell('In1', w: 1000), _cell('In2', w: 1000)]),
        grid: const [1000, 1000],
      );
      final outer =
          '<w:tbl><w:tblGrid><w:gridCol w:w="3000"/><w:gridCol w:w="3000"/></w:tblGrid>'
          '<w:tr><w:tc><w:tcPr><w:tcW w:w="3000" w:type="dxa"/></w:tcPr>'
          '<w:p><w:r><w:t>Outer</w:t></w:r></w:p>$inner</w:tc>'
          '<w:tc><w:tcPr><w:tcW w:w="3000" w:type="dxa"/></w:tcPr>'
          '<w:p><w:r><w:t>Side</w:t></w:r></w:p></w:tc></w:tr></w:tbl>';
      final p = _paginate(outer);
      final texts = placedTexts(p.pages.first.display);
      final outerT = texts.firstWhere((t) => t.text == 'Outer');
      final in1 = texts.firstWhere((t) => t.text == 'In1');
      final in2 = texts.firstWhere((t) => t.text == 'In2');
      final side = texts.firstWhere((t) => t.text == 'Side');
      expect(in1.rect.top, greaterThan(outerT.rect.bottom - 1));
      expect(in2.rect.left, greaterThan(in1.rect.left + 40));
      expect(in2.rect.right, lessThan(side.rect.left));
    });

    test('a vertically merged cell spans its rows', () {
      final p = _paginate(
        _tbl(
          _row([
                _cell(
                  'Merged',
                  pr: '<w:vMerge w:val="restart"/><w:shd w:val="clear" w:fill="FFFF00"/>',
                ),
                _cell('R1'),
              ]) +
              _row([_cell('', pr: '<w:vMerge/>'), _cell('R2')]),
        ),
      );
      final fill = p.pages.first.ops.whereType<FillRectOp>().firstWhere(
        (o) => o.color == const Color(0xFFFFFF00),
      );
      final r1 = placedTexts(p.pages.first.display)
          .firstWhere((t) => t.text == 'R1');
      final r2 = placedTexts(p.pages.first.display)
          .firstWhere((t) => t.text == 'R2');
      expect(fill.rect.top, closeTo(72, 0.5));
      expect(fill.rect.bottom, greaterThanOrEqualTo(r2.rect.bottom - 0.5));
      expect(r2.rect.top, greaterThan(r1.rect.bottom - 1));
    });

    test('cell borders are drawn from tcBorders and may switch a side off', () {
      final p = _paginate(
        _tbl(
          _row([
            _cell(
              'B',
              pr:
                  '<w:tcBorders><w:top w:val="single" w:sz="24" w:color="00FF00"/>'
                  '<w:bottom w:val="nil"/></w:tcBorders>',
            ),
          ]),
          pr:
              '<w:tblBorders><w:bottom w:val="single" w:sz="8" w:color="000000"/>'
              '</w:tblBorders>',
          grid: const [3000],
        ),
      );
      final fills = p.pages.first.ops.whereType<FillRectOp>().toList();
      final green = fills.where((o) => o.color == const Color(0xFF00FF00));
      expect(green, hasLength(1));
      expect(green.single.rect.height, closeTo(3, 0.01));
      // The nil bottom wins over the table's bottom border.
      expect(
        fills.where(
          (o) => o.color == const Color(0xFF000000) && o.rect.height <= 1.5,
        ),
        isEmpty,
      );
    });
  });

  group('across pages', () {
    String rows(int n, {bool header = true}) => [
      if (header)
        _row([_cell('HeaderA'), _cell('HeaderB')], pr: '<w:tblHeader/>'),
      for (var i = 0; i < n; i++) _row([_cell('row $i'), _cell('x')]),
    ].join();

    test('tblHeader rows repeat at the top of every page of the table', () {
      final p = _paginate(_tbl(rows(80)));
      expect(p.pageCount, greaterThan(1));
      for (final page in p.pages) {
        final texts = placedTexts(page.display);
        expect(texts.where((t) => t.text == 'HeaderA'), hasLength(1));
        // The header is the first thing on the page.
        final first = texts.reduce((a, b) => a.rect.top <= b.rect.top ? a : b);
        expect(first.text, anyOf('HeaderA', 'HeaderB'));
      }
      final all = p.pages
          .expand((pg) => placedTexts(pg.display))
          .map((t) => t.text);
      expect(all.where((t) => t == 'row 79'), hasLength(1));
    });

    test('without tblHeader nothing repeats', () {
      final p = _paginate(_tbl(rows(80, header: false)));
      final repeats = p.pages
          .map(
            (pg) =>
                placedTexts(pg.display)
                    .where((t) => t.text == 'HeaderA')
                    .length,
          )
          .reduce((a, b) => a + b);
      expect(repeats, 0);
    });

    test('a row taller than a page splits by lines and keeps all its text', () {
      final paras = [
        for (var i = 0; i < 150; i++)
          '<w:p><w:r><w:t>line $i of a very tall cell</w:t></w:r></w:p>',
      ].join();
      final p = _paginate(
        '<w:tbl><w:tblGrid><w:gridCol w:w="6000"/></w:tblGrid><w:tr><w:tc>'
        '<w:tcPr><w:tcW w:w="6000" w:type="dxa"/></w:tcPr>$paras</w:tc></w:tr></w:tbl>',
      );
      expect(p.pageCount, greaterThan(2));
      final seen = <String>[];
      for (final page in p.pages) {
        for (final op in page.ops.whereType<TextOp>()) {
          expect(op.bounds.bottom, lessThanOrEqualTo(792 - 72 + 0.5));
          seen.add(op.block.plainText);
        }
      }
      for (var i = 0; i < 150; i++) {
        expect(
          seen.where((s) => s == 'line $i of a very tall cell'),
          hasLength(1),
        );
      }
    });

    test('a small row moves whole to the next page instead of splitting', () {
      // Fill most of the first page, then a 3-line row that cannot fit.
      final filler = [
        for (var i = 0; i < 48; i++)
          '<w:p><w:r><w:t>filler $i</w:t></w:r></w:p>',
      ].join();
      const threeLines =
          '<w:tc><w:tcPr><w:tcW w:w="3000" w:type="dxa"/></w:tcPr>'
          '<w:p><w:r><w:t>one</w:t></w:r></w:p><w:p><w:r><w:t>two</w:t></w:r></w:p>'
          '<w:p><w:r><w:t>three</w:t></w:r></w:p></w:tc>';
      final p = _paginate(
        '$filler${_tbl(_row([threeLines]), grid: const [3000])}',
      );
      final onSecond = placedTexts(p.pages[1].display)
          .map((t) => t.text)
          .toList();
      expect(onSecond, containsAll(['one', 'two', 'three']));
    });
  });
}
