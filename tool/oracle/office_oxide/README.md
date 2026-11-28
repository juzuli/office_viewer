# office_oxide oracle (dev only)

A standalone Dart package that is **not** part of `office_viewer` and is never
published or shipped. It wraps the [Office Oxide](https://github.com/yfedoseev/office_oxide)
native library so the pure-Dart legacy readers (DOC/XLS/PPT, phase P5) can be
checked against a reference: convert the same legacy file with Office Oxide and
compare the resulting OOXML structure with what the Dart reader produces.

```bash
cd tool/oracle/office_oxide
dart pub get
dart run bin/convert.dart ../../../test/fixtures/legacy/sample.doc /tmp/sample.docx
dart run bin/dump_xls.dart ../../../test/fixtures/legacy/sample.xls   # XLS -> XLSX -> JSON
dart run bin/dump_doc.dart ../../../test/fixtures/legacy/sample.doc   # DOC -> DOCX -> JSON
dart run bin/dump_ppt.dart ../../../test/fixtures/legacy/sample.ppt   # PPT -> PPTX -> JSON
./regenerate_xls_expected.sh   # refresh test/fixtures/legacy/expected/*.xls.json
./regenerate_doc_expected.sh   # refresh test/fixtures/legacy/expected/*.doc.json
./regenerate_ppt_expected.sh   # refresh test/fixtures/legacy/expected/*.ppt.json
dart test            # conversion tests run on macOS arm64, skip elsewhere
dart analyze
```

The native library is the committed macOS arm64 prebuild
(`native/macos/arm64/lib/liboffice_oxide.dylib`); set `OFFICE_OXIDE_LIB` to use
another build. Fixtures live in `test/fixtures/legacy/` at the repo root.
Licenses and provenance: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

## XLS parity dumps

`bin/dump_xls.dart` converts an `.xls` with Office Oxide and dumps what the
pure-Dart XLS reader is compared against: sheet names, typed cell values (with
number format ids/codes) and merged ranges, as JSON (see `lib/src/xlsx_dump.dart`
for the schema). The committed outputs live in
`test/fixtures/legacy/expected/` and are checked by
`test/engines/office/legacy/xls_oracle_parity_test.dart` in the root package,
which needs no native library.

## DOC parity dumps

`bin/dump_doc.dart` converts a `.doc` with Office Oxide and dumps what the
pure-Dart DOC reader is compared against: the body blocks in order (paragraph
text and style, tables as rows of cells with span and vertical merge), the
document title and the section page sizes, as JSON (see
`lib/src/docx_dump.dart` for the schema). The committed outputs live in
`test/fixtures/legacy/expected/` and are checked by
`test/engines/office/legacy/doc/doc_oracle_parity_test.dart` in the root
package, which needs no native library and documents Office Oxide's known DOC
quirks (synthesized title paragraph, field instruction text in the paragraph,
tables flattened, no list labels, headers, footnotes, pictures or section
properties).

## PPT parity dumps

`bin/dump_ppt.dart` converts a `.ppt` with Office Oxide and dumps the slide
count, each slide's text paragraphs and its shape counts (see
`lib/src/pptx_dump.dart` for the schema). Office Oxide's PowerPoint conversion
is lossy (slides without text and all pictures are dropped, later slides are
merged, the master's sample text is used for `sample.ppt`), which is why
`test/engines/office/legacy/ppt/ppt_oracle_parity_test.dart` normalises the
comparison and documents each quirk.
