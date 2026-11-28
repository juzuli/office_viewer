// Golden tests of the document viewport: the part decoration, the low
// resolution underlay shown while tiles render, and every scroll mode at fit
// and at 300%.
//
// Tagged `golden`: CI runs them with `flutter test --tags golden` on macOS and
// they self-skip elsewhere. Regenerate with:
//
//   flutter test --tags golden --update-goldens test/view/view_goldens_test.dart
//
// The comparator (0.5% pixel tolerance) is installed by
// test/flutter_test_config.dart.
@Tags(['golden'])
library;

import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

import 'view_harness.dart';

final Object _skip = Platform.isMacOS
    ? false
    : 'Goldens are rendered on macOS only (run with --tags golden there).';

/// Pages whose base image arrives but whose sharp tiles never do: what the
/// reader sees while tiles render (the scaled underlay). With [transparent]
/// every tile is empty, so only the paper decoration shows.
class _UnderlayEngine extends FakeOfficeEngine {
  _UnderlayEngine({this.transparent = false}) : super(partCount: 3);

  final bool transparent;

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    final inner = await super.open(source, options: options);
    return _UnderlayHandle(inner, transparent: transparent);
  }
}

class _UnderlayHandle extends OfficeDocumentHandle {
  _UnderlayHandle(this.inner, {required this.transparent});
  final OfficeDocumentHandle inner;
  final bool transparent;

  @override
  OfficeFormat get format => inner.format;
  @override
  List<PartInfo> get parts => inner.parts;
  @override
  bool get isClosed => inner.isClosed;
  @override
  Future<void> close() => inner.close();

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) async {
    final isBase = request.region == Offset.zero & parts.first.size;
    if (transparent) {
      final w = (request.region.width * request.scale).round();
      final h = (request.region.height * request.scale).round();
      return PixelTile(pixels: Uint8List(w * h * 4), width: w, height: h);
    }
    if (!isBase) {
      await cancel!.whenCancelled;
      throw const OperationCancelledException();
    }
    final w = (request.region.width * request.scale).round();
    final h = (request.region.height * request.scale).round();
    final data = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        // A soft blue-to-white gradient with stripes standing for text.
        final stripe = (y ~/ 6).isEven && x > w ~/ 8 && x < w * 7 ~/ 8;
        data[o] = stripe ? 70 : 235;
        data[o + 1] = stripe ? 90 : 240;
        data[o + 2] = stripe ? 160 : 250;
        data[o + 3] = 255;
      }
    }
    return PixelTile(pixels: data, width: w, height: h);
  }
}

Future<ViewHarness> _pump(
  WidgetTester tester,
  OfficeEngine engine,
  String fileName, {
  OfficeViewOptions options = const OfficeViewOptions(),
  OfficePartDecoration decoration = const OfficePartDecoration(),
}) async {
  final h = await pumpView(
    tester,
    engine: engine,
    fileName: fileName,
    options: options,
    decoration: decoration,
  );
  return h;
}

Future<void> _golden(WidgetTester tester, String name) => expectLater(
  find.byType(MaterialApp),
  matchesGoldenFile('goldens/$name.png'),
);

void main() {
  testWidgets(
    'GOLDEN part decoration (colour, border, shadow, gap)',
    (tester) async {
      await _pump(
        tester,
        _UnderlayEngine(transparent: true),
        'report.docx',
        decoration: const OfficePartDecoration(
          pageColor: Color(0xFFFFF8E1),
          border: BorderSide(color: Color(0xFF6D4C41), width: 2),
          shadow: [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 12,
              offset: Offset(2, 4),
            ),
          ],
          gap: 28,
          padding: 24,
        ),
      );
      await _golden(tester, 'view_decoration');
    },
    skip: _skip != false,
    tags: ['golden'],
  );

  testWidgets(
    'GOLDEN base underlay while tiles render',
    (tester) async {
      await _pump(tester, _UnderlayEngine(), 'report.docx');
      await _golden(tester, 'view_underlay');
    },
    skip: _skip != false,
    tags: ['golden'],
  );

  final modes = <(String, OfficeScrollMode, PartKind, String)>[
    (
      'continuous',
      OfficeScrollMode.continuousVertical,
      PartKind.page,
      'a.docx',
    ),
    (
      'paged_vertical',
      OfficeScrollMode.pagedVertical,
      PartKind.slide,
      'a.pptx',
    ),
    (
      'paged_horizontal',
      OfficeScrollMode.pagedHorizontal,
      PartKind.slide,
      'a.pptx',
    ),
    ('single_part', OfficeScrollMode.singlePart, PartKind.sheet, 'a.xlsx'),
  ];

  for (final (name, mode, kind, file) in modes) {
    for (final zoom in ['fit', '300']) {
      testWidgets(
        'GOLDEN $name at ${zoom == 'fit' ? 'fit' : '300%'}',
        (tester) async {
          final options = OfficeViewOptions(
            pagesScrollMode: mode,
            slidesScrollMode: mode,
            sheetsScrollMode: mode,
            initialZoom: zoom == 'fit' ? ZoomLevel.fitPage : null,
          );
          final h = await _pump(
            tester,
            FakeOfficeEngine(
              partCount: 3,
              kind: kind,
              partSize: kind == PartKind.sheet
                  ? const Size(900, 700)
                  : const Size(612, 792),
            ),
            file,
            options: options,
          );
          if (zoom == '300') {
            h.controller.setZoom(const ZoomLevel.percent(300));
            await tester.pumpAndSettle();
            await h.settle();
          }
          await _golden(tester, 'view_${name}_$zoom');
        },
        skip: _skip != false,
        tags: ['golden'],
      );
    }
  }
}
