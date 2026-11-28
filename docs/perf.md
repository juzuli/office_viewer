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
