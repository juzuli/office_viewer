// P9a: floating images and text boxes: anchored position (page / margin /
// column / paragraph), wrap (top and bottom, square), behind text, and
// DrawingML text boxes.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/display_list_util.dart';
import 'helpers/ooxml_zip.dart';
import 'helpers/png.dart';

const _lorem =
    'The quick brown fox jumps over the lazy dog while the five boxing '
    'wizards jump quickly and a pack of liquor jugs sits on the table. ';

int _emu(double pt) => (pt * 12700).round();

String _pic(String inner, {double w = 100, double h = 80}) =>
    '<w:r><w:drawing>$inner</w:drawing></w:r>';

String _anchor({
  double w = 100,
  double h = 80,
  String relH = 'margin',
  String posH = '<wp:posOffset>0</wp:posOffset>',
  String relV = 'paragraph',
  String posV = '<wp:posOffset>0</wp:posOffset>',
  String wrap = '<wp:wrapSquare wrapText="bothSides"/>',
  bool behind = false,
  String graphic = '',
}) =>
    '<wp:anchor distT="0" distB="0" distL="114300" distR="114300" '
    'simplePos="0" relativeHeight="1" behindDoc="${behind ? 1 : 0}" locked="0" '
    'layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/>'
    '<wp:positionH relativeFrom="$relH">$posH</wp:positionH>'
    '<wp:positionV relativeFrom="$relV">$posV</wp:positionV>'
    '<wp:extent cx="${_emu(w)}" cy="${_emu(h)}"/>$wrap'
    '<wp:docPr id="1" name="Float"/>$graphic</wp:anchor>';

String _picGraphic() =>
    '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
    '<pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="p"/><pic:cNvPicPr/></pic:nvPicPr>'
    '<pic:blipFill><a:blip r:embed="rId5"/></pic:blipFill><pic:spPr/></pic:pic>'
    '</a:graphicData></a:graphic>';

String _boxGraphic(String paragraphs, {String sp = ''}) =>
    '<a:graphic><a:graphicData uri="http://schemas.microsoft.com/office/word/2010/wordprocessingShape">'
    '<wps:wsp><wps:cNvSpPr txBox="1"/><wps:spPr>$sp</wps:spPr>'
    '<wps:txbx><w:txbxContent>$paragraphs</w:txbxContent></wps:txbx>'
    '<wps:bodyPr lIns="0" tIns="0" rIns="0" bIns="0"/></wps:wsp></a:graphicData></a:graphic>';

String _p(String text, {String extra = ''}) =>
    '<w:p>$extra<w:r><w:t xml:space="preserve">$text</w:t></w:r></w:p>';

DocxPaginator _paginate(String body) {
  final bytes = docxOf(
    body: body,
    rels: [('rId5', 'image', 'media/i.png')],
    extra: {'word/media/i.png': solidPng(200, 40, 40, w: 20, h: 16)},
  );
  return DocxPaginator(
    const DocxParser().parse(PackageReader.open(bytes)),
    FontRegistry.instance,
  )..runToCompletion();
}

List<PlacedText> _texts(DocxPaginator p, [int page = 0]) => [
  for (final t in placedTexts(p.pages[page].display))
    if (t.text.isNotEmpty) t,
];

Rect _imageRect(DocxPaginator p) =>
    p.pages.first.ops.whereType<ImageOp>().single.dst;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('position', () {
    test('relative to the page, with an offset', () {
      final p = _paginate(
        _p(
          'x',
          extra: _pic(
            _anchor(
              relH: 'page',
              posH: '<wp:posOffset>${_emu(200)}</wp:posOffset>',
              relV: 'page',
              posV: '<wp:posOffset>${_emu(300)}</wp:posOffset>',
              graphic: _picGraphic(),
            ),
          ),
        ),
      );
      final r = _imageRect(p);
      expect(r.left, 200);
      expect(r.top, 300);
      expect(r.size, const Size(100, 80));
    });

    test('aligned to the margin box: right and bottom', () {
      final p = _paginate(
        _p(
          'x',
          extra: _pic(
            _anchor(
              relH: 'margin',
              posH: '<wp:align>right</wp:align>',
              relV: 'margin',
              posV: '<wp:align>bottom</wp:align>',
              graphic: _picGraphic(),
            ),
          ),
        ),
      );
      final r = _imageRect(p);
      expect(r.right, 540);
      expect(r.bottom, 720);
    });

    test('centred on the page', () {
      final p = _paginate(
        _p(
          'x',
          extra: _pic(
            _anchor(
              relH: 'page',
              posH: '<wp:align>center</wp:align>',
              relV: 'page',
              posV: '<wp:align>center</wp:align>',
              graphic: _picGraphic(),
            ),
          ),
        ),
      );
      final r = _imageRect(p);
      expect(r.center.dx, closeTo(306, 0.5));
      expect(r.center.dy, closeTo(396, 0.5));
    });

    test('relative to the paragraph it is anchored in', () {
      final p = _paginate(
        _p('first') +
            _p(
              'anchored here',
              extra: _pic(
                _anchor(
                  posV: '<wp:posOffset>${_emu(10)}</wp:posOffset>',
                  wrap: '<wp:wrapNone/>',
                  graphic: _picGraphic(),
                ),
              ),
            ),
      );
      final anchored = _texts(p).firstWhere((t) => t.text == 'anchored here');
      expect(_imageRect(p).top, closeTo(anchored.rect.top + 10, 0.5));
    });

    test('behind text goes under the text ops', () {
      final p = _paginate(
        _p(
          'text',
          extra: _pic(
            _anchor(
              behind: true,
              wrap: '<wp:wrapNone/>',
              graphic: _picGraphic(),
            ),
          ),
        ),
      );
      final ops = p.pages.first.ops;
      expect(ops[1], isA<ImageOp>());
      expect(ops.indexWhere((o) => o is TextOp), greaterThan(1));
    });

    test('a floating image does not split the paragraph text', () {
      final p = _paginate(
        '<w:p><w:r><w:t>before </w:t></w:r>'
        '${_pic(_anchor(wrap: '<wp:wrapNone/>', graphic: _picGraphic()))}'
        '<w:r><w:t>after</w:t></w:r></w:p>',
      );
      expect(_texts(p).single.text, 'before after');
    });
  });

  group('wrap', () {
    test('top and bottom: the text below starts under the picture', () {
      final p = _paginate(
        _p(
          'caption',
          extra: _pic(
            _anchor(
              h: 120,
              posV: '<wp:posOffset>0</wp:posOffset>',
              wrap: '<wp:wrapTopAndBottom/>',
              graphic: _picGraphic(),
            ),
          ),
        ),
      );
      final t = _texts(p).single;
      expect(t.rect.top, greaterThanOrEqualTo(_imageRect(p).bottom - 0.5));
    });

    test('square: text beside a right-aligned picture is narrower', () {
      final p = _paginate(
        _p(
          'Wrapped $_lorem$_lorem$_lorem',
          extra: _pic(
            _anchor(
              w: 150,
              h: 100,
              posH: '<wp:align>right</wp:align>',
              graphic: _picGraphic(),
            ),
          ),
        ),
      );
      final t = _texts(p).first;
      final img = _imageRect(p);
      // 468 pt text area minus the picture (150 pt) and its 9 pt spacing.
      expect(t.rect.left, closeTo(72, 0.5));
      expect(t.rect.right, lessThanOrEqualTo(img.left + 0.5));
      expect(t.rect.width, closeTo(468 - 150 - 9, 1));
    });

    test('square: a left-aligned picture pushes the text to its right', () {
      final p = _paginate(
        _p(
          'Wrapped $_lorem$_lorem',
          extra: _pic(
            _anchor(
              w: 100,
              h: 60,
              posH: '<wp:align>left</wp:align>',
              graphic: _picGraphic(),
            ),
          ),
        ),
      );
      final t = _texts(p).first;
      expect(t.rect.left, closeTo(72 + 100 + 9, 1));
    });

    test('paragraphs below the picture use the full width again', () {
      final p = _paginate(
        _p(
              'short',
              extra: _pic(
                _anchor(
                  w: 150,
                  h: 30,
                  posH: '<wp:align>right</wp:align>',
                  graphic: _picGraphic(),
                ),
              ),
            ) +
            [for (var i = 0; i < 6; i++) _p('later $i $_lorem')].join(),
      );
      final later = _texts(p).where((t) => t.text.startsWith('later')).toList();
      expect(later.last.rect.width, closeTo(468, 0.5));
    });

    test('none: text runs under the picture unchanged', () {
      final p = _paginate(
        _p(
          'Plain $_lorem',
          extra: _pic(_anchor(wrap: '<wp:wrapNone/>', graphic: _picGraphic())),
        ),
      );
      expect(_texts(p).single.rect.width, closeTo(468, 0.5));
    });
  });

  group('text boxes', () {
    test('an anchored text box draws its fill, border and text', () {
      final p = _paginate(
        _p(
          'body',
          extra: _pic(
            _anchor(
              w: 200,
              h: 60,
              relH: 'page',
              posH: '<wp:posOffset>${_emu(100)}</wp:posOffset>',
              relV: 'page',
              posV: '<wp:posOffset>${_emu(400)}</wp:posOffset>',
              wrap: '<wp:wrapNone/>',
              graphic: _boxGraphic(
                _p('Inside the box'),
                sp:
                    '<a:solidFill><a:srgbClr val="FFEEAA"/></a:solidFill>'
                    '<a:ln w="12700"><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></a:ln>',
              ),
            ),
          ),
        ),
      );
      final fills = p.pages.first.ops.whereType<FillRectOp>();
      expect(
        fills.where((o) => o.color == const Color(0xFFFFEEAA)).single.rect,
        const Rect.fromLTWH(100, 400, 200, 60),
      );
      expect(
        fills.where((o) => o.color == const Color(0xFFFF0000)),
        hasLength(4),
      );
      final text = _texts(p).firstWhere((t) => t.text == 'Inside the box');
      expect(text.rect.left, closeTo(100, 0.5));
      expect(text.rect.top, closeTo(400, 0.5));
    });

    test('long text in a box wraps inside the box width and is clipped', () {
      final p = _paginate(
        _p(
          'body',
          extra: _pic(
            _anchor(
              w: 150,
              h: 40,
              relH: 'page',
              relV: 'page',
              posH: '<wp:posOffset>${_emu(50)}</wp:posOffset>',
              posV: '<wp:posOffset>${_emu(500)}</wp:posOffset>',
              wrap: '<wp:wrapNone/>',
              graphic: _boxGraphic(_p(_lorem * 4)),
            ),
          ),
        ),
      );
      final group = p.pages.first.ops.whereType<GroupOp>().single;
      expect(group.clip, const Rect.fromLTWH(0, 0, 150, 40));
      final t = _texts(p).firstWhere((t) => t.text.startsWith('The quick'));
      expect(t.rect.width, closeTo(150, 0.5));
    });

    test('an inline text box takes its place in the flow', () {
      final p = _paginate(
        _p('before') +
            '<w:p><w:r><w:drawing><wp:inline>'
                '<wp:extent cx="${_emu(120)}" cy="${_emu(30)}"/>'
                '${_boxGraphic(_p('boxed'))}</wp:inline></w:drawing></w:r></w:p>'
                '${_p('after')}',
      );
      final texts = _texts(p);
      final boxed = texts.firstWhere((t) => t.text == 'boxed');
      final after = texts.firstWhere((t) => t.text == 'after');
      expect(boxed.rect.left, closeTo(72, 0.5));
      expect(after.rect.top, greaterThanOrEqualTo(boxed.rect.top + 30 - 1));
    });

    test('mc:AlternateContent picks the DrawingML box, not the VML fallback', () {
      final p = _paginate(
        '<w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps">'
        '<w:drawing>${_anchor(w: 100, h: 30, wrap: '<wp:wrapNone/>', graphic: _boxGraphic(_p('real box')))}</w:drawing>'
        '</mc:Choice><mc:Fallback><w:pict><v:shape xmlns:v="urn:schemas-microsoft-com:vml">'
        '<v:textbox><w:txbxContent>${_p('fallback box')}</w:txbxContent></v:textbox></v:shape></w:pict>'
        '</mc:Fallback></mc:AlternateContent></w:r></w:p>',
      );
      final all = _texts(p).map((t) => t.text).toList();
      expect(all, contains('real box'));
      expect(all, isNot(contains('fallback box')));
    });
  });
}
