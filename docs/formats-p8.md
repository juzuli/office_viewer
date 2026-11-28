# Text formats, encryption and OpenDocument (P8)

Everything here is pure Dart, implemented from the open specifications
([MS-OFFCRYPTO], RFC 4180, ODF 1.2/1.3) and feeds the existing IR seams: CSV and
ODS produce an `XlsxWorkbook`, TXT and ODT a `DocxDocument`, ODP a
`PptxDocument`. Paths are under `lib/src/engines/office/`.

```
bytes -> sniffContainer
  zip  -> ZipIndex -> mimetype says ODF?  -> OdfPackage -> Odt|Ods|OdpConverter
                   -> otherwise           -> OOXML parsers (unchanged)
  cfb  -> CfbReader.kind
          encryptedOoxml -> decryptOoxmlPackage (Standard | Agile) -> the zip branch
          rightsManaged  -> EncryptionUnsupportedError
          excel97 / word97 / powerPoint97 -> XLS / DOC / PPT readers (RC4 / CryptoAPI inside)
  text / unknown, named .csv/.tsv -> CsvReader ; .txt/.text/.log (or undeclared text) -> TxtReader
```

Head-byte rules win over names (`%PDF`, zip, CFB); a name only picks CSV against
TXT. `OfficeFormat.txt` covers `txt`, `text` and `log`; `csv` covers `csv` and `tsv`.

## CSV (`text/csv_reader.dart`, `text/encoding.dart`)

* **Encoding:** UTF-8 / UTF-16 BOMs, UTF-16 without a BOM (a zero byte at every other
  position of the head), valid UTF-8, else Windows-1252.
* **Delimiter:** `,` `;` tab `|`, chosen from the first 64 KB by the most consistent field
  count over the first 100 records (quote aware, at least two fields); `.tsv` forces tab.
* **Parser:** RFC 4180 plus leniency: `""` escapes, embedded CR/LF, CRLF/LF/CR records,
  ragged rows, trailing empty fields, a quote inside an unquoted field is literal, text
  after a closing quote is kept, an unterminated quote runs to the end.
* **Cells are text** (`inlineStr`): `=SUM(A1)` is shown literally. A plain number
  (sign, digits, fraction, exponent; a decimal comma when the delimiter is not a comma) is
  right aligned, but its text is untouched (`007` stays `007`). Column widths follow the
  content (8.43 to 60 characters).
* **Truncation (roadmap Q17):** at `ResourceLimits.maxSheetCells` the file is cut. The
  sheet name gets the suffix ` (truncated)`, the row after the last one read is a notice
  (`Showing the first N rows. The file has more data than this viewer shows.`), the
  workbook carries a warning and `XlsxSheet.truncated` is set. The handle's `warnings`
  list has it. `maxTableCells` is not applied to CSV (it throws for XLSX).
* NUL bytes: `UnsupportedFormatError('binary data')`.

## TXT (`text/txt_reader.dart`)

Same encoding detection. Binary (any NUL, or more than 5% control characters other than
tab, LF, CR, FF in the first 64 KB) is `UnsupportedFormatError('binary data')`. Newlines are
normalised, tabs expand to eight-column stops, a form feed is a page break, other control
characters are dropped. One line is one paragraph in `OV Mono` 10 pt on a Letter page with
0.75 inch margins (84 columns); the paginator wraps long lines. A line over 4096 characters
(a minified file, a 10 MB line) is hard wrapped into 4096-character paragraphs, at a space
when one is within 256 characters of the cut.

## Encryption (`crypto/`)

| File | Role |
|---|---|
| `encryption_info.dart` | Parses `EncryptionInfo`: Standard 3.2 / 4.2 (binary header), Agile 4.4 (XML, size/depth/element guarded), extensible 3.3 / 4.3 -> `EncryptionUnsupportedError`. |
| `standard.dart` | SHA-1, 50 000 rounds, key from the two-hash expansion, AES-ECB, verifier. Standard with RC4 -> `EncryptionUnsupportedError`. |
| `agile.dart` | Spec hash (SHA-1/256/384/512), `spinCount` up to 10 000 000, AES-CBC, 4096-byte segments with per-segment IVs, verifier, HMAC over the whole `EncryptedPackage` (`integrity check failed` is a `CorruptDocumentError`, not a wrong password). |
| `key_derivation.dart` | Hashes, the iterated password hash (cancel probe every 10 000 rounds), AES, a seekable RC4, the block-keyed RC4 stream. |
| `rc4_cryptoapi.dart` | RC4 (version 1.1, MD5) and RC4 CryptoAPI (x.2, SHA-1, 40 to 128 bit) headers, key per block, verifier. |
| `legacy_streams.dart` | `decryptXlsStream`, `decryptDocStreams`. |
| `ooxml_decrypt.dart` | `decryptOoxmlPackage` and `VelvetSweatshop`. |

Limits: `spinCount` <= 10 000 000 (`ResourceLimitError`, limit name `spinCount`), key bits in
{128, 192, 256} (Agile), salt 16 to 64 bytes, declared plaintext size <= the stream and
<= `maxUncompressedBytes`. **Cancellation:** the whole open runs in a worker isolate that
`runOffUiIsolate` now **kills** when the open's `CancellationToken` fires, so a 10 million
round derivation stops at once; the derivation also polls an optional probe every 10 000
rounds when called in-process. Wrong password: `IncorrectPasswordError`; none given:
`PasswordRequiredError`; an empty string counts as an attempt.

**VelvetSweatshop (Q9).** With no password the pipeline silently tries it for OOXML
packages unless the file name says `.docx` / `.pptx`, and for XLS `FILEPASS`.

**Legacy schemes**, all addressed by **stream offset** (block = offset / block size):

* **XLS** (1024-byte blocks, absolute offset in the workbook stream): the records after
  `FILEPASS` are decrypted record by record; record headers, `BOF`, `FILEPASS`, `UsrExcl`,
  `FileLock`, `InterfaceHdr`, `RRDInfo`, `RRDHead` and the `lbPlyPos` of `BOUNDSHEET8` stay
  plain. The reader then runs on the plain copy.
* **DOC** (512-byte blocks): the `EncryptionHeader` is at the start of the table stream
  (`lKey` bytes); `WordDocument` is encrypted from byte 68, the table stream after its
  header, `Data` entirely.
* **PPT:** `CryptSession10Container` (named by `UserEditAtom.encryptSessionPersistIdRef`)
  holds the CryptoAPI header; every persist object is encrypted on its own, header and
  body, with the key of block = its persist id; each record of the `Pictures` stream with
  block 0.
* XOR obfuscation stays `UnsupportedFormatError`.

### How this was verified, and what was not

No Office-encrypted file was available offline. The tests use **spec-driven encryptors**
(`test/engines/office/helpers/office_encryptors.dart`, written without sharing code with the
decryptors) and known answers for the primitives (RC4 `Key`/`Plaintext`, FIPS-197 and SP
800-38A AES vectors). They prove the decryptors agree with the specification as read; they
cannot prove byte-for-byte compatibility with every Office writer. Real files from Office
365, Office 2003 and LibreOffice (manual checks in roadmap section 6.2) are still needed,
above all for: the stream-offset model of the XLS/DOC keystream, the 68-byte clear DOC
header, the PPT persist-object and `Pictures` block numbers, and 40-bit CryptoAPI keys.

## OpenDocument (`odf/`)

`OdfPackage` reads the `mimetype`, the manifest (any `encryption-data` ->
`EncryptionUnsupportedError`), `content.xml` and `styles.xml` (guarded XML). Drawings,
charts and formulas are `UnsupportedFormatError`; `-template` types open. `OdfStyles` merges
the common styles of `styles.xml` with the automatic styles of the part being read (the two
parts have separate `P1`, `T1` namespaces) along the parent-style chain and family defaults.

* **ODT -> `DocxDocument`:** paragraphs and headings (`pStyleId` `Heading1`..`Heading9`),
  spans, ODF whitespace rules, lists (bullets, numbers, nesting, start values), tables
  (column and row spans, fills, borders, row heights), inline images from the package,
  links, page breaks, master pages (size, margins, header/footer, a section break wherever
  a paragraph style names another master page), `PAGE` / `NUMPAGES`, text-box frames
  (their paragraphs follow the anchor). Not shown: footnotes, annotations, wrap around
  floating images, columns, charts and objects (counted in `warnings`).
* **ODS -> `XlsxWorkbook`:** a cell shows the text stored in `text:p` (what the document
  displays); the value type only sets alignment. **Repeat clamps:** an empty repeated
  cell, row or column is not materialised (every ODS row ends in a 1024-fold empty cell,
  every sheet in a million-fold empty row); a cell with content repeats up to 16384
  columns, a row with content up to 5000 times; a visibly styled empty cell keeps at most
  64 copies; all cells together stay under `maxSheetCells` (beyond it the sheet is
  truncated with a warning). Hidden sheets are left out; hidden rows and columns,
  merges, widths, heights, basic cell styles and hyperlinks are read.
* **ODP -> `PptxDocument`:** `draw:page` to slide, size from the master page layout,
  background from the slide or master `draw:fill-color`, master decorations drawn under
  the slide, groups flattened, text boxes, pictures, tables, `draw:custom-shape`
  (ellipse, rectangle, rounded rectangle, diamond, triangles, right arrow, else a
  rectangle), `rect`, `ellipse`, `line`. Rotation (`rotate` and `translate` in
  `draw:transform`) follows the ODF convention as read from the specification and is not
  verified against LibreOffice output. Freeform polygons and paths are skipped.

Fixtures: `test/fixtures/odf/` (see its PROVENANCE.md).
