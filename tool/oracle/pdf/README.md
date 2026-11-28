# PDF oracle (dev only, never shipped)

Reference tooling for the pure-Dart PDF layer (`lib/src/engines/pdf/dartpdf`).
Everything here is regenerated on a Mac; the outputs are committed under
`test/fixtures/pdf/corpus/`.

| Script | Produces |
|---|---|
| `dump_pdfkit.swift <dir> <out.json> [charPages]` | Reference structure, text, per-character boxes, links and outline from macOS PDFKit (`expected.json`). |
| `src/gen_encrypted.py <dir>` | `enc_*.pdf`: R2-R6 encryption variants (hashlib + system `openssl`). |
| `src/gen_features.py <dir>` | `feat_*.pdf` and `feat_expected.json`: labels, destinations, text features. |
| `src/gen_synthetic.py`, `make_html.py`, `make_quartz.swift`, `make_expected.swift` | The P0 corpus generators (Chrome, Quartz, PDFKit, hand-written structure). |
| `src/dump_font_metrics.swift` + `src/gen_font_tables.py` | `text/font_tables_data.dart`: standard-14 widths, base encodings and the compact glyph list, measured from the metric-compatible macOS fonts. |
| `src/gen_cjk_normalize.py` | `text/cjk_normalize_data.dart`: NFKC of CJK radicals and compatibility ideographs. |
| `src/make_encrypted_pdfkit.swift` | Re-writes a PDF with PDFKit password options (RC4-128 on the generating macOS). |

PDFium (`libpdfium_dart.dylib` from the example app's native assets) was not
available when the P4b corpus was dumped, so PDFKit is the only reference; its
per-character boxes are tight ink boxes (see the notes in
`test/engines/pdf/dartpdf/text_corpus_test.dart`).

Regenerate the font tables:

```bash
swift src/dump_font_metrics.swift /tmp/fonts.json
python3 src/gen_font_tables.py /tmp/fonts.json ../../../lib/src/engines/pdf/dartpdf/text
python3 src/gen_cjk_normalize.py ../../../lib/src/engines/pdf/dartpdf/text
```
