# Deviations from the plans

Tracked differences between the written plans (the original pure-Dart OOXML
engine plan, which lived in a private, git-ignored working folder and is not in
this repo, and [`docs/roadmap-0.1.md`](roadmap-0.1.md)) and real code /
implementation choices.

| Topic | Plan said | Reality / choice |
|-------|-----------|------------------|
| Limit exceeded error | Propose `LimitExceeded` subtype if needed | Core already has `ResourceLimitError` — use it |
| Engine priority API | Propose if cheap | Not needed; registration order works |
| `OpenOptions.maxBytes` | Plan §9 100 MB compressed | Core default is 50 MB; honor `options.maxBytes` and engine `ResourceLimits` |
| WebView Office path | (older README) | Replaced by pure Dart per product decision |
| Font embedding (odttf) | Optional | Deferred; substitution table only for v1 |
| `dart pub publish --dry-run` from monorepo | Should pass | Obsolete since P2a: `packages/` is gone, so there is one package, one `.pubignore` and one dry-run (`tool/publish.sh`, the Release dry-run workflow). |
| Carlito/Caladea | Bundle both | Bundled; Calibri→Carlito, Cambria→Caladea |
| P0 spikes (a) Android `PdfRenderer` tile render and (b) Apple `CGPDF` tile render | Roadmap §4.2 P0: throwaway native spikes with emulator/device latency numbers | **Deferred to P4** (approved 2026-11-28): no throwaway native code is built in P0; the same measurements are taken against the real OS render backends when they exist. Go/no-go threshold (Android p95 < 60 ms at 2x) stays and is checked in P4. |
| Golden tests run only under `--tags golden` | Roadmap §4.2 P0: macOS-only goldens | Goldens are tagged `golden`, CI runs `flutter test --tags golden` on macOS, and the file self-skips on non-macOS hosts. package:test cannot exclude a tag by default and still include it via `--tags`, so on a macOS dev machine plain `flutter test` also runs them (cheap and tolerant: 0.5% pixel tolerance). |

| P4c: native PDF open starts concurrently with the Dart parse (roadmap §2.8 flow 2) | Dart parse and native open run at the same time; the Dart verifier answers password questions before any native open | The Dart worker first probes the head and tail of the file for `/Encrypt` (a byte search, before the parse). A file that does not look encrypted is opened natively at once, in parallel with the parse; an encrypted-looking one waits for the verdict. **On a renderer without password support (Android before 11, 11-14 without SDK extension 13) the native open always waits for the Dart verdict**: a `PdfRenderer` constructor that fails on a damaged file corrupts PDFium for the rest of the process on API 24 (observed as a SIGSEGV in `FPDF_LoadPage` after a failed open of `synth_repair_truncated.pdf`), so a file the Dart layer repaired (`wasRepaired`) goes to the decrypt-and-rewrite path first there, and no rescue is attempted after a failed native open on such a renderer. |
| P4c: rewrite as a rescue | Rewrite only for the Android password path | On a renderer with native password support, a file the OS rejects as corrupt but the Dart layer parses is opened from the Dart rewrite (typed error of the original open if the rewrite fails). Also used when the OS disagrees with the Dart password verifier. |
| P4c: `PdfStructureProvider` seam | P4a seam: `decryptToPlainPdf(source, password)` then `open(source, nativeParts, ...)` | Reshaped for the real open flow: `start(...)` returns a `PdfStructureSession` (`looksEncrypted`, `structure`, `discard`); `PdfStructure` carries `pageCount`, `pageSizes`, `labels`, `isEncrypted`, `wasRepaired`, `canCopyText` and `decryptedBytes()`. `PdfEngine` does the cross-check and owns the password/rewrite decisions; the seam stays free of dartpdf types. |
| P4c: facade additions | `DartPdfDocument` as built in P4b | Two additive members: `resolveNamed(name)` (named destination to `PartTarget`, backing `resolveNamedTarget`) and `trimCaches()` (memory pressure). No parser, security or writer code changed. |
| P4c: page cross-check | "Page sizes are cross-checked against the backend" | Text, links and labels are enabled per page only when the Dart page has the same index and a size within max(2 pt, 1%) of the native one; native sizes stay the geometry of `PartInfo`. A page the OS draws with a different box (for example a CropBox larger than the MediaBox, as in `feat_inherit.pdf` page 3: CoreGraphics draws 500x500, the spec and Dart say 300x50) has text and links switched off instead of misplaced; renderers that clip to the MediaBox (Android) keep them. Link and outline targets beyond the native page count are dropped. |
| P4c: SSIM on API 24 | Decrypt-and-rewrite vs native password path, SSIM >= 0.99, on API 35+ | Measured on API 37 and macOS (CoreGraphics) for every encrypted fixture (min 1.0000, see `docs/perf.md`). API 24 has no native path to compare with, so there the encrypted fixtures are checked to open through the rewrite and render non-blank, and the writer is checked on plain fixtures instead: rewrite vs original on the same device renderer, SSIM 1.0000. API 30 (no extension) was not run. |
| P4c: `canCopyText` | Expose copy permission for P6 | `PdfDocumentHandle.canCopyText` (internal handle type, read from within the package). No fixture forbids copying (the permission bits are part of the encryption key, so a fixture cannot be derived by patching); covered by a fake structure and by equality with `DartPdfDocument.canCopyText`. |

Update this file when a milestone intentionally diverges.
