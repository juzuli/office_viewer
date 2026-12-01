## 0.1.0

The one-package rewrite ([roadmap](docs/roadmap-0.1.md)). **Breaking.** Migration guide: [docs/migration-0.1.md](docs/migration-0.1.md).

* **One package, zero setup.** `office_viewer_engine_pdf`, `office_viewer_engine_dart` and `office_viewer_engine_convert` are merged into `office_viewer`, a Flutter plugin with small Kotlin / Swift / C++ glue and no third-party native code. `flutter pub add office_viewer` is the whole install: no engine registration, no asset or platform configuration. `OfficeEngineRegistry.instance` starts with the PDF and Office engines; `register()` puts your own engines before them; `clear()`, `resetToDefaults()`, `unregister()`, `supportedExtensions` / `supportedMimeTypes`, `detect()`, `open()` (re-dispatches once on `FormatMismatchError`), `warmUp()`.
* **Platforms.** Android, iOS, macOS, Windows and the web. Linux opens every format except PDF, which reports `EngineUnavailableError` because Linux has no system PDF renderer. On the web `DocumentSource.file` reports that file paths are unavailable (pass bytes) and parsing runs on the page with yields.
* **PDF through the operating system.** Pages are drawn by Android `PdfRenderer`, Apple CoreGraphics, `Windows.Data.Pdf` and, on the web, pdf.js (loaded on the first PDF and bundled only in web builds). A pure-Dart PDF layer (parser, xref and object streams, repair, RC4 / AES security handlers, page tree, labels, outline, links, named destinations, text) runs in a worker isolate and answers passwords. PDFium and pdfrx are gone.
* **Legacy Office formats.** Pure-Dart readers for Excel 97-2003 (`.xls`), Word 97-2003 (`.doc`) and PowerPoint 97-2003 (`.ppt`) share the OOXML IR, painter and limits. Excel 95, Word 6/95 and PowerPoint 95 report `UnsupportedFormatError`. No native Office library is involved; Office Oxide survives only as a dev-only parity oracle under `tool/oracle/` that is not shipped.
* **OpenDocument, CSV and text.** `.odt`, `.ods` and `.odp` open through pure-Dart readers that feed the DOCX / XLSX / PPTX pipelines. CSV / TSV (encoding and delimiter detection, RFC 4180) show as a sheet; a file over `maxSheetCells` is cut with a "(truncated)" sheet name and a notice row. Plain text (`.txt`, `.text`, `.log`) shows as monospace pages; binary data is refused.
* **Encrypted files open.** PDF (RC4 40/128, AES-128, AES-256), DOCX / XLSX / PPTX (Standard and Agile encryption) and XLS / DOC / PPT (RC4 and RC4 CryptoAPI), with a built-in password prompt. A wrong password is `IncorrectPasswordError`; Excel's `VelvetSweatshop` password is tried silently; IRM, extensible encryption and encrypted OpenDocument files are `EncryptionUnsupportedError`. Key derivation runs in the worker isolate, which is killed when the open is cancelled.
* **Office pipeline.** Layout and painting run in a worker isolate and produce tiles off the UI thread; documents paginate progressively. Bundled fonts are Latin / Latin-Ext / Greek / Cyrillic subsets, unhinted and renamed ("OV Sans", "OV Serif", "OV Mono", "OV Humanist Metric", "OV Caladea Metric"), 1.1 MB compressed instead of 3.7 MB. An XLSX over the cell or merge caps throws `ResourceLimitError` instead of truncating. Office handles expose reader `warnings` ([docs/formats-p8.md](docs/formats-p8.md)).
* **Document fidelity.** DOCX: tab stops with leaders, multi-column sections, per-section page geometry and continuous / even / odd breaks, first-page and even-page headers and footers, footnotes at the foot of the page and endnotes, floating pictures and text boxes (position, top-and-bottom and square wrap, behind text), table cell borders, vertical alignment, margins, nested tables, vertical merges, rows that split across pages and repeated header rows, right-to-left paragraphs, highlight, character spacing, small caps, super/subscript and double strike. DOC and ODT use the same layout for what their readers read (DOC: columns, first-page and even-page headers, footnotes, highlight; ODT: columns, headers and footers, footnotes and endnotes); floating shapes and text boxes in DOC are not shown yet. A fidelity scoreboard (`tool/fidelity`, [docs/fidelity.md](docs/fidelity.md)) guards the output.
* **Spreadsheet, chart and slide fidelity.** Frozen panes stay pinned while you scroll, optional row and column headers (`OfficeViewOptions.sheetHeaders`), conditional formatting (cell rules, expressions, colour scales, data bars, icon sets), cell rotation, indent, shrink-to-fit, wrapped rows, borders and patterns, and pictures and text shapes in sheets (XLS pictures too). Charts: bar and column (clustered, stacked, percent), line, area, pie, doughnut, scatter and combo charts with axis formats. PPTX: preset and custom shapes, fills, `p:style`, text body insets and autofit, tables and master decorations; PPT: tables, gradients, cropping and dashes; ODP and ODS: gradients, hatches, custom paths, rotation and border styles.
* **EMF and WMF pictures render.** Windows metafiles (and gzip-compressed `.emz` / `.wmz`) in DOCX, XLSX, PPTX, ODF, DOC, XLS and PPT are played back in pure Dart on every platform (window / viewport / world transforms, map modes, pens, hatched and pattern brushes, paths, clipping, text, bitmaps with raster operations, gradients) and re-render sharper when you zoom. EMF+-only pictures, PICT and TIFF stay grey placeholders. Limits `maxMetafileRecords`, `maxMetafileObjects`, `maxMetafileSaveDepth` and `maxMetafilePolyPoints` (a picture over one is a placeholder). Details in [docs/metafiles.md](docs/metafiles.md).
* **New viewport.** `OfficeDocumentView` is a custom viewport: pinch zoom anchored under the fingers, double-tap zoom, fling, scroll modes per part kind (`OfficeScrollMode`), keyboard and wheel support, scrollbars, semantics, no blank flashes while tiles render, bounded tile memory. Slides and parts shorter than the screen start at the top. A drag that starts along one axis stays on it, and an axis with nothing to scroll never moves (`OfficeViewOptions.directionalPanLock`, on by default). `OfficeViewOptions` takes `ZoomLevel` bounds (`minZoom` / `maxZoom`); `pagePadding` and `showPartLabels` are replaced by `OfficePartDecoration` and `partOverlayBuilder`; `defaultMinZoom` / `defaultMaxZoom`, `OfficeViewerLimits.maxMountedTiles` and `maxPaintPx` are removed.
* **New core API.** `OfficeEngine` / `OfficeDocumentHandle` are extendable base classes with capabilities, cancellation (`CancellationSource` / `CancellationToken`), progressive parts, text / search / link / outline models and `PixelTile` / `ImageTile`; contract in [docs/engine-contract.md](docs/engine-contract.md). `package:office_viewer/engine_support.dart` offers helpers for custom engines; `package:office_viewer/testing.dart` has a configurable `FakeOfficeEngine`.
* **Controller.** Sealed load status (`LoadIdle` / `LoadLoading` / `LoadPasswordNeeded` / `LoadReady` / `LoadFailed`) with `statusListenable`; `unlock(password)`; `reload()`, `unload()`, `viewState` / `restore`; a newer `load` cancels the previous one; `zoomListenable` (`ZoomLevel.fitWidth` / `fitPage` / `percent`, `zoomIn` / `zoomOut` / `actualSize`); `partsListenable`, `currentPartListenable`, part navigation; `OfficeSearchController`, selection types, `loadPartText`, `loadOutline`. The built-in password prompt, loading and error states can each be replaced with a builder.
* **Text, search, selection, links, outline.** Every built-in format provides them: PDF through its Dart layer; pages and slides from the paragraphs the painter lays out; sheets from every cell of the sheet index. Search normalises case (locale independent), NBSP, soft hyphens, ligatures and whitespace across lines, highlights hits (the current one stronger) and follows a DOCX that is still paginating. The viewer has its own selection model (mouse drag / double / triple click, touch long-press with Material or Cupertino handles, the adaptive toolbar, Ctrl/Cmd+C and +A, selection across parts) and honours a PDF's no-copy permission (`controller.canCopy`). Links (DOCX hyperlinks and bookmarks, PPTX / PPT run and shape links and slide jumps, XLSX / XLS hyperlinks, PDF links) are tappable with a hover cursor; external ones reach `onExternalLink` only for `http`, `https`, `mailto` and `tel`. Outlines: PDF tree, DOCX / DOC headings (`outlineLvl` or the built-in "heading N" style name), slide titles, sheet names. Optional widgets `OfficeSearchBar`, `OfficeOutlineView`, `OfficeThumbnail` and `OfficeThumbnailStrip`; semantics get per-paragraph nodes, zoom actions and 400 ms debounced announcements.
* **Observe and replay the view.** `controller.viewStateListenable` reports part, zoom and position (part points) on every frame of a scroll, pinch, fling or animation, `viewChangeSource` says whether the user, an API call, `applyViewState` or layout moved it, and `applyViewState(state, duration:)` shows a state on an open document (or where it opens). With `search.goToHit(index)` and JSON helpers on `DocumentTextSelection`, `DocumentTextPosition` and `SearchQuery`, one device's view can be mirrored on another without echo.
* **Errors.** Adds `IncorrectPasswordError`, `FormatMismatchError`, `EncryptionUnsupportedError`, `UnexpectedEngineError`; every error keeps `cause` / `stackTrace`.
* **Material apps.** The built-in widgets use `package:flutter/material.dart`, which Flutter 3.50 deprecates in favour of the separate `material_ui` package. Widgets built on `material_ui` do not work in apps that still use the old import, so the package keeps it; apps that have moved to `material_ui` add its `MaterialUiCompatibilityBridge` (README, "Material apps").
* **Dependencies.** `xml` (6 or 7), `crypto`, `pointycastle` and `meta`.
* **Size.** The added Android arm64 download is 2.99 MB (budget 3 MB) and iOS adds 3.16 MB (budget 4 MB), against about 10.8 MB for the old four-package stack. The package inflates ZIP and gzip data itself instead of depending on `archive`. See [docs/size.md](docs/size.md).
* **Limitations.** Viewing only (no editing, printing or annotations). Windows and Linux are built by CI but have not yet been run on hardware. On the web very large files can cause visible jank while they parse. See the README's Limitations for per-format details.
* **Examples** depend only on `office_viewer`; `example_app` opens every bundled sample (PDF, password PDF, DOCX, XLSX, PPTX, DOC, XLS, PPT, ODT, CSV and TXT) and shows search, outline, thumbnails and selection.

## 0.0.11

* Pub `example/`: PDF + Dart OOXML samples, optional `ConvertOfficeEngine` for legacy DOC (toggle `kRegisterConvertEngine`).
* Docs: align example README with published engines.

## 0.0.10

* Optional legacy DOC / XLS / PPT via [`office_viewer_engine_convert`](https://pub.dev/packages/office_viewer_engine_convert) (Office Oxide FFI → temp OOXML → Dart engine; view-only).
* Docs: register **PDF → Convert (optional) → Dart**; support matrix and install snippets updated.

## 0.0.9

* Shorten `pubspec.yaml` description to satisfy pub.dev length limits (60–180 chars).

## 0.0.8

* Remove LibreOfficeKit (`office_viewer_engine_lok`); Office uses `office_viewer_engine_dart` only.
* **Breaking:** drop LOK-only `PartInfo.contentOrigin` / `PartInfo.lokPartIndex` and `OfficeViewerLimits.lokLoadOptions`.
* **Breaking:** legacy binary Office (`.doc` / `.xls` / `.ppt`) and OpenDocument are no longer opened — use OOXML (`.docx` / `.xlsx` / `.pptx`) or PDF.
* Example host registers `PdfOfficeEngine` then `DartOfficeEngine` (no `OFFICE_VIEWER_USE_LOK` toggle).
* Export `OfficeViewerLimits` from the package barrel for host tile/memory caps.
* Pair with [`office_viewer_engine_dart`](https://pub.dev/packages/office_viewer_engine_dart) `0.1.0` for DOCX / XLSX / PPTX on pub.dev.

### Migrating from 0.0.7

1. Remove any dependency on `office_viewer_engine_lok` and stop registering `LokOfficeEngine`.
2. Register PDF first, then Dart: `..register(PdfOfficeEngine())..register(DartOfficeEngine())`.
3. Delete uses of `PartInfo.contentOrigin`, `PartInfo.lokPartIndex`, and `OfficeViewerLimits.lokLoadOptions` (tile requests use part-local coordinates only).
4. Narrow pickers / allowed extensions to formats the Dart + PDF engines support.

## 0.0.7

* Fix `OfficeDocumentController` constructor: restore public `viewOptions:` named parameter (`this._viewOptions` is illegal / `private_optional_parameter`).

## 0.0.6

* Add a minimal publishable PDF `example/` for pub points; move the private LOK host to `example_app/`.
* Attempted initializing-formal cleanup (reverted in 0.0.7).

## 0.0.5

* README: PDF-first expectations, support matrices, size/memory limits, file-open + password sample, license notes; LOK setup moved to CONTRIBUTING.md.
* Raise Flutter (`>=3.47.0`) and Dart (`>=3.12.0`) floors to match `office_viewer_engine_pdf` / pdfrx ^2.5.
* Declare `platforms: android` and `ios` for pub.dev.

## 0.0.4

* README: one-row device-width screenshot previews and a Supported / Not supported matrix.

## 0.0.3

* Use absolute GitHub raw image URLs in the README so screenshots render on pub.dev.

## 0.0.2

* User-friendly README with device screenshots for Word, Excel, PowerPoint, and PDF.
* Publish screenshots to the pub.dev package gallery.

## 0.0.1

* Initial release: tile-based Office document viewer API, controller, and registry.
