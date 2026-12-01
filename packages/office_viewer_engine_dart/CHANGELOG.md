# Changelog

## 0.1.2

Final release. This package is merged into [`office_viewer`](https://pub.dev/packages/office_viewer) 0.1; it is discontinued and will not be updated. Use `office_viewer: ^0.1.0` ([migration guide](https://github.com/juzuli/office_viewer/blob/main/docs/migration-0.1.md)).

Correctness fixes; no public API changes. Depends on `office_viewer: ^0.0.12`.

- DOCX: header/footer parts (`w:hdr` / `w:ftr` roots) now render, with `PAGE`
  fields substituted per page.
- DOCX: direct paragraph formatting (`jc`, spacing, indents) overrides the style.
- DOCX: `w:fldSimple` is read at paragraph level; `w:u w:val="none"` turns
  underline off (underline no longer XOR-merges); list `w:start` and
  `lvlOverride/startOverride` are honoured; `mc:AlternateContent` drawings use
  `mc:Choice` when supported, else `mc:Fallback`; Calibri/Cambria map to
  Carlito/Caladea like PPTX/XLSX.
- PPTX: group offsets are applied once and rotation/flip pivot on the shape
  centre at any offset; hidden slides are read from `p:sld@show`; inheritance is
  merged once; `maxGroupNesting` / `maxSlideShapes` are enforced
  (`ResourceLimitError`).
- XLSX: alignment applied once; hidden rows/columns take no space and are not
  painted; a bogus `<dimension>` no longer inflates the paint range (derived from
  populated cells and merges); cells/rows without `r` keep running indexes;
  underline and strikethrough are painted.
- Password-protected OOXML (CFB with `EncryptionInfo` + `EncryptedPackage`) is
  detected by a bounds-checked CFB directory reader and surfaces as
  `PasswordRequiredError`; plain legacy CFB is still `UnsupportedFormatError`.
- Images: decoded images are per document (two documents sharing an in-package
  path no longer show each other's image); the tile image cache is keyed by
  byte-buffer identity, bounded (LRU, disposing on evict); `close()` disposes
  decoded images and the tile cache.

## 0.1.1

- PPTX: normalize CR line breaks, split multilevel paras, measure real text
  height, and avoid inventing bullets when the slide master has no `bodyStyle`
  (fixes overlapping lists from convert/Office Oxide output).
- PPTX: trim trailing empty table columns/rows so sparse grids do not over-zoom.
- XLSX: floor sheet paint range to a compact empty grid so tiny used ranges
  still look like a sheet on phone.

## 0.1.0

- First pub.dev release: pure Dart OOXML engine for DOCX / XLSX / PPTX.
- Sole Office engine after removal of LibreOfficeKit (`office_viewer_engine_lok`).
- Depends on `office_viewer` `^0.0.8`.
- `DartDocumentHandle.displayLists` is a non-null `List<DisplayList>`.
- OPC reader with zip-bomb guards and typed soft-fail errors.
- PPTX: slides, shapes, text, images, basic fills, preset geometry subset.
- XLSX: streaming sparse sheets, styles, number formats, virtualized part size.
- DOCX: styles/numbering, flow pagination, tables, inline/anchor images (basic).
- Bundled OFL fonts (Liberation, Carlito, Caladea) — see `THIRD_PARTY_LICENSES.md`.
- Chart painter for cached-value bar/line/pie (placeholder otherwise).
- ResourceLimits + fuzz unit tests.
