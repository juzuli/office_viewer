# Spike (c): pure-Dart PDF structure parser

**Question:** can a small pure-Dart reader get page count, MediaBox and
rotation (and detect encryption) without a native PDF library, on a varied
corpus? **Threshold:** opens at least 95% of the corpus (the rest fall back to
render-only).

**Result: GO. 35 of 35 files (100%) parsed with page count, every page's
MediaBox, every page's rotation and the encrypted flag all matching the
PDFKit ground truth.**

Run: `cd tool/spikes/pdf_parser_spike && dart pub get && dart run bin/pdf_spike.dart ../pdf_corpus`
(corpus and provenance: `tool/spikes/pdf_corpus/`).

| Measure | Value |
|---|---|
| Files parsed correctly | 35 / 35 (100%) |
| Via normal xref path | 33 |
| Via whole-file repair scan | 2 (the deliberately damaged files: bad `startxref`, truncated without xref/trailer) |
| Encrypted files read (page tree is plaintext) | 6 / 6 (RC4-40, RC4-128 R3/R4; user-password and owner-only) |
| Time per file (Dart VM JIT, macOS arm64, mean of 5 runs) | median 0.08 ms, p95 0.67 ms, max 1.22 ms (60-page Chrome file 0.78 ms, 684 KB sample 0.06 ms) |
| Code size | one file, `lib/pdf_lite.dart` (about 620 lines), only dependency `package:archive` (Flate) |
| Mutation fuzz (700 inputs: truncation and 10 random byte flips per input) | 483 parsed, 217 `PdfParseError`, **0 other exceptions**, slowest 31 ms |

Features exercised and passing: classic xref tables with multiple subsections
and generation numbers; xref streams (Flate, `/W`, `/Index`, PNG-Up predictor);
object streams; hybrid `/XRefStm` files; `/Prev` chains (3 revisions, classic
and xref-stream); 3-level page trees with inherited `MediaBox`/`Rotate`;
indirect and reversed MediaBox; `/Rotate` of -90/450/810 normalised;
non-zero-origin boxes; `%PDF` header after 720 bytes of junk; wrong `/Length`
tolerance (falls back to scanning for `endstream`).

Caveats (be honest about what 100% means):

- 13 of the 35 files are synthetic and were written by the same person as the
  parser. Mitigation: PDFKit independently agrees with the generator's expected
  values on the 12 it can open, and Chrome/Quartz/PDFKit files (22) are real
  producer output.
- Not in the corpus (no local producer, no downloads): linearized files, AES-256
  (R5/R6) and any encrypted object stream (needs the P5 decrypt layer: the
  parser would throw and the caller falls back to render-only), Word/LaTeX/
  Acrobat/scanner output, real-world corrupt files. The threshold should be
  re-checked on a larger real corpus before 0.1 ships.
- Timing is JIT on a desktop. Expect a few times slower on a mid-range phone,
  still far below 10 ms for these sizes; cost scales with xref size, not file
  size (streams are skipped).
- Only structure is parsed. Text, fonts, links, outline, decryption and
  content-stream interpretation are P5 work.

**Decision:** keep the pure-Dart structure layer as planned. The 95% threshold
is met with margin on this corpus; design the real parser with the same
repair-scan fallback and a typed error so the viewer can degrade to
render-only.
