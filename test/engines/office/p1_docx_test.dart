import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';
import 'package:office_viewer/src/engines/office/ooxml/docx/docx_model.dart';

import 'helpers/display_list_util.dart';
import 'helpers/ooxml_zip.dart';

DocxDocument _parse(Uint8List bytes) =>
    const DocxParser().parse(PackageReader.open(bytes));

List<DisplayList> _layout(Uint8List bytes) =>
    const DocxLayout().layout(_parse(bytes));

PlacedText _textContaining(DisplayList list, String needle) =>
    textContaining(list, needle);

const _png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DOCX headers and footers', () {
    test('header/footer parts with w:hdr / w:ftr roots render', () {
      final bytes = docxOf(
        body: '<w:p><w:r><w:t>Body text</w:t></w:r></w:p>',
        sectPr:
            '<w:sectPr><w:headerReference w:type="default" r:id="rId10"/>'
            '<w:footerReference w:type="default" r:id="rId11"/>'
            '<w:pgSz w:w="12240" w:h="15840"/>'
            '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720"/>'
            '</w:sectPr>',
        rels: [
          ('rId10', 'header', 'header1.xml'),
          ('rId11', 'footer', 'footer1.xml'),
        ],
        extra: {
          'word/header1.xml':
              '<w:hdr xmlns:w="$wNs"><w:p><w:r><w:t>My Header</w:t></w:r></w:p></w:hdr>',
          'word/footer1.xml':
              '<w:ftr xmlns:w="$wNs"><w:p><w:r><w:t>Page </w:t></w:r>'
              '<w:fldSimple w:instr=" PAGE "><w:r><w:t>9</w:t></w:r></w:fldSimple></w:p></w:ftr>',
        },
      );
      final doc = _parse(bytes);
      expect(doc.headers['rId10']!.blocks, isNotEmpty);
      expect(doc.footers['rId11']!.blocks, isNotEmpty);
      final page = _layout(bytes).first;
      expect(_textContaining(page, 'My Header'), isNotNull);
      expect(_textContaining(page, 'Page 1'), isNotNull);
    });
  });

  group('DOCX direct paragraph formatting', () {
    test('w:pPr on the paragraph overrides the style', () {
      final bytes = docxOf(
        stylesXml:
            '<w:styles xmlns:w="$wNs"><w:style w:type="paragraph" w:styleId="Right">'
            '<w:name w:val="Right"/><w:pPr><w:jc w:val="right"/>'
            '<w:spacing w:before="40" w:after="40"/></w:pPr></w:style></w:styles>',
        body:
            '<w:p><w:pPr><w:pStyle w:val="Right"/><w:jc w:val="center"/>'
            '<w:spacing w:before="240" w:after="120"/><w:ind w:left="720"/></w:pPr>'
            '<w:r><w:t>Centered</w:t></w:r></w:p>'
            '<w:p><w:pPr><w:pStyle w:val="Right"/></w:pPr><w:r><w:t>StyleOnly</w:t></w:r></w:p>',
      );
      final doc = _parse(bytes);
      final p = doc.body.first as DocParagraph;
      expect(p.paraStyle.alignment, TextAlign.center);
      expect(p.paraStyle.spaceBeforePt, 12);
      expect(p.paraStyle.spaceAfterPt, 6);
      expect(p.paraStyle.indentLeftPt, 36);
      final styleOnly = doc.body[1] as DocParagraph;
      expect(styleOnly.paraStyle.alignment, TextAlign.right);

      final page = _layout(bytes).first;
      final op = _textContaining(page, 'Centered');
      expect(op.align, TextAlign.center);
      // The indent is applied by the text block inside the content box.
      expect(
        op.rect.left + op.op.block.paras.first.style.indentLeftPt,
        72 + 36,
      );
    });
  });

  group('DOCX fldSimple', () {
    test('child of w:p is resolved and PAGE is substituted per page', () {
      final bytes = docxOf(
        body:
            '<w:p><w:r><w:t>Page </w:t></w:r>'
            '<w:fldSimple w:instr=" PAGE "><w:r><w:t>X</w:t></w:r></w:fldSimple></w:p>'
            '<w:p><w:r><w:br w:type="page"/></w:r></w:p>'
            '<w:p><w:r><w:t>Page </w:t></w:r>'
            '<w:fldSimple w:instr=" PAGE "><w:r><w:t>X</w:t></w:r></w:fldSimple></w:p>'
            '<w:p><w:fldSimple w:instr=" AUTHOR "><w:r><w:t>Jane</w:t></w:r></w:fldSimple></w:p>',
      );
      final pages = _layout(bytes);
      expect(pages.length, greaterThanOrEqualTo(2));
      expect(_textContaining(pages.first, 'Page 1'), isNotNull);
      expect(_textContaining(pages[1], 'Page 2'), isNotNull);
      expect(_textContaining(pages[1], 'Jane'), isNotNull);
    });
  });

  group('DOCX underline', () {
    test('w:u none is off, single is on, direct none overrides style', () {
      final bytes = docxOf(
        stylesXml:
            '<w:styles xmlns:w="$wNs"><w:style w:type="paragraph" w:styleId="U">'
            '<w:name w:val="U"/><w:rPr><w:u w:val="single"/></w:rPr></w:style></w:styles>',
        body:
            '<w:p><w:r><w:rPr><w:u w:val="none"/></w:rPr><w:t>NoLine</w:t></w:r></w:p>'
            '<w:p><w:r><w:rPr><w:u w:val="single"/></w:rPr><w:t>WithLine</w:t></w:r></w:p>'
            '<w:p><w:pPr><w:pStyle w:val="U"/></w:pPr><w:r><w:t>StyleLine</w:t></w:r></w:p>'
            '<w:p><w:pPr><w:pStyle w:val="U"/></w:pPr><w:r><w:rPr><w:u w:val="none"/></w:rPr><w:t>Cancelled</w:t></w:r></w:p>'
            '<w:p><w:pPr><w:pStyle w:val="U"/></w:pPr><w:r><w:rPr><w:u w:val="single"/></w:rPr><w:t>Still</w:t></w:r></w:p>',
      );
      final page = _layout(bytes).first;
      expect(_textContaining(page, 'NoLine').underline, isFalse);
      expect(_textContaining(page, 'WithLine').underline, isTrue);
      expect(_textContaining(page, 'StyleLine').underline, isTrue);
      expect(_textContaining(page, 'Cancelled').underline, isFalse);
      expect(_textContaining(page, 'Still').underline, isTrue);
    });
  });

  group('DOCX numbering', () {
    const numbering =
        '<w:numbering xmlns:w="$wNs">'
        '<w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="5"/>'
        '<w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl>'
        '<w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/>'
        '<w:lvlText w:val="%2)"/></w:lvl></w:abstractNum>'
        '<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>'
        '<w:num w:numId="2"><w:abstractNumId w:val="0"/>'
        '<w:lvlOverride w:ilvl="0"><w:startOverride w:val="3"/></w:lvlOverride></w:num>'
        '</w:numbering>';
    String item(int numId, int ilvl, String t) =>
        '<w:p><w:pPr><w:numPr><w:ilvl w:val="$ilvl"/><w:numId w:val="$numId"/></w:numPr></w:pPr>'
        '<w:r><w:t>$t</w:t></w:r></w:p>';

    test('honours w:start and lvlOverride/startOverride', () {
      final doc = _parse(
        docxOf(
          numberingXml: numbering,
          body:
              '${item(1, 0, 'a')}${item(1, 1, 'b')}${item(1, 0, 'c')}'
              '${item(2, 0, 'd')}${item(2, 0, 'e')}',
        ),
      );
      final labels = doc.body.cast<DocParagraph>().map((p) => p.listLabel);
      expect(labels, ['5.', 'a)', '6.', '3.', '4.']);
    });
  });

  group('DOCX mc:AlternateContent', () {
    String drawing(String embed) =>
        '<w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/>'
        '<a:graphic><a:graphicData><pic:pic><pic:blipFill>'
        '<a:blip r:embed="$embed"/></pic:blipFill></pic:pic></a:graphicData></a:graphic>'
        '</wp:inline></w:drawing>';

    test('uses Choice when it has a drawing', () {
      final doc = _parse(
        docxOf(
          rels: [('rId5', 'image', 'media/image1.png')],
          extra: {'word/media/image1.png': Uint8List.fromList(_png)},
          body:
              '<w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps">${drawing('rId5')}</mc:Choice>'
              '<mc:Fallback><w:pict/></mc:Fallback></mc:AlternateContent></w:r></w:p>',
        ),
      );
      final p = doc.body.first as DocParagraph;
      final img = p.runs.map((r) => r.image).whereType<DocImage>().single;
      expect(img.widthPt, 100);
      expect(img.heightPt, 50);
      expect(img.imagePath, 'word/media/image1.png');
    });

    test('falls back to mc:Fallback when Choice has no supported drawing', () {
      final doc = _parse(
        docxOf(
          rels: [('rId5', 'image', 'media/image1.png')],
          extra: {'word/media/image1.png': Uint8List.fromList(_png)},
          body:
              '<w:p><w:r><mc:AlternateContent><mc:Choice Requires="wps">'
              '<w:drawing><wp:inline><wp:extent cx="100" cy="100"/><a:graphic><a:graphicData>'
              '<wps:wsp/></a:graphicData></a:graphic></wp:inline></w:drawing></mc:Choice>'
              '<mc:Fallback>${drawing('rId5')}</mc:Fallback></mc:AlternateContent></w:r></w:p>',
        ),
      );
      final p = doc.body.first as DocParagraph;
      final imgs = p.runs.map((r) => r.image).whereType<DocImage>().toList();
      expect(imgs, hasLength(1));
      expect(imgs.single.imagePath, 'word/media/image1.png');
    });
  });

  group('DOCX fonts', () {
    test(
      'Calibri and Cambria map to the metric-compatible bundled families',
      () {
        final doc = _parse(
          docxOf(
            body:
                '<w:p><w:r><w:rPr><w:rFonts w:ascii="Calibri"/></w:rPr><w:t>A</w:t></w:r>'
                '<w:r><w:rPr><w:rFonts w:ascii="Cambria"/></w:rPr><w:t>B</w:t></w:r>'
                '<w:r><w:rPr><w:rFonts w:ascii="Arial"/></w:rPr><w:t>C</w:t></w:r>'
                '<w:r><w:rPr><w:rFonts w:ascii="Times New Roman"/></w:rPr><w:t>D</w:t></w:r></w:p>',
          ),
        );
        final runs = (doc.body.first as DocParagraph).runs;
        expect(runs[0].style.fontFamily, BundledFonts.calibriMetric);
        expect(runs[1].style.fontFamily, BundledFonts.caladea);
        expect(runs[2].style.fontFamily, BundledFonts.sans);
        expect(runs[3].style.fontFamily, BundledFonts.serif);
      },
    );
  });
}
