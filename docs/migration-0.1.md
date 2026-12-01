# Migrating to office_viewer 0.1

`0.1.0` is one package. **Four packages become one:** `office_viewer`,
`office_viewer_engine_pdf`, `office_viewer_engine_dart` and
`office_viewer_engine_convert` are now just `office_viewer`. The controller,
engine and view APIs are reworked, PDF renders through the operating system
(no bundled PDFium) and legacy DOC / XLS / PPT open through pure-Dart readers.
This guide covers hosts (apps that show documents) and engine authors.

New in 0.1.0 compared with 0.0.x: the custom viewport (pan, pinch zoom anchored
under the fingers, no blank flashes), a worker-isolate Office pipeline,
metric-compatible subset fonts, OS PDF backends plus a pure-Dart PDF layer
(passwords, repair), the XLS / DOC / PPT readers, OpenDocument, CSV and plain
text, password-protected Office files, search, selection, links, outline and
thumbnails, and macOS, Windows and web support (Linux: every format except
PDF). The full list is in the [CHANGELOG](../CHANGELOG.md); see also
[roadmap-0.1.md](roadmap-0.1.md) and [deviations.md](deviations.md).

Short version for most apps: remove three dependencies, delete the engine
registration block, replace `maxZoom: 5.0`-style doubles with `ZoomLevel`s if
you set view options.

## Hosts

### 1. pubspec

```yaml
dependencies:
  office_viewer: ^0.1.0            # was: office_viewer + office_viewer_engine_pdf
                                   #      + office_viewer_engine_dart
                                   #      (+ office_viewer_engine_convert)
```

or `flutter pub add office_viewer` after removing the others. Nothing else to
set up: no native configuration, no asset declarations (the fonts are package
assets), no `Podfile` or Gradle edits.

Delete `office_viewer_engine_pdf`, `office_viewer_engine_dart` and
`office_viewer_engine_convert`. They get a final release pointing here and are
then discontinued; `0.0.x` keeps working with the old core.

### 2. Delete the registration code

```dart
// before
OfficeEngineRegistry.instance
  ..clear()
  ..register(PdfOfficeEngine())
  ..register(ConvertOfficeEngine())
  ..register(DartOfficeEngine());

// after: nothing. The registry starts with PDF and Office engines.
```

Keep `register(...)` only for **your own** engines (they take precedence over
the built-ins). In tests use `OfficeEngineRegistry(engines: [FakeOfficeEngine()])`
or `OfficeEngineRegistry.instance..clear()..register(...)` and
`resetToDefaults()` afterwards.

### 3. Imports

| Before | After |
|---|---|
| `package:office_viewer_engine_pdf/...` | removed (built in) |
| `package:office_viewer_engine_dart/...` | removed (built in) |
| `package:office_viewer_engine_convert/...` | removed (legacy DOC / XLS / PPT are built in, pure Dart) |
| `FakeOfficeEngine` from `office_viewer.dart` | `package:office_viewer/testing.dart` |
| (custom engines) | `package:office_viewer/engine_support.dart` for helpers |

### 4. Old to new API

| 0.0.x | 0.1 |
|---|---|
| `PdfOfficeEngine`, `DartOfficeEngine`, `ConvertOfficeEngine` | built in: `PdfEngine` (OS renderer + pure-Dart layer) and `OfficeSuiteEngine` (OOXML and legacy; neither is exported) |
| `registry.register(a)` then `b` ("first wins") | same order rule, but custom engines are placed **before** the built-ins |
| `OfficeEngineRegistry.instance..clear()` at startup | not needed; `clear()` still empties it, `resetToDefaults()` restores the built-ins |
| file picker extension lists written by hand | `OfficeEngineRegistry.instance.supportedExtensions` |
| `controller.state` + `controller.error` | still there, plus `controller.status` / `statusListenable` (sealed `LoadIdle` / `LoadLoading` / `LoadPasswordNeeded` / `LoadReady` / `LoadFailed`); `OfficeLoadState` gains `passwordNeeded` |
| catch `PasswordRequiredError` after `load()`, ask, `load(password:)` again | `LoadPasswordNeeded` + `controller.unlock(password)`; the view shows a prompt itself. `PasswordRequiredError` no longer ends in `failed` |
| rejected password = `PasswordRequiredError` with "incorrect" in the message | `IncorrectPasswordError` (a `PasswordRequiredError`) and `previousAttemptFailed: true` |
| `controller.load(src)` waits for an open in flight | a newer `load` **cancels** the previous one |
| non-`OfficeError` from an engine became `EngineUnavailableError` | `UnexpectedEngineError` (keeps `cause`, `stackTrace`) |
| `controller.setZoom(double)` (a multiple of fit width) | `controller.setZoom(ZoomLevel.percent(150))`, `ZoomLevel.fitWidth`, `ZoomLevel.fitPage`; `zoomIn()` / `zoomOut()` / `fitWidth()` / `fitPage()` / `actualSize()` |
| `controller.zoom` (a `double`, 1.0 = fit width), `tileZoom`, `previewZoom` | `controller.zoom` is now an `OfficeZoom` (same as `zoomListenable.value`): `scale`, true `percent` (100 = actual size, 96/72 px per point), `fit`, `canZoomIn`, `canZoomOut`. `tileZoom` and the pinch-preview members are `@internal` view plumbing |
| `controller.goToPart(i)` | same; plus `nextPart()` / `previousPart()` / `firstPart()` / `lastPart()`, `hasNext` / `hasPrevious`, `goToTarget`, `reveal` |
| `controller.currentPart`, `controller.parts` (ChangeNotifier only) | also `currentPartListenable`, `partsListenable` |
| `OfficeViewOptions` on the controller, `lockZoom()` ... | still on the controller, with the changes in section 6 |
| `PartInfo(index, kind, size, name)` | adds `label` and `revision` (named, optional) |
| `RenderedTile(rgba, width, height)` | sealed: `PixelTile` (rgba/bgra, premultiplied, `rowBytes`) or `ImageTile` |
| `OfficeDocumentHandle.search(String)` returning `Future<List<SearchHit>>` | `search(SearchQuery)` returns `Stream<SearchHit>`; hosts use `controller.search` |
| `OfficeFormat.fromName(name, head: ...)` | `FormatDetection.detect(head:, fileName:, mimeType:)`; `fromName` is by extension only |
| `DocumentSource.file(path)` with `fileName == path` | `fileName` is the basename; `fileName:` and `mimeType:` are optional |
| `ResourceLimitError('...')` | adds optional `limit`, `actual`, `max` |
| `OpenOptions(password:, maxBytes:)` | adds `cancel` and `onProgress`; `toString` redacts the password |

New and worth adopting: `OfficeDocumentView(loadingBuilder:, errorBuilder:
(ctx, error, retry), passwordBuilder: (ctx, needed, unlock))`;
`OfficeViewState` (`controller.viewState`, `load(restore:)`);
`controller.search`, `loadPartText`, `loadOutline`, selection and
`copySelection` (they work on engines that provide text);
`OfficeViewer.warmUp()`.

### 5. Behaviour changes to know about

- Format detection reads the content: a PDF named `.docx` opens as a PDF, an
  empty file is a `CorruptDocumentError`, and a missing file is
  `CorruptDocumentError('File not found')`.
- `load()` never throws; check the status. `unload()` returns to idle.
- Reloading a password-protected document asks for the password again: the
  library does not keep it.
- `FileSource` on web is an `EngineUnavailableError`; pass bytes.
- PDF renders through the OS (Android `PdfRenderer`, Apple CoreGraphics), not
  PDFium. On Android 11 to 14 without the PDF SDK extension and on Android 10
  and older, password-protected and repaired PDFs are decrypted or rewritten by
  the Dart layer first, then drawn by the OS; the result is the same pages.
- Legacy `.doc`, `.xls` and `.ppt` open directly (no conversion step, no
  temporary files). Excel 95, Word 6/95 and PowerPoint 95 are
  `UnsupportedFormatError`; encrypted legacy files are `PasswordRequiredError`.
- An XLSX workbook over the cell or merge caps now throws
  `ResourceLimitError` instead of silently truncating (see
  [deviations.md](deviations.md)).
- Build size: the added download is well under the 3 MB budget
  ([size.md](size.md)); 0.0.x with the engine packages added about 10 MB.

### 6. View options and the viewport (`OfficeViewOptions`)

The viewport is new in 0.1 (custom pan / zoom / paging instead of nested
scroll views), so a few options changed shape or moved.

| 0.0.x | 0.1 |
|---|---|
| `OfficeViewOptions(minZoom: 1.0, maxZoom: 5.0)`: doubles, multiples of fit width | `ZoomLevel`s: `minZoom: ZoomLevel.fitPage` (default), `maxZoom: ZoomLevel.percent(500)` (default). `ZoomLevel.fitWidth`, `fitPage` and `percent(n)` (100 = actual size). Old `1.0` is `ZoomLevel.fitWidth`, but pages now open at fit width (at most 150%) and the minimum is "whole part visible" |
| `OfficeDocumentController.defaultMinZoom`, `defaultMaxZoom` | removed; read `viewOptions.minZoom` / `maxZoom` |
| `controller.minZoom` / `maxZoom` (doubles) | removed; the clamp is in `viewOptions`, the state in `controller.zoom` (`OfficeZoom`) |
| `OfficeViewOptions(pagePadding: 12)` | removed. Use `OfficeDocumentView(partDecoration: OfficePartDecoration(padding: 12, gap: 12))`. `padding` and `gap` are in **points**, not logical pixels, so spacing scales with zoom. The decoration also owns `pageColor`, `shadow` and `border`; `OfficePartDecoration.none` fills the viewport |
| `OfficeViewOptions(showPartLabels: true)` | removed. Draw your own label with `OfficeDocumentView(partOverlayBuilder: (context, part, scale) => ...)`, which gets each part's on-screen rectangle, or put the part name in your own chrome (`controller.parts`) |
| `OfficeViewerLimits.maxMountedTiles`, `maxPaintPx`, `maxSheetPaintPx`, `computeMountedTileRegions`, `tileGridCount`, `clampedTileLayoutSize` | removed (the tile pipeline culls and budgets itself). Tune memory and sharpness with `OfficeViewOptions.tileCacheBytes` (default 64 MB on phones), `maxPageDevicePxPerPoint` (8) and `maxSheetDevicePxPerPoint` (4) |
| (none) | new: `pagesScrollMode` / `slidesScrollMode` / `sheetsScrollMode` (`OfficeScrollMode`), `initialZoom`, `zoomSteps`, `pointsToLogicalPixels`, `selectionEnabled`, `linksEnabled`, `keyboardEnabled`, `wheelEnabled`, `scrollbarsEnabled`, `announcePartChanges` |
| `panEnabled`, `zoomEnabled`, `doubleTapZoomEnabled`, `copyWith`, `lockPan()`, `lockZoom()`, `setInteraction()` | unchanged |

`OfficeViewerLimits.maxPartProbe`, `maxSheetExtentPoints` and
`defaultMaxBytes`, `clipTileRegionToPart` and `clampSheetExtent` are still
there.

## Engine authors

An engine is now a subclass, not an interface implementation:

```dart
class MyEngine extends OfficeEngine {
  @override String get id => 'my';
  @override Set<OfficeFormat> get formats => {OfficeFormat.csv};
  @override
  Future<OfficeDocumentHandle> open(DocumentSource source,
      {OpenOptions options = const OpenOptions()}) async {
    final bytes = await readSourceBytes(source, options: options);   // no dart:io
    final doc = await runOffUiIsolate(() => parse(bytes), cancel: options.cancel);
    return MyHandle(doc);
  }
}

class MyHandle extends OfficeDocumentHandle {
  @override OfficeFormat get format => OfficeFormat.csv;
  @override Set<OfficeCapability> get capabilities => {OfficeCapability.text, OfficeCapability.cancellation};
  @override List<PartInfo> get parts => ...;
  @override
  Future<RenderedTile> renderTile(TileRequest r, {CancellationToken? cancel}) async =>
      PixelTile(pixels: ..., width: w, height: h);
  @override Future<PartText?> loadText(int part, {CancellationToken? cancel}) async => ...;
  @override bool get isClosed => _closed;
  @override Future<void> close() async { ... }
}
```

| 0.0.x | 0.1 |
|---|---|
| `implements OfficeEngine` with `supports(f)` | `extends OfficeEngine`; declare `formats`; `supports`, `isAvailable`, `warmUp` have defaults |
| `implements OfficeDocumentHandle` | `extends OfficeDocumentHandle`; implement `format`, `parts`, `renderTile`, `isClosed`, `close`; everything else has defaults |
| `renderTile(request)` returning `RenderedTile(rgba:)` | `renderTile(request, {cancel})` returning `PixelTile` / `ImageTile` the caller disposes |
| `search(String)` | override nothing: the default `defaultSearch` runs `TextMatcher` over `loadText`; add `OfficeCapability.text` |
| `File(path).readAsBytes()` / `switch (source)` | `readSourceBytes` / `readSourceHead` from `engine_support.dart` |
| manual `maxBytes` checks | done by `readSourceBytes` (`ResourceLimitError` with `limit`/`actual`/`max`) |
| `throw PasswordRequiredError('incorrect')` | `throw const IncorrectPasswordError()` |
| wrong content for the format | `throw FormatMismatchError('...', actual: OfficeFormat.pdf)`; the registry re-dispatches once |
| unexpected exceptions wrapped by hand | let them propagate: the registry wraps them in `UnexpectedEngineError` |
| `LruByteCache` | `ByteBudgetLru` (with `onEvict`) |

The full contract is [engine-contract.md](engine-contract.md).

## Moved files (contributors)

| From | To |
|---|---|
| `packages/office_viewer_engine_dart/lib/src/**` | `lib/src/engines/office/` (`ooxml/{opc,docx,xlsx,pptx,drawing,theme,xml}`, `model/`, `paint/`, `fonts/`, `limits.dart`) |
| `.../engine/dart_office_engine.dart`, `dart_document_handle.dart` | `.../office_engine.dart`, `office_handle.dart` (`OfficeSuiteEngine`, `OfficeSuiteHandle`) |
| `packages/office_viewer_engine_pdf/lib/src/engine.dart` | replaced: `lib/src/engines/pdf/` (`pdf_engine.dart`, OS `backend/`, pure-Dart `dartpdf/`); pdfrx / PDFium are gone |
| `packages/office_viewer_engine_convert` | replaced by the pure-Dart readers in `lib/src/engines/office/legacy/`; Office Oxide survives only as the dev-only oracle `tool/oracle/office_oxide/` (not shipped) |
| engine tests and fixtures | `test/engines/{office,pdf}/`, `test/fixtures/{office,pdf,legacy}/` |
| `assets/fonts` (engine package) | `assets/fonts/`; font asset keys are `packages/office_viewer/assets/fonts/...` |
