# Third-party licenses

`office_viewer` is MIT licensed (see [LICENSE](LICENSE)). It bundles or depends
on the following. Pub dependencies keep their own licenses: see each package's
`LICENSE` after `flutter pub get`.

No PDFium, pdfrx or other third-party native code is bundled: PDF pages are
drawn by the operating system (Android `PdfRenderer`, Apple CoreGraphics), and
the legacy Office formats are read by pure-Dart code written from the open
Microsoft specifications.

## Dart dependencies

| Package | Use | License |
|---|---|---|
| `archive` | ZIP / OPC package reading | MIT (see the package) |
| `xml` | OOXML parsing | MIT (see the package) |
| `crypto` | MD5 / SHA hashing for PDF password handling | BSD-3-Clause |
| `pointycastle` | AES for encrypted PDFs | MIT |
| `meta` | Annotations | BSD-3-Clause |
| `pigeon` | Dev-only: generates the Dart / Kotlin / Swift channel code for the PDF backends | BSD-3-Clause |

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

Licence: SIL Open Font License 1.1 for all five. **Caladea: upstream licence to
confirm.** This repository (and the licence name record embedded in the font
files) says OFL 1.1; some mirrors list Apache-2.0. The OFL text is kept as found
until that is confirmed.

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
