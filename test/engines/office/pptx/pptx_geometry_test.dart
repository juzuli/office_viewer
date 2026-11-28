import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/model/path_data.dart';
import 'package:office_viewer/src/engines/office/ooxml/drawing/shapes.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/preset_geometry/presets.dart';

import '../helpers/pptx_deck.dart';

const _box = Rect.fromLTWH(10, 20, 200, 100);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('preset geometry', () {
    const names = [
      'rect',
      'roundRect',
      'snip1Rect',
      'snip2SameRect',
      'snip2DiagRect',
      'snipRoundRect',
      'round1Rect',
      'round2SameRect',
      'round2DiagRect',
      'ellipse',
      'triangle',
      'rtTriangle',
      'diamond',
      'parallelogram',
      'trapezoid',
      'pentagon',
      'hexagon',
      'heptagon',
      'octagon',
      'decagon',
      'dodecagon',
      'chevron',
      'homePlate',
      'plus',
      'frame',
      'donut',
      'noSmoking',
      'blockArc',
      'arc',
      'pie',
      'chord',
      'moon',
      'teardrop',
      'cube',
      'can',
      'bevel',
      'foldedCorner',
      'smileyFace',
      'heart',
      'lightningBolt',
      'sun',
      'cloud',
      'star4',
      'star5',
      'star6',
      'star7',
      'star8',
      'star10',
      'star12',
      'star16',
      'star24',
      'star32',
      'rightArrow',
      'leftArrow',
      'upArrow',
      'downArrow',
      'leftRightArrow',
      'upDownArrow',
      'quadArrow',
      'bentArrow',
      'bentUpArrow',
      'uturnArrow',
      'curvedRightArrow',
      'notchedRightArrow',
      'wedgeRectCallout',
      'wedgeRoundRectCallout',
      'wedgeEllipseCallout',
      'borderCallout1',
      'leftBracket',
      'rightBracket',
      'leftBrace',
      'rightBrace',
      'bracketPair',
      'bracePair',
      'line',
      'straightConnector1',
      'bentConnector2',
      'bentConnector3',
      'bentConnector4',
      'bentConnector5',
      'curvedConnector2',
      'curvedConnector3',
      'curvedConnector4',
      'curvedConnector5',
      'flowChartProcess',
      'flowChartDecision',
      'flowChartTerminator',
      'flowChartData',
      'flowChartDocument',
      'flowChartPredefinedProcess',
      'flowChartPreparation',
      'flowChartConnector',
      'flowChartDelay',
      'flowChartMagneticDisk',
      'flowChartOffpageConnector',
      'mathPlus',
      'mathMinus',
      'mathEqual',
      'mathMultiply',
      'plaque',
      'corner',
    ];

    test('every common preset builds a finite, non-empty path in its box', () {
      for (final name in names) {
        expect(presetKnown(name), isTrue, reason: name);
        final p = presetPath(name, _box);
        expect(p.isEmpty, isFalse, reason: name);
        for (final v in p.coords) {
          expect(v.isFinite, isTrue, reason: name);
        }
        final b = p.bounds;
        // Control points may overshoot slightly; nothing may be far outside.
        expect(
          b.inflate(0.5).contains(_box.center),
          isTrue,
          reason: '$name should cover the box centre area: $b',
        );
        expect(b.width, lessThanOrEqualTo(_box.width * 1.6), reason: name);
        expect(b.height, lessThanOrEqualTo(_box.height * 1.7), reason: name);
      }
    });

    test('an unknown preset falls back to the rectangle', () {
      expect(presetKnown('madeUpShape'), isFalse);
      final p = presetPath('madeUpShape', _box);
      expect(p.bounds, _box);
    });

    test('roundRect honours adj', () {
      final small = presetPath('roundRect', _box, adjust: {'adj': 5000});
      final big = presetPath('roundRect', _box, adjust: {'adj': 50000});
      // The corner arc ends on the top edge, `radius` in from the left.
      expect(small.coords[4], closeTo(_box.left + 100 * 0.05, 0.01));
      expect(big.coords[4], closeTo(_box.left + 50, 0.01));
    });

    test('triangle apex follows adj; rightArrow head follows adj2', () {
      final t = presetPath('triangle', _box, adjust: {'adj': 25000});
      expect(t.coords[0], closeTo(_box.left + 50, 0.01));
      final a = presetPath('rightArrow', _box, adjust: {'adj2': 100000});
      // Head base at width - ss * 100% = 200 - 100.
      expect(
        a.coords.where((_) => true).toList().sublist(4, 6)[0],
        closeTo(_box.right - 100, 0.01),
      );
    });

    test('star5 has ten vertices on a ratio set by adj', () {
      final s = presetPath('star5', _box, adjust: {'adj': 50000});
      expect(s.verbs.where((v) => v == PathVerb.lineTo), hasLength(9));
      // With adj 50000 inner and outer radii are equal: a decagon-like ring.
      final cx = _box.center.dx;
      final d0 = (s.coords[0] - cx).abs();
      expect(d0, lessThan(1));
    });

    test('line runs corner to corner, not along the middle', () {
      final p = presetPath('line', _box);
      expect(p.coords.sublist(0, 4), [
        _box.left,
        _box.top,
        _box.right,
        _box.bottom,
      ]);
    });

    test('bentConnector3 elbows at adj1', () {
      final p = presetPath('bentConnector3', _box, adjust: {'adj1': 25000});
      expect(p.coords[2], closeTo(_box.left + 50, 0.01)); // first elbow x
      expect(p.coords[4], closeTo(_box.left + 50, 0.01));
    });

    test('closed-ness: lines and arcs are open, others closed', () {
      expect(presetIsClosed('line'), isFalse);
      expect(presetIsClosed('bentConnector3'), isFalse);
      expect(presetIsClosed('arc'), isFalse);
      expect(presetIsClosed('rect'), isTrue);
      expect(presetIsClosed('star5'), isTrue);
    });

    test('wedge callout tail reaches the adjust point', () {
      final p = presetPath(
        'wedgeRectCallout',
        _box,
        adjust: {'adj1': -20833, 'adj2': 62500},
      );
      final tipX = _box.center.dx + 200 * -0.20833;
      final tipY = _box.center.dy + 100 * 0.625;
      var found = false;
      for (var i = 0; i + 1 < p.coords.length; i += 2) {
        if ((p.coords[i] - tipX).abs() < 0.1 &&
            (p.coords[i + 1] - tipY).abs() < 0.1) {
          found = true;
        }
      }
      expect(found, isTrue);
    });

    test('blockArc is a ring segment: outer arc and inner arc', () {
      final p = presetPath(
        'blockArc',
        _box,
        adjust: {'adj1': 10800000, 'adj2': 0, 'adj3': 25000},
      );
      expect(
        p.verbs.where((v) => v == PathVerb.cubicTo).length,
        greaterThan(2),
      );
      expect(p.verbs.last, PathVerb.close);
    });
  });

  group('custom geometry', () {
    String cust(String paths, {String gd = '', String av = ''}) =>
        '<a:custGeom><a:avLst>$av</a:avLst><a:gdLst>$gd</a:gdLst><a:ahLst/><a:cxnLst/>'
        '<a:rect l="0" t="0" r="r" b="b"/><a:pathLst>$paths</a:pathLst></a:custGeom>';

    Future<PptxShape> parseShape(String spPrInner) async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [sp(spPr: '${xfrm(0, 0, 2540000, 1270000)}$spPrInner')],
        ),
      );
      return r.doc.slides.single.shapes.single as PptxShape;
    }

    test('moveTo / lnTo / cubicBezTo / close scale to the shape', () async {
      final shape = await parseShape(
        cust(
          '<a:path w="100" h="50"><a:moveTo><a:pt x="0" y="0"/></a:moveTo>'
          '<a:lnTo><a:pt x="100" y="0"/></a:lnTo>'
          '<a:cubicBezTo><a:pt x="100" y="25"/><a:pt x="50" y="50"/><a:pt x="0" y="50"/></a:cubicBezTo>'
          '<a:close/></a:path>',
        ),
      );
      final g = shape.customGeometry!;
      expect(g.paths, hasLength(1));
      expect(g.paths.single.width, 100);
      expect(g.paths.single.path.verbs, [
        PathVerb.moveTo,
        PathVerb.lineTo,
        PathVerb.cubicTo,
        PathVerb.close,
      ]);

      // Laid out: the 100x50 path fills the 200x100 pt shape.
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            sp(
              spPr:
                  '${xfrm(0, 0, 2540000, 1270000)}${cust('<a:path w="100" h="50"><a:moveTo><a:pt x="0" y="0"/></a:moveTo><a:lnTo><a:pt x="100" y="50"/></a:lnTo><a:lnTo><a:pt x="0" y="50"/></a:lnTo><a:close/></a:path>')}${solid('FF0000')}',
            ),
          ],
        ),
      );
      final path = r.list.flat.whereType<PathOp>().single;
      expect(path.path.bounds.width, closeTo(200, 0.01));
      expect(path.path.bounds.height, closeTo(100, 0.01));
      expect(path.paint.fill, const Color(0xFFFF0000));
    });

    test('arcTo starts at the current point and sweeps', () async {
      final shape = await parseShape(
        cust(
          '<a:path w="100" h="100"><a:moveTo><a:pt x="100" y="50"/></a:moveTo>'
          '<a:arcTo wR="50" hR="50" stAng="0" swAng="10800000"/><a:close/></a:path>',
        ),
      );
      final p = shape.customGeometry!.paths.single.path;
      // A half circle from (100,50) round to (0,50): x reaches 0, y reaches 100.
      expect(p.bounds.left, closeTo(0, 0.5));
      expect(p.bounds.bottom, closeTo(100, 0.5));
      expect(p.bounds.right, closeTo(100, 0.5));
    });

    test('guides and adjusts evaluate (*/ +- ?: pin)', () async {
      final shape = await parseShape(
        cust(
          '<a:path><a:moveTo><a:pt x="l" y="t"/></a:moveTo>'
          '<a:lnTo><a:pt x="x1" y="y1"/></a:lnTo><a:lnTo><a:pt x="r" y="b"/></a:lnTo></a:path>',
          av: '<a:gd name="adj" fmla="val 25000"/>',
          gd:
              '<a:gd name="x1" fmla="*/ w adj 100000"/>'
              '<a:gd name="y1" fmla="pin 0 h hd2"/>',
        ),
      );
      final p = shape.customGeometry!.paths.single;
      // Path without w/h uses the shape extent in EMU.
      expect(p.width, 2540000);
      expect(p.path.coords[2], closeTo(2540000 * 0.25, 1));
      expect(p.path.coords[3], closeTo(635000, 1)); // pinned to hd2
    });

    test('fill none and stroke 0 are kept', () async {
      final shape = await parseShape(
        cust(
          '<a:path w="10" h="10" fill="none" stroke="0"><a:moveTo><a:pt x="0" y="0"/></a:moveTo>'
          '<a:lnTo><a:pt x="10" y="10"/></a:lnTo></a:path>',
        ),
      );
      final g = shape.customGeometry!.paths.single;
      expect(g.fill, isFalse);
      expect(g.stroke, isFalse);
    });
  });

  group('connectors', () {
    String cxn(String spPr, {String style = ''}) =>
        '<p:cxnSp><p:nvCxnSpPr><p:cNvPr id="5" name="C"/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr>'
        '<p:spPr>$spPr</p:spPr>$style</p:cxnSp>';

    test('a straight connector draws corner to corner with an arrowhead', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            cxn(
              '${xfrm(1270000, 1270000, 2540000, 1270000)}${prst('straightConnector1')}'
              '<a:ln w="25400"><a:solidFill><a:srgbClr val="00AA00"/></a:solidFill>'
              '<a:tailEnd type="triangle"/></a:ln>',
            ),
          ],
        ),
      );
      final shape = r.doc.slides.single.shapes.single as PptxShape;
      expect(shape.isConnector, isTrue);
      expect(shape.outline!.tail!.type, 'triangle');
      final paths = r.list.flat.whereType<PathOp>().toList();
      // The line itself (stroke only) and a filled arrowhead.
      final line = paths.firstWhere((p) => p.paint.fill == null);
      expect(line.paint.stroke, const Color(0xFF00AA00));
      expect(line.paint.strokeWidth, 2);
      final head = paths.firstWhere((p) => p.paint.fill != null);
      expect(head.paint.fill, const Color(0xFF00AA00));
      // The head's tip is at the end of the line: bottom-right of the box.
      final tipOnEnd = head.path.bounds
          .inflate(0.1)
          .contains(const Offset(200, 100));
      expect(tipOnEnd, isTrue);
    });

    test('flipV mirrors the connector and its head moves with it', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            cxn(
              '${xfrm(0, 0, 2540000, 1270000, attrs: ' flipV="1"')}${prst('line')}'
              '<a:ln w="12700"><a:solidFill><a:srgbClr val="000000"/></a:solidFill>'
              '<a:headEnd type="oval"/></a:ln>',
            ),
          ],
        ),
      );
      final group = r.list.ops.whereType<GroupOp>().single;
      // flipV puts -1 in the y scale of the matrix.
      expect(group.transform![5], -1);
      expect(
        r.list.flat.whereType<PathOp>().where((p) => p.paint.fill != null),
        isNotEmpty,
        reason: 'oval head at the start',
      );
    });

    test('dashed, rounded lines keep dash and cap', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            cxn(
              '${xfrm(0, 0, 2540000, 0)}${prst('line')}'
              '<a:ln w="19050" cap="rnd"><a:solidFill><a:srgbClr val="000000"/></a:solidFill>'
              '<a:prstDash val="dash"/><a:round/></a:ln>',
            ),
          ],
        ),
      );
      final line = r.list.flat.whereType<PathOp>().single;
      expect(line.paint.dash, [4, 3]);
      expect(line.paint.cap, 'rnd');
      expect(line.paint.join, 'round');
    });

    test('a connector takes its line from p:style lnRef', () async {
      final r = await renderSlide(
        deckOf(
          slideShapes: [
            cxn(
              '${xfrm(0, 0, 2540000, 1270000)}${prst('bentConnector3')}',
              style:
                  '<p:style><a:lnRef idx="2"><a:schemeClr val="accent2"/></a:lnRef>'
                  '<a:fillRef idx="0"><a:schemeClr val="accent2"/></a:fillRef>'
                  '<a:effectRef idx="0"><a:schemeClr val="accent2"/></a:effectRef>'
                  '<a:fontRef idx="minor"><a:schemeClr val="tx1"/></a:fontRef></p:style>',
            ),
          ],
        ),
      );
      final line = r.list.flat.whereType<PathOp>().single;
      expect(line.paint.stroke, const Color(0xFFED7D31));
      expect(line.paint.strokeWidth, 1); // lnStyleLst[1] = 12700 EMU
      expect(line.paint.fill, isNull);
    });
  });

  test('preset geometry places a rotated shape through the group matrix', () async {
    final r = await renderSlide(
      deckOf(
        slideShapes: [
          sp(
            spPr:
                '${xfrm(1270000, 1270000, 2540000, 1270000, attrs: ' rot="5400000"')}${prst('rightArrow')}${solid('112233')}',
          ),
        ],
      ),
    );
    final g = r.list.ops.whereType<GroupOp>().single;
    // 90 degrees: cos 0, sin 1.
    expect(g.transform![0], closeTo(math.cos(math.pi / 2), 1e-9));
    expect(g.transform![1], closeTo(1, 1e-9));
    final path = r.list.flat.whereType<PathOp>().single;
    expect(path.paint.fill, const Color(0xFF112233));
    expect(shapeBoundsOk(path), isTrue);
  });
}

bool shapeBoundsOk(PathOp op) => op.path.bounds.width > 0;

// Keep the unused-import linter quiet for helpers shared by this file.
// ignore: unused_element
ShapeFill? _unused;
