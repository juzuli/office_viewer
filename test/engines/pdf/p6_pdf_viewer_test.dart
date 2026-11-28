// P6 over the PDF engine: search hit coordinates on rotated pages, the outline
// tree and link/target following through the controller.

import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/dartpdf/dart_pdf_document.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';

import 'dartpdf/support/corpus.dart';
import 'fake_pdf_backend.dart';

OfficeDocumentController _controller(String file) {
  final doc = DartPdfDocument.open(readCorpus(file));
  return OfficeDocumentController(
    registry: OfficeEngineRegistry(
      engines: [PdfEngine(backend: FakePdfBackend(pageSizes: doc.pageSizes))],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('search hits on rotated pages are in the rotated part space', () async {
    const file = 'pdfkit_rotated.pdf';
    final c = _controller(file);
    addTearDown(c.dispose);
    await c.load(DocumentSource.bytes(readCorpus(file), fileName: file));
    expect(c.state, OfficeLoadState.ready);
    final rotations = [for (final p in c.parts) p.size];
    // The corpus mixes portrait, landscape (rotated 90/270) and square pages.
    expect(rotations.toSet().length, greaterThan(2));

    await c.search.start('quartz');
    final byPart = c.search.hitsByPart;
    expect(byPart.keys, containsAll([0, 1, 3, 4]));
    for (final entry in byPart.entries) {
      final page = Offset.zero & c.parts[entry.key].size;
      for (final hit in entry.value) {
        expect(hit.rects, isNotEmpty, reason: 'part ${entry.key}');
        for (final r in hit.rects) {
          expect(
            page.inflate(2).contains(r.center),
            isTrue,
            reason: 'part ${entry.key}: $r outside $page',
          );
          expect(r.width, greaterThan(1));
          expect(r.height, greaterThan(1));
        }
      }
    }
    // The hit rect covers the word: it sits on a text fragment of that part.
    for (final part in [0, 1, 3, 4]) {
      final text = (await c.loadPartText(part))!;
      final hit = byPart[part]!.first;
      final f = text.fragments.firstWhere(
        (f) => f.bounds.inflate(1).overlaps(hit.rects.first),
      );
      expect(f.bounds.inflate(1).contains(hit.rects.first.center), isTrue);
    }
    // Rotation turns the text: on an unrotated page the hit box is wide, on
    // the 90/270 degree pages (the part space is after rotation) it is tall.
    Rect first(int part) => byPart[part]!.first.rects.first;
    expect(first(0).width, greaterThan(first(0).height));
    for (final part in [1, 3, 4]) {
      expect(
        first(part).height,
        greaterThan(first(part).width),
        reason: '$part',
      );
    }
    expect(
      c.parts[4].size,
      const Size(200, 1000),
      reason: 'a rotated mediabox',
    );
  });

  test('outline tree, links and named targets drive navigation', () async {
    const file = 'feat_dests.pdf';
    final c = _controller(file);
    addTearDown(c.dispose);
    await c.load(DocumentSource.bytes(readCorpus(file), fileName: file));
    final outline = await c.loadOutline();
    expect(outline.map((n) => n.title), ['Intro', 'Chapter 2', 'Web']);
    expect(await c.goToTarget(outline[1].target!), isTrue);
    expect(c.currentPart, (outline[1].target as PartTarget).part);
    c.goToPart(0);
    expect(await c.goToTarget(const NamedTarget('chap2')), isTrue);
    expect(c.currentPart, 2);
    // External targets are the host's: the controller does not follow them.
    expect(await c.goToTarget(outline[2].target!), isFalse);
    final links = await c.loadLinks(0);
    expect(links.map((l) => l.target).whereType<UriTarget>(), isNotEmpty);
  });

  test('canCopy follows the document; plain PDFs allow copying', () async {
    const file = 'chrome_multipage.pdf';
    final c = _controller(file);
    addTearDown(c.dispose);
    await c.load(DocumentSource.bytes(readCorpus(file), fileName: file));
    expect(c.canCopy, isTrue);
    await c.selectAllInPart(0);
    expect(await c.selectedText(), isNotEmpty);
  });
}
