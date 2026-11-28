# Legacy (DOC / XLS / PPT) fixtures

| File | Source | License |
|------|--------|---------|
| `sample.doc` | [Apache POI](https://github.com/apache/poi) `test-data/document/SampleDoc.doc` | Apache License 2.0 |
| `sample.xls` | [Apache POI](https://github.com/apache/poi) `test-data/spreadsheet/SampleSS.xls` | Apache License 2.0 |
| `sample.ppt` | [Apache POI](https://github.com/apache/poi) `test-data/slideshow/pictures.ppt` | Apache License 2.0 |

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

## `expected/` (oracle output)

JSON dumps of the Office Oxide conversion of each XLS fixture (sheet names,
typed cell values, number formats, merges), produced by
`tool/oracle/office_oxide/regenerate_xls_expected.sh` and compared by
`test/engines/office/legacy/xls_oracle_parity_test.dart`. Office Oxide is a
dev-time oracle only. It has known gaps on the synthetic files (it garbles
strings at SST `CONTINUE` boundaries, writes booleans and errors as strings,
drops merges, hidden sheets and, for some files, number formats, and
double-encodes non-ASCII text); the parity test normalises and counts them.
