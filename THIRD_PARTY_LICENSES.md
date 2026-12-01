# Third-party licenses

`office_viewer` is MIT licensed (see [LICENSE](LICENSE)). It bundles or depends
on the following. Pub dependencies keep their own licenses: see each package's
`LICENSE` after `flutter pub get`.

No PDFium, pdfrx or other third-party native code is bundled: PDF pages are
drawn by the operating system (Android `PdfRenderer`, Apple CoreGraphics,
Windows `Windows.Data.Pdf`), and the legacy Office formats are read by
pure-Dart code written from the open Microsoft specifications. The one
exception is the **web**, where PDF pages are drawn by pdf.js (below), shipped
as web-only assets that mobile and desktop builds never include.

## Dart dependencies

| Package | Use | License |
|---|---|---|
| `archive` | Dev-only: builds zip and deflate fixtures in tests (the package inflates with its own decoder) | MIT (see the package) |
| `xml` | OOXML parsing | MIT (see the package) |
| `crypto` | MD5 / SHA hashing for PDF password handling | BSD-3-Clause |
| `pointycastle` | AES for encrypted PDFs | MIT |
| `meta` | Annotations | BSD-3-Clause |
| `pigeon` | Dev-only: generates the Dart / Kotlin / Swift / C++ channel code for the PDF backends | BSD-3-Clause |

## pdf.js (web only, Apache-2.0)

| | |
|---|---|
| Project | [PDF.js](https://github.com/mozilla/pdf.js) by Mozilla and contributors, distributed as `pdfjs-dist` **6.5.438** (generic build, unmodified) |
| License | Apache License 2.0: `assets/web/pdfjs/LICENSE` |
| Files | `assets/web/pdfjs/pdf.min.mjs`, `pdf.worker.min.mjs`; `cmaps/` (Adobe CMap resources, BSD-3-Clause: `cmaps/LICENSE`); `standard_fonts/` (Foxit and Liberation fonts: `LICENSE_FOXIT`, `LICENSE_LIBERATION`); `iccs/` (`LICENSE`); `wasm/` (OpenJPEG, JBIG2 and QCMS decoders, BSD-2-Clause and Apache-2.0: the `LICENSE_*` files next to them) |
| Where it ships | Only in **web** builds: the pubspec declares these assets with `platforms: [web]`, and `tool/size/measure.sh` fails if one reaches an Android or macOS build. They are fetched lazily, on the first PDF opened |

## Bundled fonts (SIL OFL 1.1)

Used to render Office documents with metric-compatible substitutes. The files
live in `assets/fonts/`; the licence text is `assets/fonts/OFL.txt` and the
per-file provenance (source SHA-256, sizes) is `assets/fonts/PROVENANCE.md`.

They are **modified versions**: subset (Latin, Latin Extended-A/B, Greek,
Cyrillic, punctuation and symbols), unhinted, and **renamed**, because the OFL
Reserved Font Names ("Liberation", "Arimo", "Tinos", "Cousine", "Carlito") may
not be used by a modified version. Regenerate with `tool/fonts/build_fonts.py`
(see `tool/fonts/README.md`).

| Bundled family | Derived from | Files | Metric role |
|---|---|---|---|
| OV Sans | Liberation Sans 2.1.5 (https://github.com/liberationfonts/liberation-fonts) | `assets/fonts/OVSans-*.ttf` | Arial / Helvetica |
| OV Serif | Liberation Serif 2.1.5 | `assets/fonts/OVSerif-*.ttf` | Times New Roman |
| OV Mono | Liberation Mono 2.1.5 | `assets/fonts/OVMono-*.ttf` | Courier New |
| OV Humanist Metric | Carlito 1.104 (https://github.com/googlefonts/carlito) | `assets/fonts/OVHumanistMetric-*.ttf` | Calibri |
| OV Caladea Metric | Caladea 1.001 (https://github.com/huertatipografica/Caladea) | `assets/fonts/OVCaladeaMetric-*.ttf` | Cambria |

Licence: SIL Open Font License 1.1 for all five. For Caladea this is the licence
of the upstream repository the files come from (its `OFL.txt`, checked
2026-12-01, declares no Reserved Font Name) and of the licence record in the
font files; some Linux distributions list Apache-2.0 for their own Caladea
packages.

## Test fixtures

Fixtures under `test/fixtures/` carry their own `PROVENANCE.md` files (Apache
POI samples are Apache License 2.0). They are not part of the published
package.

## Development tooling (not shipped)

`tool/oracle/office_oxide` is a standalone, dev-only Dart package that drives
the [Office Oxide](https://github.com/yfedoseev/office_oxide) native library
(MIT OR Apache-2.0) to produce reference conversions for the legacy-reader
parity tests. **It is not part of the published package and nothing from it is
shipped in an app.** See `tool/oracle/office_oxide/THIRD_PARTY_LICENSES.md`.
