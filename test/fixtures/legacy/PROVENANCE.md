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

## `expected/` (oracle output)

JSON dumps of the Office Oxide conversion of each XLS fixture (sheet names,
typed cell values, number formats, merges), produced by
`tool/oracle/office_oxide/regenerate_xls_expected.sh` and compared by
`test/engines/office/legacy/xls_oracle_parity_test.dart`; and of each PPT
fixture (`*.ppt.json`: slide count, per-slide text paragraphs and shape
counts), produced by `regenerate_ppt_expected.sh` and compared by
`test/engines/office/legacy/ppt/ppt_oracle_parity_test.dart`. Office Oxide is a
dev-time oracle only. It has known gaps on the synthetic files (it garbles
strings at SST `CONTINUE` boundaries, writes booleans and errors as strings,
drops merges, hidden sheets and, for some files, number formats, and
double-encodes non-ASCII text); the parity test normalises and counts them.
