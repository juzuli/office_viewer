# Legacy Office readers (P5)

Pure-Dart readers for the 97-2003 binary formats, implemented from the open
specifications ([MS-CFB], [MS-XLS], [MS-DOC], [MS-PPT], [MS-ODRAW]). Apache POI and xlrd
are behaviour references only. Each reader produces the **same IR** the OOXML
pipeline already lays out and paints, so a legacy file shares the tile painter,
limits, fonts and viewer with its OOXML sibling.

```
bytes -> sniffContainer (zip | cfb | text)
         cfb -> CfbReader.parse -> cfb.kind (sniffCfb)
                encryptedOoxml -> decrypt (docs/formats-p8.md) -> the zip pipeline
                rightsManaged  -> EncryptionUnsupportedError
                excel97        -> XlsReader -> XlsxWorkbook -> XlsxSheetIndex -> XlsxTilePainter
                word97         -> DocReader -> DocxDocument -> DocxPaginator (progressive pages)
                powerPoint97   -> PptReader -> PptPresentation -> pptToIr -> PptxDocument
                                  -> PptxInheritance/PptxLayout -> SlideContent -> tile painter
                unknown        -> UnsupportedFormatError
```

Routing is by **content**, not by file extension: an Excel 97 workbook opens as
XLS, a Word 97 document as DOC and a PowerPoint 97-2003 file as PPT whatever
they are called. A compound file of another kind (for example opened by an
engine that does not read it) is a `FormatMismatchError`.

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
| `FILEPASS` | RC4 / RC4 CryptoAPI: decrypted up front by `decryptXlsStream` (see [formats-p8.md](formats-p8.md)); no password: `VelvetSweatshop` is tried, else `PasswordRequiredError`; wrong password `IncorrectPasswordError`. XOR obfuscation: `UnsupportedFormatError` (roadmap section 5) |
| `BOUNDSHEET8` | Name, hidden / very hidden (left out unless `includeHidden`, then `XlsxSheet.hidden`), sheet offset. Chart sheets and macro sheets are skipped with a warning |
| `SST` + `CONTINUE` | Strings split across records (flags byte repeated), rich-text runs and phonetic data skipped, counts treated as untrusted |
| `FONT`, `FORMAT`, `XF`, `PALETTE` | Fonts (id 4 skipped), custom number formats (built-ins resolve through `number_format.dart`), alignment, wrap, borders, solid fills, palette colours. Pattern fills other than solid are recorded but not painted |
| `DATEMODE`, `CODEPAGE` | 1904 system passed to the number formatter; BIFF8 strings are Unicode so the code page is not applied |
| `ROW`, `COLINFO`, `DEFCOLWIDTH`, `DEFAULTROWHEIGHT` | Row heights/hidden, column widths/hidden; a non-default `DEFCOLWIDTH` applies to columns `COLINFO` does not cover; a non-default `DEFAULTROWHEIGHT` to rows that hold cells but have no `ROW` record |
| `LABELSST`, `LABEL`, `NUMBER`, `RK`, `MULRK`, `BOOLERR`, `BLANK`, `MULBLANK` | Cell values; blanks keep their style |
| `FORMULA` (+ `STRING`) | Cached result: number, boolean, error, string (from the following `STRING`, also after `SHRFMLA`/`ARRAY`), empty string. The formula text is **not** decoded |
| `MERGECELLS`, `HLINK` | Merges (limit `maxMergedRanges`); hyperlinks (URL moniker, string moniker, file moniker, in-workbook location, display text) on `XlsxSheet.hyperlinks` |
| `WINDOW2`, `PANE` | `showGridLines` (honoured by the painter), `frozenRows` / `frozenCols` (the viewer keeps them pinned while you scroll) |
| `MSODRAWING`, `MSODRAWINGGROUP` | Pictures, read through the OfficeArt reader. Charts and other drawing objects are skipped, one warning each |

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
| `odraw_blip.dart` | `OdBlipStore.read` (`OfficeArtBStoreContainer`, `OfficeArtFBSE` with embedded BLIPs or `foDelay` into the delay stream), `readBlip`: PNG, JPEG (RGB and CMYK records), DIB (given a `BITMAPFILEHEADER`, palette and `BI_BITFIELDS` accounted for), TIFF, and EMF/WMF/PICT (inflated). `isPlaceholder` is true for PICT and TIFF only (the painter draws a grey box); EMF and WMF are rendered by the image store's metafile player ([metafiles.md](metafiles.md)) |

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
| `Current User` | `headerToken` `0xF3D1C4DF` -> encrypted (decrypted with the password, else `PasswordRequiredError`); any other unknown token is corrupt; **no `Current User` stream = PowerPoint 95**: `UnsupportedFormatError('PowerPoint 95 is not supported')` |
| `UserEditAtom` chain, `PersistDirectoryAtom` | Followed from `offsetToCurrentEdit` through `offsetLastEdit`; directories merged **newest first**, so a slide rewritten by a later edit wins. A loop in the chain, a bad atom, more than 4096 edits: `CorruptDocumentError`. A non-zero `encryptSessionPersistIdRef` names the `CryptSession10Container` that starts the decryption (each persist object and each picture, see [formats-p8.md](formats-p8.md)); a session record in a file not flagged encrypted is `PasswordRequiredError` |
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
* **Text is resolved in the reader, not by `PptxInheritance`.** Every run carries `RunExplicit.all` and every paragraph `resolved: true`, which the inheritance reads as "all stated, leave alone" (the earlier 18.02 pt / `#000001` nudge is gone). Only title, centred title and subtitle placeholders keep their `placeholderType` (the layout centres them, and they draw no bullet). Body, date, footer and number placeholders become ordinary shapes whose text is already styled.
* **Tables:** a group of two or more rectangles (plain `rect` shapes, no rotation) whose edges tile a grid exactly, with no gaps or overlaps, becomes a `PptxTable`: column widths and row heights from the edges, a rectangle spanning several grid cells becomes a merged cell, fill and line from the rectangle, text from its text body. Anything else stays a group.
* **Gradients:** shades (`fillType` 4..7) are painted as real gradients. The angle is `fillAngle` (16.16 degrees, clockwise from +x, like `a:lin/@ang`); types 5 and 6 are radial from the `fillToLeft` / `fillToTop` point (centre by default). `fillShadeColors` gives the stops, else the fill and back colours.
* **Lines:** `lineDashing` maps to dash patterns (system and GEL dash / dot families); arrowheads are not read.
* **Pictures:** the crop (`cropFromTop` ... ) reaches the IR as `srcCrop` and is applied.
* A placeholder with no anchor takes the rectangle of the master placeholder of the same type (else of the master body).
* The IR paints only a slide's own shapes, so the **master's non-placeholder shapes are placed under the slide's shapes** when `fMasterObjects` is set; master placeholders (the "Click to edit..." prompts) are not drawn.
* Background: slide colour, else master colour, else the scheme background (a solid colour; a gradient background uses its first stop).
* Groups map to `PptxGroup` with `FSPGR` as the child space; flips, rotation (16.16 degrees clockwise) and preset adjust values (`roundRect`) carry over.

### Known gaps (PPT)

* **Pictures:** EMF and WMF are drawn by the pure-Dart metafile player ([metafiles.md](metafiles.md); EMF+-only pictures stay placeholders); PICT and TIFF draw as grey placeholders (nothing decodes them); CMYK JPEGs are not converted; picture fills (fill types 2 and 3) are not applied (crop is).
* **Text layout is the PPTX layout's:** the PPT text frame insets and anchor are not read (PowerPoint defaults apply, and titles / subtitles centre vertically), autofit, tab stops, text direction, super/subscript, shadow/emboss and strike are read or ignored but not drawn.
* **Not read:** notes, handout masters, title-master layout switching (a slide uses the master its `masterIdRef` names), animations, transitions, tables that are not an exact rectangle grid (those draw as groups), charts and OLE objects (their preview picture is drawn if it is a picture frame), WordArt effects (the text is shown as plain text), field codes in text (`*` markers on master placeholders; date/slide-number fields are not expanded), PowerPoint 2007+ extensions in `TextCFException`/`TextPFException`.
* **Body-placeholder text** is resolved by the reader (see above), so a PPT body placeholder never picks up OOXML-style layout inheritance.
* **Outline text index** is taken as 0-based into the texts of the slide's set; this follows the specification but is covered by synthetic files only (the one real fixture has no text on its slides).
* Arrowheads are not read (dash styles are).
* Glyphs outside the bundled fonts (CJK, ...) fall back to the platform font; in tests they show as boxes.
* PowerPoint 95 is rejected. Encrypted files need the password (RC4 CryptoAPI only).

Limits: `maxSlideShapes` (per slide, counting groups), `maxGroupNesting`,
`maxCfbEntries`, stream size bounded by `maxUncompressedBytes`, at most 5000
slides, 100 x `maxSlideShapes` shapes over all slides (a slide may be listed
more than once), 4096 edits, 4096 hyperlinked ranges per text; a record length
past its parent is clamped.
## DOC (`lib/src/engines/office/legacy/doc/`)

`DocReader().readFile(bytes)` (or `readCfb`) returns a `DocReadResult`: the
**`DocxDocument` IR** the DOCX paginator already consumes (`document`), the
picture files it refers to (`images`, `imageZip()`), all bookmarks, the parsed
sections (columns included) and warnings. The Office engine opens the result
with the same progressive `DocxHandle` as a DOCX (`OfficeFormat.doc`), so
pagination, tiles, the image store and fonts are shared.

Files: `fib.dart`, `piece_table.dart`, `fkp.dart`, `sprm.dart`, `stsh.dart`
(also the font table), `sections.dart`, `lists.dart`, `fields.dart`,
`hdd.dart`, `footnotes.dart`, `bookmarks.dart`, `pictures.dart`,
`doc_to_ir.dart`.

| Structure | Handling |
|---|---|
| `FibBase`, `FibRgLw97`, `FibRgFcLcb97` | `nFib` below 0x00C1 (Word 6/95, magic `0xA5DC`): `UnsupportedFormatError('Word 6/95 is not supported')`. `fWhichTblStm` picks `0Table`/`1Table`; `fEncrypted` (RC4/CryptoAPI): decrypted with the password (`decryptDocStreams`), else `PasswordRequiredError`; with `fObfuscated` (XOR): `UnsupportedFormatError`. Story lengths (`ccpText`, footnotes, headers, endnotes) and the location pairs used are read; a FIB that does not fit is `CorruptDocumentError` |
| CLX / `PlcPcd` | `Prc` arrays and `Pcd` pieces: 8-bit compressed pieces (Windows-1252 with the [MS-DOC] 2.4.1 table, undefined bytes map to themselves) and UTF-16 pieces, mixed, in any file order (fast saves). The CP to file offset map drives the FKP lookups. `prm1` (CLX `Prc`) is applied to a piece's text; `prm0` is not decoded. Text longer than the stream is corrupt |
| `PlcfBteChpx` / `PlcfBtePapx`, FKPs | `CHPX` and `PAPX` runs by file offset (binary search; `PAPX` looked up at the paragraph mark, so paragraphs spread over pieces work). Both `PapxInFkp` size forms, `sprmPHugePapx` (Data stream). Pages past the end are skipped with a warning |
| sprm walker | Operand sizes by `spra`, variable operands (incl. `sprmTDefTable`'s 2-byte size and `sprmPChgTabs`' 255 form); unknown opcodes are skipped by size and counted (`DocReadResult.unknownSprms`, one warning) |
| Character sprms | bold, italic, strike, double strike, underline kind (`sprmCKul`: any non-zero kind underlines), caps and small caps (upper-cased), hidden text and field-vanish (dropped), size (`sprmCHps`), fonts (`sprmCRgFtc0` through `SttbfFfn`, mapped to the bundled families), colour (`sprmCIco`, `sprmCCv`, automatic), highlight (`sprmCHighlight`, drawn), character spacing (`sprmCDxaSpace`), small caps (drawn as reduced capitals), double strike, superscript/subscript (`sprmCIss`: a baseline shift at 65% size, drawn by the text layout), `sprmCIstd` character styles, toggles (0x80 same as style, 0x81 opposite), `sprmCPlain`, special-character state (`sprmCFSpec`, `sprmCPicLocation`, `sprmCSymbol` for bullets) |
| Paragraph sprms | alignment (`sprmPJc`/`Jc80`), left/right/first-line indents (both the `80` and the Word 2000 opcodes), spacing before/after, line spacing (multiple / exact / at least), keep, keep-next, page-break-before, outline level, tab stops (`sprmPChgTabs`/`PapxOperand`: left, centre, right, decimal, with dot, hyphen and underscore leaders; bar tabs skipped), right-to-left paragraphs (`sprmPFBiDi`: alignment and indents mirrored), `sprmPIlfo`/`sprmPIlvl`, `sprmPFInTable`, `sprmPFTtp`, `sprmPItap`, inner-table flags, bottom border (`BRC80`/`BRC`) |
| Table sprms | `sprmTDefTable` (cell boundaries, `TC80` merge flags, vertical alignment, cell borders), `sprmTDefTableShd`/`Shd80`/`Shd2nd`/`Shd3rd`, `sprmTSetShd`, `sprmTSetBrc`/`80`, `sprmTTableBorders`/`80`, `sprmTDyaRowHeight`, `sprmTTableHeader`, `sprmTVertMerge`/`VertAlign`, `sprmTDxaLeft`. Shading patterns are blended to a flat colour |
| `STSH` styles | `STD` records (paragraph, character, table), `istdBase` chains (a loop or a chain over 64 is cut), paragraph defaults 10 pt and the `Stshi` default font. Style ids follow the OOXML convention (`heading 1` becomes `Heading1`) so a later outline pass can use them |
| `PlcfSed` / `SEPX` | One section per `Sed`: page size and orientation (landscape swaps a portrait pair), margins with gutter, header/footer distances, title page, columns (equal columns, paginated as columns), break kind (continuous, next, even and odd page). Defaults are Word's (8.5 x 11 in, 1.25 in side margins). Margins that leave no room fall back to one inch. A section mark ends the paragraph and yields a `DocSectionBreak` |
| `PlfLst` / `PlfLfo` | `LSTF` and `LVL` (format `nfc`, start, `xst` template with level placeholders, level indents) become a `DocxNumbering` keyed by `ilfo`; start overrides and replaced levels (`LFOLVL`) are honoured; labels are counted like the DOCX reader does (a level restarts under a new parent) and the level's indents are applied before the paragraph's own. Number formats beyond decimal, roman and letter (ordinal, cardinal text, leading zero) show decimal numbers; bullets show a bullet character |
| Fields | `0x13`/`0x14`/`0x15` across paragraphs and nested; the result is shown, the instruction is not. `HYPERLINK` becomes a link (URL, `#bookmark` for `\l`, or `url#bookmark`); `PAGE`/`NUMPAGES` stay live `DocField`s so the paginator numbers pages. `PlcfFldMom` is parsed (field types) |
| Headers and footers | `PlcfHdd`: six stories per section after the six separator stories (even/default header and footer, first-page header and footer). A section with empty stories inherits the previous section's ("link to previous"). Default, first-page (only when the section has a title page) and even-page stories reach the IR; even and odd pages differ when any section has a non-empty even story. Headers carry fields (page numbers) |
| Footnotes and endnotes | `PlcffndRef`/`PlcffndTxt` and `PlcfendRef`/`PlcfendTxt`: the reference mark is shown as a superscript number (endnotes as roman numerals; custom marks as typed) and the notes are listed through `DocxDocument.footnotes` / `endnotes`; the mark is a note reference run, so the paginator numbers it and places the note at the foot of the page that references it (endnotes after the body) |
| Bookmarks | `SttbfBkmk`, `PlcfBkf`, `PlcfBkl`: names and CP ranges in `DocReadResult.bookmarks` (hidden `_Toc...` ones flagged). The IR has no anchor targets, so they are not used further |
| Pictures | `sprmCPicLocation` -> `PICF` in the Data stream -> `OfficeArtFBSE`/BLIP: PNG and JPEG are kept as they are, DIB gets a BMP header, EMF and WMF are kept (inflated when the BLIP is compressed; the metafile player draws them, see [metafiles.md](metafiles.md)), PICT and TIFF are a grey placeholder (with a warning). Size is `dxaGoal`/`dyaGoal` scaled by `mx`/`my`. OLE objects use their cached preview when it is a bitmap, else a placeholder. Only the OfficeArt records a picture needs are parsed here (the general OfficeArt reader belongs to PPT). Images reach the image store through an in-memory stored zip (`imageZip()`, paths `word/media/imageN.ext`), so nothing downstream changed |
| Tables | Rows end at the `sprmPFTtp` mark; cells at `0x07` marks. One grid is built from every row's boundaries (3-twip tolerance), horizontal merges (`fFirstMerged`/`fMerged`) become `gridSpan`, vertical merges `DocVMerge`, with widths, row height, borders, cell borders and shading. Nested tables (`sprmPItap` above 1) are flattened into the enclosing cell's paragraphs. `maxTableCells` bounds cells |

IR mapping notes: a `DocParagraph` carries its resolved `ComputedParaStyle`
(line spacing defaults to single, not the OOXML 1.15), `pStyleId`, `numId` (=
`ilfo`) and the label; runs carry `ComputedRunStyle` and links. A paragraph
that holds only a section mark produces no empty paragraph. An empty paragraph
takes its height from the paragraph mark's character formatting. U+FFFC,
control characters and unknown special characters are dropped; `0x1E`
(non-breaking hyphen) becomes `-`.

Limits: stream sizes bounded by `maxUncompressedBytes`; the text may not hold
more characters than the file has bytes (overlapping pieces are corrupt);
`maxTableCells`; every offset, count and length is checked against its stream
(`CorruptDocumentError`, never a leaked `RangeError`); list, style and FKP
tables are bounded by the stream size; style chains are cut at 64.

### Known gaps (DOC)

* No floating shapes, text boxes, drawing canvases, WordArt or `PlcSpaMom`
  anchored pictures (the `0x08` anchor is skipped and counted in one warning).
* PICT/TIFF pictures and OLE objects without a bitmap preview are
  placeholders (EMF and WMF pictures are drawn). No charts.
* Unequal columns and column separators are not read (equal columns only);
  no line numbers, page borders, paragraph borders other than the bottom one,
  frames, drop caps or section page-number formats and restarts.
* Shadow, outline, emboss, kerning and text effects are decoded or ignored but
  not drawn.
* Revision marks (tracked changes) are shown as final text with no markup;
  deleted text is not hidden; comments (the annotation story) are not shown.
* `prm0` property modifiers, table style properties other than the paragraph
  and character parts, cell padding and widths, and table text direction are
  not applied. Nested tables are flattened.
* Hyperlinks to bookmarks are links (`#name`); the IR has no anchor
  positions, so they do not scroll.
* Only Windows-1252 is used for 8-bit pieces (Far East code pages and Mac
  text show wrong glyphs); right-to-left and complex-script formatting
  (`sprmCFBiDi`, the `Bi` variants) is ignored (paragraph direction, `sprmPFBiDi`, is read).
* RC4/CryptoAPI decryption needs the password; XOR obfuscation is unsupported.
* Real-world coverage is thin: two real files (Apache POI `SampleDoc.doc` and
  an Apple `textutil` file) plus writer-built synthetic ones. The list,
  header, footnote, bookmark and picture paths have not been checked against
  Word-written files. The operand size of `sprmTDefTable` accepts both the
  `cb + 1` and `cb + 2` byte conventions because only the first was seen in
  real data.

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
* `test/engines/office/legacy/doc/doc_oracle_parity_test.dart` does the same
  for DOC against `*.doc.json`. The body text of all five DOC fixtures matches
  the oracle at >= 99% of characters (measured: 100% for four, 99.5% for the
  features document, where we show the footnote number and the oracle does
  not), paragraph structure is identical where the oracle keeps paragraphs,
  and table shapes are checked against the known content of the fixtures (the
  oracle flattens tables). The oracle's DOC quirks are listed at the top of
  that test.
* Fuzz (deterministic seeds): mutated CFB containers, mutated BIFF streams and
  mutated Word streams may only produce a document or a typed error
  (`cfb_reader_test.dart`, `xls_reader_test.dart`, `doc_fuzz_test.dart`).
  The DOC test applies byte flips, random bytes, zeroed and 0xFF runs,
  truncation and block swaps to the FIB, table, Data and text streams of five
  fixtures, plus every truncation of the Word and table streams. A one-off
  sweep of 7,500 such mutations produced no leaked untyped exception (about
  93% still read; the rest are `CorruptDocumentError` or
  `UnsupportedFormatError`).
* DOC goldens: `test/engines/office/legacy/doc/goldens/` (macOS,
  `--tags golden`).
* Real-world coverage is thin: one real XLS (Apache POI `SampleSS.xls`) plus
  three synthetic workbooks, and two real DOCs plus writer-built synthetic
  ones. See `test/fixtures/legacy/PROVENANCE.md`.
