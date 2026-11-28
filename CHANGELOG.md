## 0.1.0-dev.1

First prerelease of the one-package rewrite ([roadmap](docs/roadmap-0.1.md), phase P2a). **Breaking.** Migration: [docs/migration-0.1.md](docs/migration-0.1.md).

* **One package.** `office_viewer_engine_pdf`, `office_viewer_engine_dart` and `office_viewer_engine_convert` are merged in. `office_viewer` is now a Flutter plugin (Android / iOS glue stubs, no native third-party code of its own). No engine registration: `OfficeEngineRegistry.instance` starts with the PDF and Office engines; `register()` puts your engines before them; `clear()`, `resetToDefaults()`, `unregister()`, `supportedExtensions` / `supportedMimeTypes` / `isSupported*`, `detect()`, `open()` (re-dispatches once on `FormatMismatchError`), `warmUp()`.
* **New core API.** `OfficeEngine` / `OfficeDocumentHandle` are extendable base classes with capabilities, cancellation (`CancellationSource` / `CancellationToken`), progressive parts, text / search / link / outline models, `ImageTile` / `PixelTile`, and a documented contract ([docs/engine-contract.md](docs/engine-contract.md)). `package:office_viewer/engine_support.dart` offers `readSourceBytes`, `readSourceHead`, `runOffUiIsolate`, `ByteBudgetLru`, `TextMatcher`, `defaultSearch`, `clipTileRegionToPart`; `package:office_viewer/testing.dart` has a configurable `FakeOfficeEngine`.
* **Errors.** Adds `IncorrectPasswordError`, `FormatMismatchError`, `EncryptionUnsupportedError`, `UnexpectedEngineError`; every error keeps `cause` / `stackTrace`; `ResourceLimitError` carries `limit` / `actual` / `max`.
* **Sources and formats.** `DocumentSource` takes `fileName` (a basename) and `mimeType`; `OfficeFormat` has `extensions` / `mimeTypes`; the format is detected from the content (`%PDF` in the first KB, zip/ODF/OOXML, CFB) before the name; empty and missing files give typed errors. `OpenOptions` adds `cancel` and `onProgress` and redacts the password in `toString`.
* **Controller.** Sealed load status (`LoadIdle` / `LoadLoading` / `LoadPasswordNeeded` / `LoadReady` / `LoadFailed`) with `statusListenable`; `unlock(password)` with attempts; `reload()`, `unload()`, `viewState` / `restore`; a newer `load` **cancels** the previous one; `partsListenable`, `currentPartListenable`, `zoomListenable` (`ZoomLevel.fitWidth` / `fitPage` / `percent`, `zoomIn` / `zoomOut` / `fitWidth` / `fitPage` / `actualSize`); navigation helpers (`nextPart`, `goToTarget`, `reveal`, queued until a view attaches); `OfficeSearchController`; selection types, `copySelection`, `loadPartText`, `loadOutline`.
* **View.** `OfficeDocumentView` renders `PixelTile` (rgba/bgra, no per-pixel loops) and `ImageTile`, cancels tile renders it no longer needs, and gains `idleBuilder`, `loadingBuilder`, `errorBuilder(ctx, error, retry)` and `passwordBuilder(ctx, needed, unlock)` with a default inline password prompt. The layout itself is unchanged (the new viewport is a later phase).
* **Examples** depend only on `office_viewer`.
* **Not in this prerelease:** legacy DOC / XLS / PPT (they report `UnsupportedFormatError` until the pure-Dart readers land), web / desktop, text / search / link UI, the new viewport. PDF still renders through a temporary pdfrx adapter.
* **Dev tooling:** `tool/oracle/office_oxide` is a dev-only, standalone Office Oxide wrapper for legacy-reader parity tests; it is not part of the package.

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
