# Legacy Office readers (P5)

Pure-Dart readers for the 97-2003 binary formats, implemented from the open
specifications ([MS-CFB], [MS-XLS], [MS-PPT], [MS-ODRAW]; DOC follows). Apache POI and xlrd
are behaviour references only. Each reader produces the **same IR** the OOXML
pipeline already lays out and paints, so a legacy file shares the tile painter,
limits, fonts and viewer with its OOXML sibling.

```
bytes -> sniffContainer (zip | cfb | text)
         cfb -> CfbReader.parse -> cfb.kind (sniffCfb)
                encryptedOoxml -> PasswordRequiredError
                rightsManaged  -> EncryptionUnsupportedError
                excel97        -> XlsReader -> XlsxWorkbook -> XlsxSheetIndex -> XlsxTilePainter
                word97         -> FormatMismatchError(actual: doc)     (P5b)
                powerPoint97   -> PptReader -> PptPresentation -> pptToIr -> PptxDocument
                                  -> PptxInheritance/PptxLayout -> SlideContent -> tile painter
                unknown        -> UnsupportedFormatError
```

Routing is by **content**, not by file extension: an Excel 97 workbook opens as
XLS and a PowerPoint 97-2003 file as PPT whatever it is called. Only a Word
compound file opened by an engine that does not read it yet is a
`FormatMismatchError`.

## `CfbReader` (`lib/src/engines/office/container/cfb_reader.dart`)

The API the DOC and PPT readers build on.

```dart
final cfb = CfbReader.parse(bytes, limits: limits); // CorruptDocumentError / ResourceLimitError
cfb.kind;                       // CfbKind: encryptedOoxml, rightsManaged, word97, excel97, powerPoint97, unknown
cfb.find('WordDocument');       // CfbEntry? ; '/'-separated, case-insensitive, relative to the root
cfb.find('ObjectPool/_1/Ole10Native');
cfb.read(entry, maxBytes: 64 << 20);   // whole stream as a fresh Uint8List
cfb.readStream('1Table');       // find + read; null when absent / not a stream
cfb.children(storage);          // direct children in directory-tree order
cfb.entries;                    // every reachable entry, root first
CfbReader.tryParse(bytes);      // null instead of CorruptDocumentError
sniffCfb(bytes);                // CfbKind.unknown for anything unreadable
```

* 512-byte (v3) and 4096-byte (v4) sectors, FAT, extra DIFAT sectors, mini FAT
  and mini stream (streams under the header cutoff, normally 4096). A last
  sector cut short by a writer reads as zeros.
* Names are as stored (`\u0005SummaryInformation`, `\u0001CompObj`); a lookup
  is case-insensitive. `Root Entry` and `''` find the root.
* Streams are read whole. DOC reads `WordDocument` plus `0Table`/`1Table` (and
  `Data`); PPT reads `PowerPoint Document`, `Current User` and `Pictures`.
  Pass a `maxBytes` cap derived from `ResourceLimits` (the XLS reader uses
  `maxUncompressedBytes`).
* Every sector id, chain length, directory link and stream size is untrusted:
  ids are range checked, chain walks are bounded by the sector count, loops in
  the DIFAT, directory chain, directory tree, FAT chains and mini FAT chains are
  detected, a stream larger than the file is corrupt. A directory with more than
  `ResourceLimits.maxCfbEntries` (4096) in-use entries is a `ResourceLimitError`.
* If a container's root has no child link at all but holds entries (hand-built
  or damaged writers) the entries are attached to the root so names still
  resolve; otherwise unreachable entries are ignored.
* `kind` looks only at root-level names: `EncryptionInfo` + `EncryptedPackage`,
  `\u0006DataSpaces` (with a `DRMEncryptedTransform`, or without
  `EncryptionInfo`, is rights managed), `WordDocument`, `Workbook` / `Book`,
  `PowerPoint Document`.

Shared helpers for the legacy readers are in
`lib/src/engines/office/legacy/legacy_common.dart`: `LeCursor` (bounds checked
little-endian reads), `decodeCp1252`, `decodeCodePage` (1252 default, 28591,
1200, 65001; other single-byte pages fall back to 1252) and `decodeUtf16Le`.

## XLS (`lib/src/engines/office/legacy/xls/`)

`XlsReader().readFile(bytes)` (or `readCfb` / `readStream`) returns an
`XlsxWorkbook`. Files: `biff_reader.dart` (record walker, `CONTINUE` merging,
`BiffCursor` with the split-string rule), `sst.dart`, `xf_styles.dart`
(fonts/formats/XFs/palette -> `XlsxStylesheet`), `xls_to_ir.dart`.

| Record | Handling |
|---|---|
| `BOF`/`EOF`, nested substreams | Globals and worksheet substreams; nested chart substreams are skipped (warning). BIFF5/7 (`vers` 0x0500) and BIFF2-4: `UnsupportedFormatError('Excel 95 (BIFF5/7) is not supported')` |
| `FILEPASS` | RC4/CryptoAPI: `PasswordRequiredError` (decryption is P8). XOR obfuscation: `UnsupportedFormatError` (roadmap section 5) |
| `BOUNDSHEET8` | Name, hidden / very hidden (left out unless `includeHidden`, then `XlsxSheet.hidden`), sheet offset. Chart sheets and macro sheets are skipped with a warning |
| `SST` + `CONTINUE` | Strings split across records (flags byte repeated), rich-text runs and phonetic data skipped, counts treated as untrusted |
| `FONT`, `FORMAT`, `XF`, `PALETTE` | Fonts (id 4 skipped), custom number formats (built-ins resolve through `number_format.dart`), alignment, wrap, borders, solid fills, palette colours. Pattern fills other than solid are recorded but not painted |
| `DATEMODE`, `CODEPAGE` | 1904 system passed to the number formatter; BIFF8 strings are Unicode so the code page is not applied |
| `ROW`, `COLINFO`, `DEFCOLWIDTH`, `DEFAULTROWHEIGHT` | Row heights/hidden, column widths/hidden; a non-default `DEFCOLWIDTH` applies to columns `COLINFO` does not cover; a non-default `DEFAULTROWHEIGHT` to rows that hold cells but have no `ROW` record |
| `LABELSST`, `LABEL`, `NUMBER`, `RK`, `MULRK`, `BOOLERR`, `BLANK`, `MULBLANK` | Cell values; blanks keep their style |
| `FORMULA` (+ `STRING`) | Cached result: number, boolean, error, string (from the following `STRING`, also after `SHRFMLA`/`ARRAY`), empty string. The formula text is **not** decoded |
| `MERGECELLS`, `HLINK` | Merges (limit `maxMergedRanges`); hyperlinks (URL moniker, string moniker, file moniker, in-workbook location, display text) on `XlsxSheet.hyperlinks` |
| `WINDOW2`, `PANE` | `showGridLines` (honoured by the painter), `frozenRows` / `frozenCols` (stored on the sheet; the viewer does not freeze yet) |
| `MSODRAWING`, charts | Skipped, one warning each (P9) |

Limits: `maxTableCells` per sheet, `maxSheetCells` per workbook (new), `maxMergedRanges`,
`maxCfbEntries`, stream size bounded by `maxUncompressedBytes`. A damaged or
truncated record is skipped (counted in one warning); a stream that does not
start with a BIFF8 globals `BOF` is `CorruptDocumentError`.

IR additions for legacy (all additive, defaults keep OOXML unchanged):
`XlsxSheet.{hyperlinks, showGridLines, frozenRows, frozenCols, hidden}`,
`XlsxHyperlink`, `XlsxSheetIndex.showGridLines`, `ZipIndex.empty()`
(legacy handles have no zip; their `ImageStore` finds nothing).

### Known gaps

* No formula text; no named ranges, data validation, conditional formats,
  comments, cell/row/column outline levels or default column styles.
* Number formatting is whatever `number_format.dart` does. Existing limitations
  that show up in XLS: decimals are not zero padded (`0.00` shows `1234.5`),
  the single-letter `m` month token is not substituted (built-in `m/d/yy`
  shows `m/1/14`), the 1900 date system is one day early for serials above 60,
  and a quoted literal containing `E` is mistaken for scientific notation. These
  are formatter fixes (P9), not reader issues.
* Only Windows-1252 is decoded for 8-bit text outside BIFF8 strings (BIFF8
  strings are Unicode and unaffected).
* Frozen panes are read but not yet applied by the viewer; patterned fills are
  not painted; zoom (`SCL`) is ignored.

## OfficeArt (`lib/src/engines/office/legacy/odraw/`)

The general drawing layer ([MS-ODRAW]) that PPT uses for every shape and that
DOC will use for pictures. It knows nothing about PowerPoint: host records
(`ClientAnchor`, `ClientData`, `ClientTextbox`) are handed back raw.

| File | What it does |
|---|---|
| `odraw_records.dart` | `OdRecords.at/read/find`: the 8-byte header (`recVer`/`recInstance`/`recType`/`recLen`), containers, `OdRecord.children/child`. A length past the parent is **clamped** and flagged `truncated`, never thrown. `OdLimits` (from `ResourceLimits.maxSlideShapes`, `maxGroupNesting`), `OdType` constants |
| `odraw_properties.dart` | `OdProperties`: merged primary/secondary/tertiary `OfficeArtFOPT` tables; simple, BLIP-id and complex properties; packed boolean groups (`flag(group, mask)` is null unless the "use" bit is set); typed access to fill type/colour/opacity, line colour/width/dash, rotation, crop, text insets/anchor, adjust values, geometry text, gradient stops; `OdColorRef` (RGB, scheme, system and palette flavours) |
| `odraw_shapes.dart` | `OdDrawingParser.parse(dgContainer)` -> `OdDrawing` (patriarch group, background shape, shape count). `OdShape`: `OfficeArtFSP` type and flags (group, child, patriarch, deleted, flipH/V, connector, background, hidden), `OfficeArtChildAnchor` (`OdRect`, left/top/right/bottom i32), raw `ClientAnchor`, `OfficeArtFSPGR` child space, raw `ClientData`/`ClientTextbox`, members of a group. `OdRect.fromPptClientAnchor` reads PowerPoint's `SmallRectStruct` (top, left, right, bottom i16) or `RectStruct` (i32). More than `maxSlideShapes` shapes or groups nested deeper than `maxGroupNesting` is a `ResourceLimitError` |
| `odraw_shape_types.dart` | `odShapeTypePreset(msospt)`: the MSOSPT-to-DrawingML preset name table (rect, roundRect, ellipse, triangle, diamond, arrows, lines and connectors, callouts, flowchart, stars, action buttons, ...). Freeform, WordArt and host controls map to null (drawn as their bounds) |
| `odraw_blip.dart` | `OdBlipStore.read` (`OfficeArtBStoreContainer`, `OfficeArtFBSE` with embedded BLIPs or `foDelay` into the delay stream), `readBlip`: PNG, JPEG (RGB and CMYK records), DIB (given a `BITMAPFILEHEADER`, palette and `BI_BITFIELDS` accounted for), TIFF, and EMF/WMF/PICT (inflated; `isPlaceholder`: the painter draws a grey box) |

## PPT (`lib/src/engines/office/legacy/ppt/`)

`PptReader().readFile(bytes)` (or `readCfb` / `readStreams`) returns a
`PptPresentation`; `pptToIr(presentation)` returns a `PptConversion` (a
`PptxDocument` plus the picture bytes). The Office engine does both in the
worker (`pipeline/open_pipeline.dart`), wraps the pictures in an in-memory
uncompressed zip (`ppt_media.dart`) so the unchanged `ImageStore` serves
`ppt/media/imageN.ext`, and hands the IR to the PPTX layout and painter. The
handle reports `OfficeFormat.ppt`.

Files: `ppt_records.dart` (record types, placeholder map), `ppt_text.dart`
(`PptPF`/`PptCF` character and paragraph formatting, `StyleTextPropAtom`,
`TxMasterStyleAtom`, `TextRulerAtom`, text atoms, interactive info),
`ppt_model.dart` (the resolved model: points, colours, styled runs),
`ppt_reader.dart`, `ppt_to_ir.dart`, `ppt_media.dart`.

| Structure | Handling |
|---|---|
| `Current User` | `headerToken` `0xF3D1C4DF` -> `PasswordRequiredError`; any other unknown token is corrupt; **no `Current User` stream = PowerPoint 95**: `UnsupportedFormatError('PowerPoint 95 is not supported')` |
| `UserEditAtom` chain, `PersistDirectoryAtom` | Followed from `offsetToCurrentEdit` through `offsetLastEdit`; directories merged **newest first**, so a slide rewritten by a later edit wins. A loop in the chain, a bad atom, more than 4096 edits: `CorruptDocumentError`. A non-zero `encryptSessionPersistIdRef` or a `CryptSession10Container` persist entry: `PasswordRequiredError` |
| `DocumentContainer` | `DocumentAtom` slide size (master units, 576/in, to points), `FontCollection` (`FontEntityAtom` names), `ExObjList` hyperlinks (`ExHyperlinkAtom` id to the target `CString`, or the location as `#...`), the drawing group's BStore |
| `SlideListWithText` | Instance 0: slides in order (`SlidePersistAtom` -> persist id, slide id) plus the outline texts that follow each; instance 1: masters; notes (2) are skipped. A slide whose persist entry is missing is skipped with a warning; more than 5000 slides: `ResourceLimitError('maxSlides')` |
| `SlideContainer` | `SlideAtom` (master id, `fMasterObjects`/`fMasterScheme`/`fMasterBackground`), `SlideShowSlideInfoAtom` hidden flag, `ColorSchemeAtom`, `PPDrawing`. A slide that follows the master scheme uses the master's colours; one that follows the master background has none of its own |
| `MainMasterContainer` | `TxMasterStyleAtom` per text type (title, body, notes, other, centre body/title, half and quarter body): five indent levels of paragraph + character defaults. The file stores each level as the changes to the level above, so levels are accumulated; centre/half/quarter body overlay body, centre title overlays title. Master shapes and background |
| Shapes | Everything from OfficeArt above. Client anchors are master units / 8 = points. Placeholders (`OEPlaceholderAtom`) map to PPTX types: title, ctrTitle, body, subTitle, dt, ftr, sldNum, hdr, obj, chart, tbl, clipArt, dgm, media, pic, sldImg |
| Fill / line | Explicit `fFilled`/`fLine` wins; if the file does not say, a shape is filled when it has a fill colour/type (a line when it has a line colour/width, or is a line shape). Solid and shaded (gradient stops from `fillShadeColors`, else colour + back colour) fills; picture/texture fills are skipped. Scheme and RGB colours resolve against the slide's `ColorSchemeAtom`; palette/system colours are not resolved |
| Text | `ClientTextbox` (`TextHeaderAtom`, `TextCharsAtom` UTF-16 / `TextBytesAtom` Windows-1252, `StyleTextPropAtom`, `TextRulerAtom`) or, for outline placeholders, the entry of the slide's `SlideListWithText` set that `OutlineTextRefAtom` indexes (0-based). `\r` ends a paragraph, `\v` is a line break. Per character: bold, italic, underline, size, font (font collection index), colour (RGB or scheme); per paragraph: alignment, bullet (char + font; Wingdings/Symbol glyphs mapped to Unicode), margins, line and paragraph spacing, indent level. Layers: master text type/level, then ruler margins, then the explicit runs |
| Pictures | `pib` of a picture frame (type 75) indexes the BStore; BLIPs come from the FBSE or the `Pictures` stream (`foDelay`). Crop is read (the IR has no crop yet) |
| Hyperlinks | `InteractiveInfo`/`InteractiveInfoAtom` (shape level) and `InteractiveInfo` + `TxInteractiveInfoAtom` (character ranges) resolve through the `ExObjList`; they are in `PptShape.hyperlink` and `PptRun.hyperlink`. The PPTX IR has no hyperlink field yet, so they do not reach the viewer |

### Mapping to the PPTX IR (`pptToIr`)

* Hidden slides are left out (as the PPTX parser does for `show="0"`); `includeHidden: true` keeps them. Slide names are `Slide N` over the slides kept.
* **Text is resolved in the reader, not by `PptxInheritance`.** The IR's inheritance replaces body-placeholder bullets with the master's and recognises "unset" run styles by the 18 pt black default, so only title, centred title and subtitle placeholders keep their `placeholderType` (the layout centres them), and for those an explicit 18 pt / black is nudged by an invisible amount (18.02 pt, `#000001`) to stay as written. Body, date, footer and number placeholders become ordinary shapes whose text is already styled.
* A placeholder with no anchor takes the rectangle of the master placeholder of the same type (else of the master body).
* The IR paints only a slide's own shapes, so the **master's non-placeholder shapes are placed under the slide's shapes** when `fMasterObjects` is set; master placeholders (the "Click to edit..." prompts) are not drawn.
* Background: slide colour, else master colour, else the scheme background. Gradients are painted as their average colour (the IR's behaviour).
* Groups map to `PptxGroup` with `FSPGR` as the child space; flips, rotation (16.16 degrees clockwise) and preset adjust values (`roundRect`) carry over.

### Known gaps (PPT)

* **Pictures:** EMF, WMF and PICT draw as grey placeholders (Flutter cannot decode them); CMYK JPEGs are not converted; picture crop and picture fills are not applied.
* **Text layout is the PPTX layout's:** text frame insets, autofit, vertical anchor (other than the title/subtitle centring), tab stops, text direction, super/subscript, shadow/emboss and strike are read or ignored but not drawn.
* **Not read:** notes, handout masters, title-master layout switching (a slide uses the master its `masterIdRef` names), animations, transitions, tables (they are groups of rectangles and text boxes, so they draw as such), charts and OLE objects (their preview picture is drawn if it is a picture frame), WordArt effects (the text is shown as plain text), field codes in text (`*` markers on master placeholders; date/slide-number fields are not expanded), PowerPoint 2007+ extensions in `TextCFException`/`TextPFException`.
* **Body-placeholder text** that the PPTX inheritance would restyle is resolved by the reader instead (see above), so a PPT body placeholder never picks up OOXML-style layout inheritance.
* **Outline text index** is taken as 0-based into the texts of the slide's set; this follows the specification but is covered by synthetic files only (the one real fixture has no text on its slides).
* Dash styles and arrowheads are read (`PptLine.dash`) but the IR's outline has neither.
* Glyphs outside the bundled fonts (CJK, ...) fall back to the platform font; in tests they show as boxes.
* Encrypted files are not decrypted (P8); PowerPoint 95 is rejected.

Limits: `maxSlideShapes` (per slide, counting groups), `maxGroupNesting`,
`maxCfbEntries`, stream size bounded by `maxUncompressedBytes`, at most 5000
slides, 100 x `maxSlideShapes` shapes over all slides (a slide may be listed
more than once), 4096 edits, 4096 hyperlinked ranges per text; a record length
past its parent is clamped.

## Parity and fuzz

* `test/engines/office/legacy/xls_oracle_parity_test.dart` compares the reader
  with the committed Office Oxide dumps (`test/fixtures/legacy/expected/`;
  tooling in `tool/oracle/office_oxide`, see its README). `sample.xls`:
  15/15 cells, sheets, formats and merges identical.
* Fuzz (deterministic seeds): mutated CFB containers and mutated BIFF streams may
  only produce typed errors (`cfb_reader_test.dart`, `xls_reader_test.dart`);
  mutated PPT streams (a synthetic deck and `sample.ppt`, 1500 + 800 seeds),
  whole files, `Current User`, OfficeArt drawings and style records
  (`ppt/ppt_fuzz_test.dart`).
* `test/engines/office/legacy/ppt/ppt_oracle_parity_test.dart`: the PPT reader
  against the committed Office Oxide dumps and an independent record scan.
  Office Oxide's PowerPoint conversion is lossy (it emits one slide for the
  five-slide `sample.ppt`, using the master's sample text; merges the later
  slides of a synthetic deck, hidden ones included; drops slides without
  text and all pictures; double encodes non-ASCII text), so slide counts are
  checked against the `SlideListWithText` records (equal) and bound the
  oracle's, text is compared as normalised unique paragraphs (100% of the
  oracle's text is in the reader's: sample 6/6 paragraphs, `text_deck` 12/12),
  and shape counts are compared with a record scan (identical:
  `sample.ppt` 1 per slide, `shapes_deck` 12). Tooling:
  `tool/oracle/office_oxide/bin/dump_ppt.dart`, `regenerate_ppt_expected.sh`.
* Goldens: `sample.xls` (two sheets) and `sample.ppt` slide 1
  (`ppt/goldens/`, macOS, `--tags golden`).
* Real-world coverage is thin: one real file per format (Apache POI
  `SampleSS.xls`, `pictures.ppt`) plus synthetic ones (XLS workbooks from the
  test BIFF writer, PPT decks from the test PPT writer
  `test/engines/office/legacy/ppt/ppt_writer.dart`). `pictures.ppt` has
  pictures and master text but no slide text, so slide text, styles,
  placeholders, groups and hyperlinks are verified against decks written by
  the same author as the reader (checked against [MS-PPT]; the master styles
  of `pictures.ppt` confirm the style-record layouts). See
  `test/fixtures/legacy/PROVENANCE.md`.
