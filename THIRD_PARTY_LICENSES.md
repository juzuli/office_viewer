# Third-party licenses

`office_viewer` is MIT licensed (see [LICENSE](LICENSE)). It bundles or depends
on the following. Pub dependencies keep their own licenses: see each package's
`LICENSE` after `flutter pub get`.

## Dart dependencies

| Package | Use | License |
|---|---|---|
| `archive` | ZIP / OPC package reading | MIT (see the package) |
| `xml` | OOXML parsing | MIT (see the package) |
| `crypto` | Hashing for document encryption (later phases) | BSD-3-Clause |
| `pointycastle` | AES for document encryption (later phases) | MIT |
| `meta` | Annotations | BSD-3-Clause |
| `pdfrx` (+ PDFium) | **Temporary** PDF renderer, removed in P4 | MIT (pdfrx); BSD-3-Clause / Apache-2.0 (PDFium) |
| `pigeon` | Dev-only: generates the native channel code (unused until P4) | BSD-3-Clause |

## Bundled fonts (SIL OFL 1.1)

Used to render Office documents with metric-compatible substitutes. The files
live in `assets/fonts/`.

### Liberation fonts

- Source: https://github.com/liberationfonts/liberation-fonts (2.1.5)
- Files: `assets/fonts/Liberation{Sans,Serif,Mono}-*.ttf`
- License: SIL Open Font License 1.1

### Carlito

- Source: https://github.com/googlefonts/carlito (commit used via jsDelivr mirror of `fonts/ttf`)
- Files: `assets/fonts/Carlito-*.ttf`
- Metric-compatible with Calibri. License: SIL Open Font License 1.1

### Caladea

- Source: https://github.com/googlefonts/caladea
- Files: `assets/fonts/Caladea-*.ttf`
- Metric-compatible with Cambria. License: SIL Open Font License 1.1

The font set is subset, renamed and given a provenance file in P3.

## Test fixtures

Fixtures under `test/fixtures/` carry their own `PROVENANCE.md` files (Apache
POI samples are Apache License 2.0). They are not part of the published
package.

## Development tooling (not shipped)

`tool/oracle/office_oxide` is a standalone, dev-only Dart package that drives
the [Office Oxide](https://github.com/yfedoseev/office_oxide) native library
(MIT OR Apache-2.0) to produce reference conversions for legacy-format parity
tests. See `tool/oracle/office_oxide/THIRD_PARTY_LICENSES.md`. It is excluded
from the published package.
