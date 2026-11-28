# Performance budgets (Office engine, `lib/src/engines/office/`)

Targets from the OOXML engine plan (mid-range Android / older iPhone), checked
by `test/engines/office/p3_perf_timeline_test.dart` (host) and to be re-measured
on devices.

| Metric | Budget | Status (P3) |
|--------|--------|-------------|
| UI-isolate task while opening a ~5 MB DOCX/PPTX/XLSX, outside font registration | <= 16 ms | enforced by the timeline test (scheduled slices <= 8 ms on the host) |
| First tile of part 1 for typical (<1 MB) docs | < 1.5 s | host: 1 to 40 ms |
| Steady-state tile paint (prepared part) | < 50 ms | host: 0.3 to 6 ms |
| Peak RSS growth for ~5 MB DOCX/PPTX or ~100k-cell XLSX | < 150 MB | to measure on device (not measurable in `flutter test`) |
| Image cache (`ResourceLimits.imageCacheBytes`) | 64 MB | **wired**: per-handle `ImageStore` LRU, decoded at target size |
| Prepared-part cache (`displayListCacheBytes`) | 32 MB | **wired**: `PreparedPartCache` LRU by estimated native cost |

## How the pipeline stays off the frame

- **Worker (`runOffUiIsolate`)**: read the file, sniff, parse the zip's central
  directory once (`ZipIndex`), guarded XML scan, parse to the IR, and build the
  sendable `SlideContent` / `XlsxSheetIndex` / `DocxDocument`. Only sendable data
  comes back (the zip index is shared, so the UI isolate can read images lazily).
- **UI isolate**: DOCX pagination in 4 ms slices (`SchedulerBinding.scheduleTask`,
  then a yield to the event loop), tile *prepare* (paths, paragraphs) with
  yields every 4 ms, one scheduled *record* task per tile, `Picture.toImage` on
  the raster thread. `maxConcurrentRenders = 2`.
- Fonts load per document, only for the families the worker reports; the default
  family starts loading in parallel with the worker.

## Measurements

Host numbers, **not device numbers**: Apple M1, macOS 27, Flutter 3.47.3 in
`flutter test` (debug engine, software-free but not a release build), run on
2026-11-28. Synthetic ~4 to 5 MB documents (4 MB of incompressible media in each
file so the size is real; 2,400 paragraphs / 80 slides of 12 shapes / 100,000
cells). Fonts are registered before the clock starts and one tile is rendered as
a process warm-up (engine start-up, shaders). "Open" is `OfficeSuiteEngine.open`
returning (for DOCX that includes the first completed page); "first tile" is a
full-page/slide tile; "steady" is the median of 6 repeat tiles.

| Document | Open | First tile | Steady tile | Whole-document pagination | Longest scheduled UI slice | Longest event-loop gap |
|---|---:|---:|---:|---:|---:|---:|
| DOCX 4.4 MB (2,400 paragraphs, about 120 pages) | 66 to 93 ms | 9 to 10 ms | 1.7 to 3.1 ms | 474 to 507 ms in 102 to 122 slices | 5.4 ms | 7.4 ms |
| PPTX 4.0 MB (80 slides) | 41 to 51 ms | 4 to 7 ms | 0.6 to 1.1 ms | not applicable | 1.1 ms | 5.4 ms |
| XLSX 4.7 MB (100,000 cells) | 561 to 877 ms | 16 to 39 ms | 3.3 to 6.2 ms | not applicable | 3.9 ms | 7.9 to 16.9 ms |
| `sample_deck.pptx` (repo corpus) | 9 to 16 ms | 1 to 2 ms | 0.4 to 0.6 ms | | 0.1 ms | 3 ms |
| `large_sheet.xlsx` (repo corpus) | 9 to 15 ms | 13 to 25 ms | 2.2 to 3.7 ms | | 1.0 ms | 9 to 17 ms |
| `sample.docx` (repo corpus) | 45 to 71 ms | 5 to 14 ms | 0.8 to 1.7 ms | about 40 ms | 5.0 to 8.0 ms | 5 to 9 ms |

The "event-loop gap" is the longest delay of a 1 ms timer while the document
opened and rendered, a proxy for a blocked UI isolate. The XLSX gap during open
is the cost of receiving the 100,000-cell index from the worker; it stays under
the frame budget on this host but is the item to watch on a slow phone.

Not yet measured: RSS growth, any release-mode numbers, and anything on a
device. Run the same scenarios on a mid-range Android and an older iPhone and add
rows here.

## Guards

`ResourceLimits` are enforced (see `test/engines/office/p3_limits_test.dart`,
one breach test per field). A breach throws `ResourceLimitError(limit:, actual:,
max:)`; the two cache budgets (`imageCacheBytes`, `displayListCacheBytes`)
bound memory by evicting instead of failing the document.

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
