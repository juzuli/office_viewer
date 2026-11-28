// Links, outline and search of the legacy readers through the Office engine:
// DOC headings and bookmarks, PPT hyperlinks and XLS hyperlinks.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/docx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../helpers/biff_writer.dart';
import '../legacy/doc/doc_writer.dart';
import '../legacy/ppt/ppt_writer.dart';

Future<OfficeDocumentHandle> _open(List<int> bytes, String name) async {
  final h = await OfficeSuiteEngine().open(
    DocumentSource.bytes(Uint8List.fromList(bytes), fileName: name),
  );
  addTearDown(h.close);
  if (h is DocxHandle) await h.whenFinal;
  return h;
}

String _field(String code, String result) => '\x13$code\x14$result\x15';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('DOC', () {
    test(
      'headings (by style name) and a bookmark link resolve to (page, y)',
      () async {
        final w = DocWriter();
        w.styles
          ..add(const StyleSpec('heading 1')) // istd 1
          ..add(const StyleSpec('Heading 2, h2', basedOn: 1)); // istd 2
        w.main.run(_field(r' HYPERLINK \l "_Toc7" ', 'Jump to chapter'));
        w.main.endPara();
        for (var i = 0; i < 70; i++) {
          w.main.para('Filler paragraph number $i');
        }
        final headingStart = w.main.cp;
        w.main.para('The Chapter', istd: 1);
        w.main.para('A subsection', istd: 2);
        w.main.para('Body text after');
        w.bookmark('_Toc7', headingStart, headingStart + 11);
        final h = await _open(w.build(), 'a.doc');
        expect(h.format, OfficeFormat.doc);
        expect(h.parts.length, greaterThan(1));
        final outline = await h.loadOutline();
        expect(outline.map((n) => n.title), ['The Chapter']);
        expect(outline.single.children.map((n) => n.title), ['A subsection']);
        final target = outline.single.target as PartTarget;
        expect(target.part, greaterThan(0));
        final text = (await h.loadText(target.part))!;
        expect(text.text, contains('The Chapter'));

        final links = await h.loadLinks(0);
        expect(links, hasLength(1));
        final anchor = links.single.target as PartTarget;
        expect(anchor.part, target.part);
        expect(anchor.position!.dy, closeTo(target.position!.dy, 1));
        expect(
          await h.search(const SearchQuery('subsection')).toList(),
          hasLength(1),
        );
      },
    );
  });

  group('PPT', () {
    test(
      'shape and run hyperlinks, slide-location links become slide jumps',
      () async {
        const box = (1000, 1000, 3000, 2000);
        final bytes = buildPpt(
          PptDoc(
            hyperlinks: const [
              HyperlinkSpec(1, target: 'https://example.com/docs'),
              HyperlinkSpec(2, location: '257,2,Second'),
            ],
            slides: [
              SlideSpec(
                shapes: [
                  ShapeSpec(type: 1, anchor: (3500, 1000, 5000, 2000), link: 1),
                  ShapeSpec.textBox(
                    box,
                    const TextSpec('see docs here', links: [(4, 8, 1)]),
                  ),
                  ShapeSpec.textBox((
                    1000,
                    2500,
                    3000,
                    3500,
                  ), const TextSpec('go to two', links: [(0, 9, 2)])),
                ],
              ),
              SlideSpec(
                shapes: [
                  ShapeSpec.textBox(box, const TextSpec('Second slide text')),
                ],
              ),
            ],
          ),
        );
        final h = await _open(bytes, 'a.ppt');
        expect(h.format, OfficeFormat.ppt);
        final links = await h.loadLinks(0);
        final targets = links.map((l) => l.target).toList();
        expect(targets.whereType<UriTarget>().map((t) => t.uri.toString()), [
          'https://example.com/docs',
          'https://example.com/docs',
        ], reason: 'one over the words, one over the shape');
        expect(targets.whereType<PartTarget>().single.part, 1);
        final text = (await h.loadText(0))!;
        expect(text.text, contains('see docs here'));
        final word = links.firstWhere(
          (l) => l.target is UriTarget && l.rects.single.width < 100,
        );
        expect(text.offsetAt(word.rects.single.center), isNotNull);
        expect(
          (await h.search(const SearchQuery('second slide')).toList())
              .single
              .partIndex,
          1,
        );
      },
    );
  });

  group('XLS', () {
    test('HLINK URL and in-workbook location', () async {
      final sheet1 = SheetSpec('First', [
        Biff.label(0, 0, 0, 'open site'),
        Biff.label(1, 0, 0, 'to second'),
        Biff.hlinkUrl(0, 0, 0, 0, 'https://example.com/a'),
        Biff.hlinkLocation(1, 1, 0, 0, "'Second Sheet'!B2", display: 'go'),
      ]);
      final sheet2 = SheetSpec('Second Sheet', [
        Biff.label(1, 1, 0, 'landing cell'),
      ]);
      final h = await _open(
        buildXls(sheets: [sheet1, sheet2], styles: _styles()),
        'a.xls',
      );
      expect(h.format, OfficeFormat.xls);
      final links = await h.loadLinks(0);
      expect(links, hasLength(2));
      expect(
        links.map((l) => l.target).whereType<UriTarget>().single.uri.toString(),
        'https://example.com/a',
      );
      final jump = links.map((l) => l.target).whereType<PartTarget>().single;
      expect(jump.part, 1);
      expect(jump.position, isNotNull);
      final text = (await h.loadText(1))!;
      expect(text.text, 'landing cell');
      // The jump position lies on the landing cell.
      expect(
        text.fragments.single.bounds.contains(
          jump.position! + const Offset(1, 1),
        ),
        isTrue,
      );
      expect(
        (await h.search(const SearchQuery('LANDING')).toList())
            .single
            .partIndex,
        1,
      );
    });
  });
}

List<Uint8List> _styles() => [
  for (var i = 0; i < 5; i++) Biff.font('Arial'),
  Biff.xf(const XfSpec(style: true)),
  Biff.xf(const XfSpec()),
];
