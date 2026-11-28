# Legacy (DOC / XLS / PPT) fixtures

| File | Source | License |
|------|--------|---------|
| `sample.doc` | [Apache POI](https://github.com/apache/poi) `test-data/document/SampleDoc.doc` | Apache License 2.0 |
| `sample.xls` | [Apache POI](https://github.com/apache/poi) `test-data/spreadsheet/SampleSS.xls` | Apache License 2.0 |
| `sample.ppt` | [Apache POI](https://github.com/apache/poi) `test-data/slideshow/pictures.ppt` (five slides, one picture each: JPEG, PNG, WMF, PICT, EMF; a master with text) | Apache License 2.0 |

Used by the dev-only oracle (`tool/oracle/office_oxide`: legacy -> OOXML reference conversions for the P5 parity tests) and by the Office engine's legacy-detection tests. The example apps keep their own copies in `assets/`.

## `synthetic/` (generated)

Synthetic BIFF8 workbooks written by the test BIFF writer
(`test/engines/office/helpers/biff_writer.dart`, built from [MS-XLS]; no third
party content, so no external licence). They exist because the single real XLS
(`sample.xls`) has no number formats, booleans, errors, merges, hidden sheets,
non-ASCII text or multi-`CONTINUE` shared string table.

| File | Covers |
|------|--------|
| `synthetic/basic.xls` | SST (Latin-1, UTF-16, long), RK / MULRK / NUMBER, booleans, errors, a SUM-style formula, merges, a hidden sheet, a column width |
| `synthetic/formats_and_formulas.xls` | percent / currency / date / scientific / custom number formats, formula string, boolean and error results |
| `synthetic/large_sst.xls` | 3,000 shared strings across many `CONTINUE` records, mixed compressed and UTF-16 |

Regenerate with `GENERATE_XLS_FIXTURES=1 flutter test
test/engines/office/legacy/generate_fixtures_test.dart` (a test checks the
committed files equal the writer output).

**Real-world coverage is limited**: one real file plus these synthetic ones.
The parity gate on a licensed corpus (roadmap P5 done criteria) still needs
real files from users.

### Synthetic PowerPoint decks

Built by the test PPT writer (`test/engines/office/legacy/ppt/ppt_writer.dart`,
from [MS-PPT] and [MS-ODRAW]; no third party content, so no external licence).

| File | Covers |
|------|--------|
| `synthetic/text_deck.ppt` | Master text styles (title, body with two bullet levels, other), outline title/body placeholders (`OutlineTextRefAtom`), a text box, styled runs (bold, italic, underline, colour), Unicode text (`TextCharsAtom`), a filled and outlined rectangle with text, an ellipse, a hidden slide, a group with two text shapes, a hyperlinked text range, and two edits (slide 2 rewritten, so the persist chain is followed) |
| `synthetic/shapes_deck.ppt` | Twelve preset shapes (rect, roundRect, ellipse, diamond, triangle, rtTriangle, arrows, line, smiley) with fills, flips and rotations |

Regenerate with `GENERATE_PPT_FIXTURES=1 flutter test
test/engines/office/legacy/ppt/generate_ppt_fixtures_test.dart` (a test checks
the committed files equal the writer output).
### Word (`*.doc`)

| File | Source | Covers |
|---|---|---|
| `synthetic/rich_textutil.doc` | Converted by macOS `textutil -convert doc` from the HTML in `synthetic/rich_textutil.html` (authored for this repo, no third party content, so no external licence) | A real Word 97 file written by Apple's converter: headings, bold/italic/underline/strike/colour, list labels as text, a 3 x 3 table with a column span, centred/right-aligned/indented paragraphs, non-Latin and CP1252 text |
| `synthetic/doc_features.doc` | Test DOC writer (`test/engines/office/legacy/doc/doc_writer.dart`, built from [MS-DOC]) | Styles and inheritance, a character style, numbered/lettered/bullet lists, `HYPERLINK` and `PAGE` fields, a bookmark, a footnote, a table with borders, an inline PNG, default header and footer, page geometry |
| `synthetic/doc_fastsaved.doc` | Test DOC writer | Fast-saved layout: nine-character pieces stored in reverse file order, mixed 8-bit and UTF-16 pieces, a piece property modifier (`Prc`) |
| `synthetic/doc_sections.doc` | Test DOC writer | Two sections (portrait, landscape with two columns), per-section headers, `0Table` stream |

Regenerate the writer files with `GENERATE_DOC_FIXTURES=1 flutter test
test/engines/office/legacy/doc/generate_doc_fixtures_test.dart` (a test checks
the committed files equal the writer output). `sample.doc` is the only real
file from the wild and, like the textutil file, has no list/footnote/header
structures; those paths are verified against the writer files, which Office
Oxide (an independent implementation) also reads (text identical), but not
against Word-written files. Real files from users are still needed.

## `expected/` (oracle output)

JSON dumps of the Office Oxide conversion of each XLS fixture (sheet names,
typed cell values, number formats, merges), produced by
`tool/oracle/office_oxide/regenerate_xls_expected.sh` and compared by
`test/engines/office/legacy/xls_oracle_parity_test.dart`; of each DOC
fixture (`*.doc.json`: body paragraphs with style, tables, title), produced by
`tool/oracle/office_oxide/regenerate_doc_expected.sh` and compared by
`test/engines/office/legacy/doc/doc_oracle_parity_test.dart`; and of each PPT
fixture (`*.ppt.json`: slide count, per-slide text paragraphs and shape
counts), produced by `regenerate_ppt_expected.sh` and compared by
`test/engines/office/legacy/ppt/ppt_oracle_parity_test.dart`. Office Oxide is a
dev-time oracle only. It has known gaps on the synthetic files (it garbles
strings at SST `CONTINUE` boundaries, writes booleans and errors as strings,
drops merges, hidden sheets and, for some files, number formats, and
double-encodes non-ASCII text); the parity test normalises and counts them.
For DOC it adds the document title as a first `Heading1` paragraph, writes the
text of field instructions and keeps the footnote reference character, flattens
tables into tab separated paragraphs, and drops list labels, headers, footers,
footnote text, pictures and section properties (see the header of the DOC
parity test).
