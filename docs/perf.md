# Performance budgets (Office engine, `lib/src/engines/office/`)

Targets from the OOXML engine plan (mid-range Android / older iPhone). Cache
budgets below are the declared `ResourceLimits` defaults; enforcement is
planned work (see `docs/roadmap-0.1.md`).

| Metric | Budget |
|--------|--------|
| Peak RSS growth for ~5 MB DOCX/PPTX or ~100k-cell XLSX | < 150 MB |
| Image cache default | 64 MB (budget declared, **not wired**: the image map in `TileRenderer` is unbounded) |
| Display-list cache default | 32 MB (budget declared, **not wired**: `DisplayListCache` is not used by the engine yet) |
| First tile of page/slide 1 for typical (<1 MB) docs | < 1.5 s |
| Steady-state tile paint (cached part) | < 50 ms |

## Measurement

Run device benches from `tool/bench/` (open
time, first-tile time, steady-state tile time, peak RSS). Record results here
as numbers land.

## Guards

`ResourceLimits` in the Dart engine enforce zip-bomb, XML depth/element, shape,
and cell caps. Exceeding a limit throws `ResourceLimitError` (or
`CorruptDocumentError` when the input is malformed).

## PDF tile latency (native render backends, P4a)

Measured by `example_app/integration_test/pdf_backend_test.dart` ("tile
latency"): 60 sequential 512 x 512 px tiles at 1x, 2x and 3x (region
`512 / scale` points) over `sample.pdf`, `chrome_tables.pdf` and
`chrome_images.pdf`, after 3 warm-up tiles. *render* is the wall time of
`handle.renderTile` (Dart request, native render, `Uint8List` back over the
Pigeon channel); *upload* is `PixelTile.toImage()` (`ImageDescriptor.raw`, no
Dart pixel loop). Run on 2026-11-28 on an M-series Mac with an emulator on the
same host, so numbers are **noisy** (the API 37 emulator in particular swung 3x
between runs while Gradle ran alongside). Emulators are not mid-range phones:
treat these as a smoke check, and confirm the P0 threshold on a device with
`flutter test integration_test/pdf_backend_test.dart --dart-define=PERF_STRICT=true`.

| Device | Backend | Scale | render p50 | render p95 | upload p50 |
|---|---|---|---|---|---|
| macOS (host) | `macos-cgpdf` | 1x | 1.3 ms | 6.7 ms | 0.4 ms |
| | | 2x | 1.1 ms | 5.7 ms | 0.4 ms |
| | | 3x | 1.1 ms | 4.4 ms | 0.4 ms |
| Android 7.0, API 24 emulator | `android-pdfrenderer` | 1x | 14.9 ms | 25.8 ms | 2.9 ms |
| | | 2x | 15.0 ms | 24.3 ms | 1.9 ms |
| | | 3x | 14.9 ms | 23.4 ms | 1.8 ms |
| Android 14, API 34 emulator (ext. S = 7) | `android-pdfrenderer` | 1x | 7.8 ms | 13.9 ms | 2.0 ms |
| | | 2x | 5.6 ms | 11.8 ms | 2.3 ms |
| | | 3x | 4.8 ms | 8.8 ms | 1.7 ms |
| Android 16, API 37 emulator, best of 3 | `android-pdfrenderer-v` | 1x | 28.6 ms | 165 ms | 7.7 ms |
| | | 2x | 6.8 ms | 16.0 ms | 2.2 ms |
| | | 3x | 7.1 ms | 21.5 ms | 1.9 ms |

Other runs on the same emulators: API 24 2x p95 24-53 ms, API 34 2x p95 12-29
ms, API 37 2x p95 16-198 ms. P0 threshold (Android p95 < 60 ms at 2x on a
mid-range device): met on API 24 and 34 in every run; API 37's p95 exceeded it
in the noisy runs, which came with `upload` p95 spikes of 40-120 ms, i.e. host
contention rather than `PdfRenderer` (its p50 stayed near 7 ms in the quiet
run). **Not yet measured on a physical mid-range phone.**

`PdfRenderer` serialises all PDFium work process-wide, so the two renderers per
document overlap only the bitmap copy and channel work, not the rasterising.

macOS and iOS share the Swift backend; iOS was not built or run (see the P4a
report: Xcode here lacks the iOS 18.2 platform).
