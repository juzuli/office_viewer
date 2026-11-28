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

## PDF Dart layer: open and text (P4c)

Measured by `example_app/integration_test/pdf_dartpdf_test.dart` ("timing",
`PDFDART timing` lines), median of 5 opens from bytes after a warm-up, **debug
(JIT) builds**, so the Dart numbers are pessimistic. *Native only* is the engine
with `PdfStructureProvider.none`; *with Dart* is the default engine: the parse
runs in its own isolate while the backend opens, and `open` returns when both
are done. *First text* is the first `loadText(0)` after the open (a message to
the worker isolate and back, including the parse of the page and the copy of
its `PartText`); *mid page* is `loadText(pages / 2)`.

| Platform | File (pages) | Open, native only | Open, with Dart | First text | Mid-page text |
|---|---|---:|---:|---:|---:|
| macOS (host) | `sample.pdf` (4) | 0.5 ms | 1.1 ms | 0.8 ms | 2.3 ms |
| | `chrome_multipage.pdf` (24) | 0.4 ms | 0.9 ms | 2.5 ms | 1.2 ms |
| | `chrome_long_60p.pdf` (60) | 0.7 ms | 1.5 ms | 1.4 ms | 1.3 ms |
| | `enc_aesv3_r6_objstm.pdf` (1, AES-256 R6) | 1.8 ms | 13.5 ms | 0.4 ms | 0.1 ms |
| Android 7.0, API 24 emulator | `sample.pdf` | 24.5 ms | 25.3 ms | 1.1 ms | 3.1 ms |
| | `chrome_multipage.pdf` | 21.5 ms | 21.7 ms | 3.8 ms | 2.1 ms |
| | `chrome_long_60p.pdf` | 25.5 ms | 26.2 ms | 2.4 ms | 1.4 ms |
| | `enc_aesv3_r6_objstm.pdf` (decrypt-rewrite) | not possible | 51.0 ms | 0.9 ms | 0.6 ms |
| Android 16, API 37 emulator | `sample.pdf` | 27.1 ms | 25.2 ms | 3.6 ms | 6.5 ms |
| | `chrome_multipage.pdf` | 12.5 ms | 18.4 ms | 5.4 ms | 4.9 ms |
| | `chrome_long_60p.pdf` | 21.7 ms | 42.0 ms | 13.0 ms | 7.5 ms |
| | `enc_aesv3_r6_objstm.pdf` (native password) | 18.2 ms | 123.6 ms | 8.4 ms | 4.4 ms |

For unencrypted files the native open starts at once (the worker's early
`/Encrypt` probe says "plain"), so the Dart parse costs little or nothing on
top of it on the emulators. The extra open time for the AES-256 file is the
password verifier (the R6 hardened hash, which runs before the native open by
design); on API 24 the number includes the whole decrypt-and-rewrite. Per-page
text takes 1 to 13 ms including the isolate round trip. **Not yet measured on a
physical phone or in a release build.**

Decrypt-and-rewrite fidelity (SSIM, native renderer on both sides, first two
pages at up to 2x): every encrypted fixture rewritten by the Dart layer renders
at SSIM 1.00000 against the same file opened with its password natively on
macOS (22 page comparisons) and on the API 37 emulator (21; the native open
refuses `enc_aesv2_identity_stm.pdf`, which only the rewrite opens), and every
plain fixture rewritten renders at 1.00000 against its original on API 24, API
37 and macOS (12 files, up to 3 pages). Target was 0.99.
