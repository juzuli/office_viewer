import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/model/text_block.dart';

import '../helpers/pptx_deck.dart';

String _rect(int x, int y, int w, int h, String hex, {int id = 2}) =>
    sp(id: id, spPr: '${xfrm(x, y, w, h)}${prst('rect')}${solid(hex)}');

const _ph = '<p:ph type="body" idx="1"/>';

String _table({
  required String rows,
  String tblPr = '<a:tblPr firstRow="1" bandRow="1"/>',
  List<int> cols = const [1270000, 1270000],
  int w = 2540000,
  int h = 1270000,
}) =>
    '<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="4" name="T"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>'
    '<p:xfrm><a:off x="0" y="0"/><a:ext cx="$w" cy="$h"/></p:xfrm>'
    '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">'
    '<a:tbl>$tblPr<a:tblGrid>${cols.map((c) => '<a:gridCol w="$c"/>').join()}</a:tblGrid>$rows</a:tbl>'
    '</a:graphicData></a:graphic></p:graphicFrame>';

String _tc(String text, {String attrs = '', String tcPr = ''}) =>
    '<a:tc$attrs><a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang="en-US"/><a:t>$text</a:t></a:r></a:p></a:txBody><a:tcPr>$tcPr</a:tcPr></a:tc>';

String _tr(List<String> cells, {int h = 635000}) =>
    '<a:tr h="$h">${cells.join()}</a:tr>';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('master and layout decorations', () {
    Future<List<PathOp>> paths({
      String layoutAttrs = '',
      String slideAttrs = '',
    }) async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [_rect(0, 0, 100000, 100000, '0000FF', id: 5)],
          layoutShapes:
              _rect(0, 0, 200000, 200000, '00FF00', id: 3) +
              sp(
                id: 6,
                nvPr: _ph,
                spPr:
                    '${xfrm(0, 0, 100000, 100000)}${prst('rect')}${solid('123456')}',
              ),
          masterShapes: _rect(0, 0, 300000, 300000, 'FF0000', id: 4),
          layoutAttrs: layoutAttrs,
          slideAttrs: slideAttrs,
        ),
      );
      return r.list.flat.whereType<PathOp>().toList();
    }

    Set<Color?> fills(List<PathOp> ps) => {for (final p in ps) p.paint.fill};

    test('master then layout shapes sit under the slide shapes', () async {
      final ps = await paths();
      expect(ps.map((p) => p.paint.fill).toList(), [
        const Color(0xFFFF0000),
        const Color(0xFF00FF00),
        const Color(0xFF0000FF),
      ]);
      expect(
        fills(ps),
        isNot(contains(const Color(0xFF123456))),
        reason: 'placeholders are not painted',
      );
    });

    test(
      'showMasterSp="0" on the layout hides the master shapes only',
      () async {
        final ps = await paths(layoutAttrs: 'showMasterSp="0"');
        expect(ps.map((p) => p.paint.fill).toList(), [
          const Color(0xFF00FF00),
          const Color(0xFF0000FF),
        ]);
      },
    );

    test(
      'showMasterSp="0" on the slide hides master and layout shapes',
      () async {
        final ps = await paths(slideAttrs: 'showMasterSp="0"');
        expect(ps.map((p) => p.paint.fill).toList(), [const Color(0xFF0000FF)]);
      },
    );
  });

  group('tables', () {
    test('firstRow without a style leaves body cells transparent', () async {
      const darkFill = '<a:solidFill><a:srgbClr val="0F0F0F"/></a:solidFill>';
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            _table(
              tblPr: '<a:tblPr firstRow="1"/>',
              rows:
                  _tr([
                    _tc('Goal', tcPr: darkFill),
                    _tc('Benefit', tcPr: darkFill),
                  ]) +
                  _tr([_tc('Paper to digital'), _tc('Fewer errors')]),
            ),
          ],
        ),
      );
      final fills = r.list.flat.whereType<FillRectOp>().toList();
      expect(fills.where((f) => f.color == const Color(0xFF0F0F0F)).length, 2);
      // The slide background is the only other rectangle fill.
      expect(fills.length, 3);
      expect(
        r.list.flat.whereType<TextOp>().map((t) => t.block.plainText),
        containsAll(['Goal', 'Benefit', 'Paper to digital', 'Fewer errors']),
      );
    });

    test('gridSpan merges cells across the grid', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            _table(
              tblPr: '<a:tblPr/>',
              rows:
                  _tr([
                    _tc('Merged', attrs: ' gridSpan="2"'),
                    _tc('', attrs: ' hMerge="1"'),
                  ]) +
                  _tr([_tc('A'), _tc('B')]),
            ),
          ],
        ),
      );
      final texts = r.list.flat.whereType<TextOp>().toList();
      expect(texts.map((t) => t.block.plainText), ['Merged', 'A', 'B']);
      // The merged cell's text box spans the full 200 pt width.
      expect(texts[0].bounds.width, closeTo(200 - 14.4, 1e-6));
      expect(texts[1].bounds.width, closeTo(100 - 14.4, 1e-6));
    });

    test('rowSpan merges cells down the grid', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            _table(
              tblPr: '<a:tblPr/>',
              rows:
                  _tr([
                    _tc(
                      'Tall',
                      attrs: ' rowSpan="2"',
                      tcPr: '<a:solidFill><a:srgbClr val="FFCC00"/></a:solidFill>',
                    ),
                    _tc('B'),
                  ]) +
                  _tr([_tc('', attrs: ' vMerge="1"'), _tc('D')]),
            ),
          ],
        ),
      );
      final fills = r.list.flat.whereType<FillRectOp>().where(
        (f) => f.color == const Color(0xFFFFCC00),
      );
      expect(fills.single.rect.height, closeTo(100, 1e-6));
      expect(fills.single.rect.width, closeTo(100, 1e-6));
    });

    test(
      'the default Medium Style 2 bands rows from the theme accent',
      () async {
        final r = await renderSlide(
          deckOf(
            slideShapes: [
              _table(
                rows:
                    _tr([_tc('H1'), _tc('H2')]) +
                    _tr([_tc('a'), _tc('b')]) +
                    _tr([_tc('c'), _tc('d')]),
                h: 1905000,
                tblPr: '<a:tblPr firstRow="1" bandRow="1"><a:tableStyleId>{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}</a:tableStyleId></a:tblPr>',
              ),
            ],
          ),
        );
        final fills = r.list.flat.whereType<FillRectOp>().skip(1).toList();
        // Header: accent1; first body row: accent1 tint 40%; second: tint 20%.
        expect(fills[0].color, const Color(0xFF4472C4));
        // Office tints in linear light: accent1 4472C4 at 40% / 20%.
        double lin(int v) {
          final c = v / 255;
          return c <= 0.04045
              ? c / 12.92
              : math.pow((c + 0.055) / 1.055, 2.4) as double;
        }

        int srgb(double l) {
          final v = l <= 0.0031308
              ? l * 12.92
              : 1.055 * math.pow(l, 1 / 2.4) - 0.055;
          return (v * 255).round();
        }

        Color tint(double f) => Color.fromARGB(
          255,
          srgb(lin(0x44) * f + (1 - f)),
          srgb(lin(0x72) * f + (1 - f)),
          srgb(lin(0xC4) * f + (1 - f)),
        );
        expect(fills[2].color, tint(0.4));
        expect(fills[4].color, tint(0.2));
        // Header text is white and bold; body text is dark.
        final texts = r.list.flat.whereType<TextOp>().toList();
        expect(
          texts[0].block.paras.single.firstStyle.color,
          const Color(0xFFFFFFFF),
        );
        expect(texts[0].block.paras.single.firstStyle.bold, isTrue);
        expect(
          texts[2].block.paras.single.firstStyle.color,
          const Color(0xFF000000),
        );
        // White 1 pt grid, and a 3 pt rule under the header.
        final lines = r.list.flat.whereType<PathOp>().toList();
        expect(lines, isNotEmpty);
        expect(
          lines.every((l) => l.paint.stroke == const Color(0xFFFFFFFF)),
          isTrue,
        );
        expect(lines.any((l) => l.paint.strokeWidth == 3), isTrue);
      },
    );

    test('explicit cell fill, borders, margins and anchor win', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            _table(
              tblPr: '<a:tblPr><a:tableStyleId>{2D5ABB26-0587-4C30-8999-92F81FD0307C}</a:tableStyleId></a:tblPr>',
              cols: const [2540000],
              rows: _tr([
                _tc(
                  'Cell',
                  tcPr:
                      '<a:lnL w="25400"><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></a:lnL>'
                      '<a:lnB w="12700"><a:noFill/></a:lnB>'
                      '<a:solidFill><a:srgbClr val="00FF00"/></a:solidFill>',
                ).replaceFirst(
                  '<a:tcPr>',
                  '<a:tcPr marL="127000" marT="254000" anchor="ctr">',
                ),
              ], h: 1270000),
            ),
          ],
        ),
      );
      expect(
        r.list.flat.whereType<FillRectOp>().skip(1).single.color,
        const Color(0xFF00FF00),
      );
      final lines = r.list.flat.whereType<PathOp>().toList();
      // Only the left border: bottom is noFill, others unstated under a
      // "No Style, No Grid" table.
      expect(lines, hasLength(1));
      expect(lines.single.paint.stroke, const Color(0xFFFF0000));
      expect(lines.single.paint.strokeWidth, 2);
      final t = r.list.flat.whereType<TextOp>().single;
      expect(t.bounds.left, closeTo(10, 1e-6));
      expect(t.bounds.top, closeTo(20, 1e-6));
      expect(t.block.vAlign, TextVAlign.middle);
    });

    test('a style defined in tableStyles.xml is used', () async {
      const id = '{AAAAAAAA-0000-0000-0000-000000000001}';
      final bytes = deckOf(
        slideShapes: [
          _table(
            tblPr: '<a:tblPr><a:tableStyleId>$id</a:tableStyleId></a:tblPr>',
            cols: const [2540000],
            rows: _tr([_tc('x')], h: 1270000),
          ),
        ],
        media: {
          'ppt/tableStyles.xml':
              '<a:tblStyleLst xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" def="$id">'
              '<a:tblStyle styleId="$id" styleName="Mine"><a:wholeTbl>'
              '<a:tcTxStyle><a:fontRef idx="minor"><a:prstClr val="black"/></a:fontRef><a:srgbClr val="990000"/></a:tcTxStyle>'
              '<a:tcStyle><a:tcBdr><a:bottom><a:ln w="19050"><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></a:ln></a:bottom></a:tcBdr>'
              '<a:fill><a:solidFill><a:srgbClr val="EEEEEE"/></a:solidFill></a:fill></a:tcStyle>'
              '</a:wholeTbl></a:tblStyle></a:tblStyleLst>',
        },
      );
      final r = await renderSlide(bytes);
      expect(
        r.list.flat.whereType<FillRectOp>().skip(1).single.color,
        const Color(0xFFEEEEEE),
      );
      final line = r.list.flat.whereType<PathOp>().single;
      expect(line.paint.stroke, const Color(0xFF0000FF));
      expect(
        r.list.flat
            .whereType<TextOp>()
            .single
            .block
            .paras
            .single
            .firstStyle
            .color,
        const Color(0xFF990000),
      );
    });
  });
}
