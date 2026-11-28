import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/office_handle.dart';
import 'package:office_viewer/src/engines/office/pipeline/open_pipeline.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_inheritance.dart';

import 'helpers/display_list_util.dart';
import 'helpers/ooxml_zip.dart';

const _emuPt = 12700;

/// Opens [bytes] and returns the first part's display list.
Future<DisplayList> _firstList(Uint8List bytes) async {
  final handle = await OfficeSuiteEngine().open(
    DocumentSource.bytes(bytes, fileName: 'a.pptx'),
  );
  addTearDown(handle.close);
  return (handle as PptxHandle).slides.first.display;
}

void expectRect(Rect actual, Rect expected, {double tol = 0.01}) {
  expect(actual.left, closeTo(expected.left, tol), reason: '$actual left');
  expect(actual.top, closeTo(expected.top, tol), reason: '$actual top');
  expect(actual.width, closeTo(expected.width, tol), reason: '$actual width');
  expect(
    actual.height,
    closeTo(expected.height, tol),
    reason: '$actual height',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PPTX groups', () {
    test('group offset is applied exactly once', () async {
      // Group at (100,50)pt, children expressed in slide coordinates
      // (chOff == off, chExt == ext). Child at (120,70) 40x20pt.
      final bytes = pptxOf([
        pptxSld(
          pptxGroup(
            pptxRect(
              x: 120 * _emuPt,
              y: 70 * _emuPt,
              w: 40 * _emuPt,
              h: 20 * _emuPt,
            ),
            x: 100 * _emuPt,
            y: 50 * _emuPt,
            w: 200 * _emuPt,
            h: 100 * _emuPt,
          ),
        ),
      ]);
      final list = await _firstList(bytes);
      expectRect(
        filledPathBounds(list).single,
        const Rect.fromLTWH(120, 70, 40, 20),
      );
    });

    test(
      'group child scale (chExt != ext) and nested groups compose',
      () async {
        // Outer group: off (100,100) ext 200x100, child space 100x50 at (0,0)
        // -> scale 2. Child rect (10,10) 20x10 child units -> (120,120) 40x20.
        final bytes = pptxOf([
          pptxSld(
            pptxGroup(
              pptxRect(
                x: 10 * _emuPt,
                y: 10 * _emuPt,
                w: 20 * _emuPt,
                h: 10 * _emuPt,
              ),
              x: 100 * _emuPt,
              y: 100 * _emuPt,
              w: 200 * _emuPt,
              h: 100 * _emuPt,
              chX: 0,
              chY: 0,
              chW: 100 * _emuPt,
              chH: 50 * _emuPt,
            ),
          ),
        ]);
        final list = await _firstList(bytes);
        expectRect(
          filledPathBounds(list).single,
          const Rect.fromLTWH(120, 120, 40, 20),
        );
      },
    );

    test('nested group offsets are not accumulated twice', () async {
      final inner = pptxGroup(
        pptxRect(
          x: 30 * _emuPt,
          y: 30 * _emuPt,
          w: 10 * _emuPt,
          h: 10 * _emuPt,
        ),
        x: 20 * _emuPt,
        y: 20 * _emuPt,
        w: 50 * _emuPt,
        h: 50 * _emuPt,
      );
      final bytes = pptxOf([
        pptxSld(
          pptxGroup(
            inner,
            x: 10 * _emuPt,
            y: 10 * _emuPt,
            w: 100 * _emuPt,
            h: 100 * _emuPt,
          ),
        ),
      ]);
      final list = await _firstList(bytes);
      expectRect(
        filledPathBounds(list).single,
        const Rect.fromLTWH(30, 30, 10, 10),
      );
    });
  });

  group('PPTX rotation / flip pivot', () {
    test(
      'rotated shape at a non-zero offset pivots on its own centre',
      () async {
        // 100x50 at (100,100), rotated 90deg: centre stays (150,125), the
        // bounds become 50x100 -> (125,75).
        final bytes = pptxOf([
          pptxSld(
            pptxRect(
              x: 100 * _emuPt,
              y: 100 * _emuPt,
              w: 100 * _emuPt,
              h: 50 * _emuPt,
              rot: 90 * 60000,
            ),
          ),
        ]);
        final list = await _firstList(bytes);
        expectRect(
          filledPathBounds(list).single,
          const Rect.fromLTWH(125, 75, 50, 100),
        );
      },
    );

    test(
      'flipped shape keeps its slot; 180deg rotation keeps bounds',
      () async {
        final bytes = pptxOf([
          pptxSld(
            pptxRect(
                  x: 40 * _emuPt,
                  y: 60 * _emuPt,
                  w: 100 * _emuPt,
                  h: 50 * _emuPt,
                  attrs: ' flipH="1" flipV="1"',
                ) +
                pptxRect(
                  x: 300 * _emuPt,
                  y: 200 * _emuPt,
                  w: 80 * _emuPt,
                  h: 30 * _emuPt,
                  id: 3,
                  rot: 180 * 60000,
                ),
          ),
        ]);
        final list = await _firstList(bytes);
        final bounds = filledPathBounds(list);
        expectRect(bounds[0], const Rect.fromLTWH(40, 60, 100, 50));
        expectRect(bounds[1], const Rect.fromLTWH(300, 200, 80, 30));
      },
    );
  });

  group('PPTX hidden slides', () {
    test('show="0" on p:sld hides the slide', () async {
      final parsed = await const PptxParser().parse(
        PackageReader.open(
          pptxOf([
            pptxSld(pptxRect(x: 0, y: 0, w: _emuPt * 10, h: _emuPt * 10)),
            pptxSld(
              pptxRect(x: 0, y: 0, w: _emuPt * 20, h: _emuPt * 20),
              attrs: 'show="0"',
            ),
            pptxSld(pptxRect(x: 0, y: 0, w: _emuPt * 30, h: _emuPt * 30)),
          ]),
        ),
      );
      expect(parsed.slides, hasLength(2));
      expect(parsed.slides[1].shapes.single.transform.width, 30);
    });

    test('engine skips hidden slides', () async {
      final handle = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          pptxOf([
            pptxSld(pptxRect(x: 0, y: 0, w: _emuPt * 10, h: _emuPt * 10)),
            pptxSld(
              pptxRect(x: 0, y: 0, w: _emuPt * 20, h: _emuPt * 20),
              attrs: 'show="false"',
            ),
          ]),
          fileName: 'a.pptx',
        ),
      );
      expect(handle.parts, hasLength(1));
      await handle.close();
    });
  });

  group('PPTX inheritance', () {
    test('engine merges placeholder inheritance once per slide', () async {
      final bytes = pptxOf([
        pptxSld(pptxRect(x: 0, y: 0, w: _emuPt * 10, h: _emuPt * 10)),
        pptxSld(pptxRect(x: 0, y: 0, w: _emuPt * 10, h: _emuPt * 10)),
        pptxSld(pptxRect(x: 0, y: 0, w: _emuPt * 10, h: _emuPt * 10)),
      ]);
      // The worker pipeline runs inline here so the counter is visible.
      final before = PptxInheritance.mergeCalls;
      final outcome = await runOpenPipeline(
        jobForBytes(bytes, fileName: 'a.pptx'),
      );
      expect(outcome, isA<OpenSuccess>());
      expect(PptxInheritance.mergeCalls - before, 3);
    });
  });

  group('PPTX resource limits', () {
    String nested(int depth) {
      var xml = pptxRect(x: 0, y: 0, w: _emuPt * 10, h: _emuPt * 10);
      for (var i = 0; i < depth; i++) {
        xml = pptxGroup(xml, x: 0, y: 0, w: _emuPt * 100, h: _emuPt * 100);
      }
      return xml;
    }

    test('65 nested groups -> ResourceLimitError', () {
      expect(
        () => OfficeSuiteEngine().open(
          DocumentSource.bytes(
            pptxOf([pptxSld(nested(65))]),
            fileName: 'a.pptx',
          ),
        ),
        throwsA(isA<ResourceLimitError>()),
      );
    });

    test('64 nested groups are still accepted', () async {
      final handle = await OfficeSuiteEngine().open(
        DocumentSource.bytes(pptxOf([pptxSld(nested(64))]), fileName: 'a.pptx'),
      );
      expect(handle.parts, hasLength(1));
      await handle.close();
    });

    test('maxSlideShapes is enforced', () {
      final shapes = [
        for (var i = 0; i < 6; i++)
          pptxRect(x: 0, y: 0, w: _emuPt, h: _emuPt, id: 10 + i),
      ].join();
      expect(
        () => OfficeSuiteEngine(limits: const ResourceLimits(maxSlideShapes: 5))
            .open(
              DocumentSource.bytes(
                pptxOf([pptxSld(shapes)]),
                fileName: 'a.pptx',
              ),
            ),
        throwsA(isA<ResourceLimitError>()),
      );
      // Exactly at the limit is fine.
      expect(
        OfficeSuiteEngine(limits: const ResourceLimits(maxSlideShapes: 6)).open(
          DocumentSource.bytes(pptxOf([pptxSld(shapes)]), fileName: 'a.pptx'),
        ),
        completes,
      );
    });
  });
}
