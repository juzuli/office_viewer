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
| `dart pub publish --dry-run` from monorepo | Should pass | Root `.pubignore` lists `packages/` so a dry-run from a nested engine package reports “pubspec hidden”. `tool/publish.sh` (and the Release dry-run workflow) move the root `.pubignore` aside for the nested packages. |
| Carlito/Caladea | Bundle both | Bundled; Calibri→Carlito, Cambria→Caladea |
| P0 spikes (a) Android `PdfRenderer` tile render and (b) Apple `CGPDF` tile render | Roadmap §4.2 P0: throwaway native spikes with emulator/device latency numbers | **Deferred to P4** (approved 2026-11-28): no throwaway native code is built in P0; the same measurements are taken against the real OS render backends when they exist. Go/no-go threshold (Android p95 < 60 ms at 2x) stays and is checked in P4. |
| Golden tests run only under `--tags golden` | Roadmap §4.2 P0: macOS-only goldens | Goldens are tagged `golden`, CI runs `flutter test --tags golden` on macOS, and the file self-skips on non-macOS hosts. package:test cannot exclude a tag by default and still include it via `--tags`, so on a macOS dev machine plain `flutter test` also runs them (cheap and tolerant: 0.5% pixel tolerance). |

Update this file when a milestone intentionally diverges.
