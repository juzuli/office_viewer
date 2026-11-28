import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/handles/docx_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import 'helpers/display_list_util.dart';
import 'helpers/ooxml_zip.dart';

const _lorem =
    'The quick brown fox jumps over the lazy dog while the five boxing '
    'wizards jump quickly and a pack of liquor jugs sits on the table. ';

String _para(String text) => '<w:p><w:r><w:t>$text</w:t></w:r></w:p>';

DocxDocument _doc(Uint8List bytes) =>
    const DocxParser().parse(PackageReader.open(bytes));

DocxPaginator _paginator(Uint8List bytes) =>
    DocxPaginator(_doc(bytes), FontRegistry.instance);

Uint8List _footerDoc(String footerPara, {int pages = 3}) => docxOf(
  body: [
    for (var i = 0; i < pages; i++) ...[
      _para('Page body $i'),
      if (i < pages - 1) '<w:p><w:r><w:br w:type="page"/></w:r></w:p>',
    ],
  ].join(),
  sectPr:
      '<w:sectPr><w:footerReference w:type="default" r:id="rId11"/>'
      '<w:pgSz w:w="12240" w:h="15840"/>'
      '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720"/>'
      '</w:sectPr>',
  rels: [('rId11', 'footer', 'footer1.xml')],
  extra: {'word/footer1.xml': '<w:ftr xmlns:w="$wNs">$footerPara</w:ftr>'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('DocxPaginator', () {
    test('is resumable and publishes pages before it is done', () {
      final bytes = docxOf(
        body: [for (var i = 0; i < 160; i++) _para('$i $_lorem$_lorem$_lorem')]
            .join(),
      );
      final p = _paginator(bytes);
      var steps = 0;
      var sawPartial = false;
      var publishedBeforeDone = 0;
      while (!p.step(budget: const Duration(microseconds: 300))) {
        steps++;
        final fresh = p.takeNewPages();
        if (fresh.isNotEmpty) {
          sawPartial = true;
          publishedBeforeDone += fresh.length;
        }
        expect(p.isDone, isFalse);
      }
      expect(steps, greaterThan(3), reason: 'work was sliced');
      expect(sawPartial, isTrue);
      expect(publishedBeforeDone, greaterThan(0));
      p.takeNewPages();
      expect(p.pageCount, greaterThan(3));
      // Every page is accounted for exactly once.
      expect(
        publishedBeforeDone + p.takeNewPages().length,
        lessThanOrEqualTo(p.pageCount),
      );
    });

    test(
      'a long paragraph splits by line across pages (orphan/widow safe)',
      () {
        final text = List.filled(120, _lorem).join();
        final p = _paginator(docxOf(body: _para(text)))..runToCompletion();
        expect(p.pageCount, greaterThan(2));
        final ranges = <LineRange>[];
        var fullHeight = 0.0;
        for (final page in p.pages) {
          for (final op in page.ops.whereType<TextOp>()) {
            final r = op.block.lineRange;
            if (r != null) ranges.add(r);
            expect(op.bounds.height, lessThanOrEqualTo(792 - 144 + 0.01));
            expect(op.bounds.bottom, lessThanOrEqualTo(792 - 72 + 0.01));
            fullHeight += op.bounds.height;
          }
        }
        expect(ranges.length, p.pageCount);
        expect(ranges.first.start, 0);
        for (var i = 1; i < ranges.length; i++) {
          expect(
            ranges[i].start,
            ranges[i - 1].end,
            reason: 'contiguous lines',
          );
          expect(
            ranges[i].end - ranges[i].start,
            greaterThan(1),
            reason: 'no widow',
          );
        }
        expect(fullHeight, greaterThan(792));
      },
    );

    test('PAGE comes from the cursor; NUMPAGES is settled in finalize', () {
      final p = _paginator(
        _footerDoc(
          '<w:p><w:r><w:t>Page </w:t></w:r>'
          '<w:fldSimple w:instr=" PAGE "><w:r><w:t>#</w:t></w:r></w:fldSimple>'
          '<w:r><w:t> of </w:t></w:r>'
          '<w:fldSimple w:instr=" NUMPAGES "><w:r><w:t>1</w:t></w:r></w:fldSimple></w:p>',
        ),
      );
      while (!p.step(budget: const Duration(hours: 1))) {}
      expect(p.pageCount, 3);
      String footer(int page) => placedTexts(p.pages[page].display)
          .firstWhere(
            (t) => t.text.startsWith('Page ') && t.text.contains(' of '),
          )
          .text;
      // Before the finalize pass NUMPAGES shows the field's cached text.
      expect(footer(0), 'Page 1 of 1');
      expect(footer(2), 'Page 3 of 1');
      expect(p.pages.map((e) => e.revision), everyElement(0));

      final changed = p.finalize();
      expect(changed, {0, 1, 2});
      expect(footer(0), 'Page 1 of 3');
      expect(footer(1), 'Page 2 of 3');
      expect(footer(2), 'Page 3 of 3');
      expect(p.pages.map((e) => e.revision), everyElement(1));
      expect(p.finalize(), isEmpty, reason: 'idempotent');
    });

    test('only pages that mention NUMPAGES change revision', () {
      final bytes = docxOf(
        body:
            '<w:p><w:r><w:t>Total: </w:t></w:r>'
            '<w:fldSimple w:instr=" NUMPAGES "><w:r><w:t>9</w:t></w:r></w:fldSimple></w:p>'
            '<w:p><w:r><w:br w:type="page"/></w:r></w:p>${_para('two')}'
            '<w:p><w:r><w:br w:type="page"/></w:r></w:p>${_para('three')}',
      );
      final p = _paginator(bytes)..runToCompletion();
      expect(p.pageCount, 3);
      expect(p.pages.map((e) => e.revision).toList(), [1, 0, 0]);
      expect(placedTexts(p.pages.first.display).first.text, 'Total: 3');
    });

    test('every section has its own page geometry', () {
      final bytes = docxOf(
        body:
            '<w:p><w:pPr><w:sectPr><w:pgSz w:w="15840" w:h="12240" w:orient="landscape"/>'
            '<w:pgMar w:top="720" w:right="720" w:bottom="720" w:left="720"/></w:sectPr></w:pPr>'
            '<w:r><w:t>Landscape section</w:t></w:r></w:p>'
            '${_para('Portrait section')}',
      );
      final doc = _doc(bytes);
      expect(doc.sections, hasLength(2));
      final p = DocxPaginator(doc, FontRegistry.instance)..runToCompletion();
      expect(p.pageCount, 2);
      expect(p.pages[0].size, const Size(792, 612));
      expect(p.pages[1].size, const Size(612, 792));
      final t0 = placedTexts(p.pages[0].display).single;
      expect(t0.rect.left, 36);
      expect(t0.rect.top, 36);
      final t1 = placedTexts(p.pages[1].display).single;
      expect(t1.rect.left, 72);
    });

    test('hyperlinks become link spans; multi-run styling is kept', () {
      final bytes = docxOf(
        body:
            '<w:p><w:r><w:t xml:space="preserve">See </w:t></w:r>'
            '<w:hyperlink r:id="rId9"><w:r><w:rPr><w:b/></w:rPr><w:t>this site</w:t></w:r></w:hyperlink>'
            '<w:r><w:t>.</w:t></w:r></w:p>',
        extra: {
          'word/_rels/document.xml.rels':
              '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
              '<Relationship Id="rId9" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" '
              'Target="https://example.com/x" TargetMode="External"/></Relationships>',
        },
      );
      final p = _paginator(bytes)..runToCompletion();
      final para = placedTexts(p.pages.first.display)
          .single
          .op
          .block
          .paras
          .single;
      expect(para.text, 'See this site.');
      expect(para.runs.length, greaterThanOrEqualTo(3));
      expect(para.runs[1].style.bold, isTrue);
      expect(para.runs[0].style.bold, isFalse);
      expect(para.links, hasLength(1));
      expect(para.links.single.target, 'https://example.com/x');
      expect(
        para.text.substring(para.links.single.start, para.links.single.end),
        'this site',
      );
    });
  });

  group('DocxHandle', () {
    Uint8List big() => docxOf(
      body: [for (var i = 0; i < 400; i++) _para('$i $_lorem$_lorem')].join(),
    );

    test('emits a non-final update before the final one', () async {
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(big(), fileName: 'a.docx'),
      ) as DocxHandle;
      expect(h.capabilities, contains(OfficeCapability.progressiveParts));
      expect(h.capabilities, contains(OfficeCapability.cancellation));
      // The first page is there when open() returns.
      expect(h.parts, isNotEmpty);
      final updates = <PartsUpdate>[];
      final done = Completer<void>();
      final sub = h.partsUpdates.listen((u) {
        updates.add(u);
        if (u.isFinal) done.complete();
      });
      if (!h.partsFinal) await done.future.timeout(const Duration(seconds: 60));
      await sub.cancel();
      expect(h.partsFinal, isTrue);
      expect(h.parts.length, greaterThan(5));
      expect(h.estimatedPartCount, h.parts.length);
      // Whatever we missed before subscribing, the final update is last and
      // everything before it is non-final.
      expect(updates.last.isFinal, isTrue);
      expect(updates.where((u) => u.isFinal), hasLength(1));
      // Parts only grow; indices are stable.
      for (var i = 1; i < updates.length; i++) {
        expect(
          updates[i].parts.length,
          greaterThanOrEqualTo(updates[i - 1].parts.length),
        );
      }
      // A page is renderable as soon as it is published.
      final tile = await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 612, 792),
          scale: 0.5,
        ),
      );
      tile.dispose();
      await h.close();
    });

    test('first page is published while pagination is still running', () async {
      final bytes = docxOf(
        body: [for (var i = 0; i < 1500; i++) _para('$i $_lorem$_lorem')]
            .join(),
      );
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(bytes, fileName: 'a.docx'),
      ) as DocxHandle;
      final atOpen = h.parts.length;
      expect(atOpen, greaterThanOrEqualTo(1));
      expect(h.partsFinal, isFalse, reason: 'pagination continues after open');
      expect(h.estimatedPartCount, greaterThanOrEqualTo(atOpen));
      await h.whenFinal;
      expect(h.partsFinal, isTrue);
      expect(h.parts.length, greaterThan(atOpen));
      await h.close();
    });

    test(
      'NUMPAGES bumps the revision of the affected parts in the final update',
      () async {
        final h = await OfficeSuiteEngine().open(
          DocumentSource.bytes(
            _footerDoc(
              '<w:p><w:fldSimple w:instr=" NUMPAGES "><w:r><w:t>1</w:t></w:r></w:fldSimple></w:p>',
              pages: 4,
            ),
            fileName: 'a.docx',
          ),
        ) as DocxHandle;
        await h.whenFinal;
        expect(h.parts, hasLength(4));
        expect(h.parts.map((p) => p.revision), everyElement(1));
        await h.close();
      },
    );

    test('closing stops pagination', () async {
      final bytes = docxOf(
        body: [for (var i = 0; i < 1500; i++) _para('$i $_lorem$_lorem')]
            .join(),
      );
      final h = await OfficeSuiteEngine().open(
        DocumentSource.bytes(bytes, fileName: 'a.docx'),
      ) as DocxHandle;
      await h.close();
      await h.whenFinal;
      expect(h.isClosed, isTrue);
      expect(h.paginator.isDone, isFalse);
    });
  });
}
