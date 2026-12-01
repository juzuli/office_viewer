# Test fixture provenance

| File | Source | License |
|------|--------|---------|
| `large_sheet.xlsx` | Copy of `example_app/assets/large_sheet.xlsx` (see `example_app/assets/SAMPLES.md`) | As listed there |
| `sample_chart.docx` | Copy of `example_app/assets/sample_chart.docx` | As listed there |
| `sample_deck.pptx` | Copy of `example_app/assets/sample_deck.pptx` | As listed there |
| `converted_sample.pptx` | [Apache POI](https://github.com/apache/poi) `test-data/slideshow/pictures.ppt` converted to PPTX by Office Oxide 0.1.2 | Apache License 2.0 |
| `legacy_sample.doc` | Copy of `test/fixtures/legacy/sample.doc`; [Apache POI](https://github.com/apache/poi) `test-data/document/SampleDoc.doc` (legacy CFB, must stay reported as legacy) | Apache License 2.0 |

`converted_sample.pptx` pins the Office Oxide output that
`pptx_convert_list_layout_test.dart` regresses against. To regenerate:

```bash
cd tool/oracle/office_oxide
dart pub get
dart run bin/convert.dart ../../../test/fixtures/legacy/sample.ppt \
  ../../../test/fixtures/office/converted_sample.pptx
```

## `p9b/` (spreadsheet and chart fidelity, P9b)

| File | Source | License |
|------|--------|---------|
| `p9b/gen_charts.py` | Written for this repository (standard-library Python, hand-written SpreadsheetML/DrawingML following the ECMA-376 structure) | Same as the repository |
| `p9b/p9b_charts.xlsx` | Output of `p9b/gen_charts.py` (`python3 gen_charts.py`): a data sheet and seven charts (horizontal bars, stacked columns, stacked area, scatter, doughnut, combo with secondary axis, lines with markers) | Same as the repository |
| `p9b/gen_cells.py` | Written for this repository (standard-library Python): a sheet with frozen panes, rotated/indented/shrunk/wrapped text, dashed/dotted/double borders, patterned fills, conditional formats, a generated PNG and a text shape | Same as the repository |
| `p9b/p9b_cells.xlsx` | Output of `p9b/gen_cells.py` | Same as the repository |
