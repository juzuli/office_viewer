# PDF test fixtures

Both files are copied unchanged from `tool/spikes/pdf_corpus/` (see its
`PROVENANCE.md`): generated locally on macOS with CoreGraphics / PDFKit from
text we wrote, so there is no third-party content or licence concern.

| File | What | Password |
|---|---|---|
| `quartz_single_a4.pdf` | One A4 page (595.28 x 841.89 pt), CoreGraphics output | none |
| `pdfkit_encrypted_user.pdf` | One US Letter page, PDFKit rewrite with a user password (R3 RC4) | user `open-sesame`, owner `owner-secret` |
