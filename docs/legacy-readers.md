# Legacy Office readers (P5)

Pure-Dart readers for the 97-2003 binary formats, implemented from the open
specifications ([MS-CFB], [MS-XLS]; DOC and PPT follow). Apache POI and xlrd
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
                powerPoint97   -> FormatMismatchError(actual: ppt)     (P5c)
                unknown        -> UnsupportedFormatError
```

Routing is by **content**, not by file extension: an Excel 97 workbook opens as
XLS whatever it is called. Only a Word/PowerPoint compound file opened by an
engine that does not read it yet is a `FormatMismatchError`.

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

## Parity and fuzz

* `test/engines/office/legacy/xls_oracle_parity_test.dart` compares the reader
  with the committed Office Oxide dumps (`test/fixtures/legacy/expected/`;
  tooling in `tool/oracle/office_oxide`, see its README). `sample.xls`:
  15/15 cells, sheets, formats and merges identical.
* Fuzz (deterministic seeds): mutated CFB containers and mutated BIFF streams may
  only produce typed errors (`cfb_reader_test.dart`, `xls_reader_test.dart`).
* Real-world coverage is thin: one real file (Apache POI `SampleSS.xls`) plus
  three synthetic workbooks. See `test/fixtures/legacy/PROVENANCE.md`.
