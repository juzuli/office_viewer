# PDF corpus for the native render backends

34 PDFs and `expected.json`, copied **unchanged** from `tool/spikes/pdf_corpus/`
(see its `PROVENANCE.md` for how each file was generated and which passwords
the encrypted ones use). They were produced locally from text we wrote with
headless Chrome, CoreGraphics, PDFKit and a Python generator, so there is no
third-party content or licence concern. The one third-party file of the spike
corpus, `example_app_sample.pdf`, is not copied: the integration tests read
`example_app/assets/sample.pdf` instead (see `example_app/assets/SAMPLES.md`).

`expected.json` is the ground truth per file (page count, effective MediaBox,
normalised `/Rotate`, encryption, password).

`example_app/assets/pdf_corpus` is a symlink to this directory so the device
integration tests (`example_app/integration_test/pdf_backend_test.dart`) bundle
the same files.

Used by:

* `example_app/integration_test/pdf_backend_test.dart` (Android emulators and
  macOS): page sizes and rotations against `expected.json`, non-blank tiles,
  tile-offset consistency, rotated pages against their unrotated twins,
  cancellation, and the password matrix.
* The pure-Dart PDF layer's parser tests (P4b/P4c) may use the same files.

Passwords: see `tool/spikes/pdf_corpus/PROVENANCE.md`
(`pdfkit_encrypted_user.pdf` is `open-sesame`, `quartz_encrypted_rc4_40.pdf`
is `user40`, `quartz_encrypted_rc4_128.pdf` is `user128`,
`pdfkit_encrypted_cjk.pdf` is `pass-cjk`, `pdfkit_encrypted_owner_only.pdf`
opens without a password).
