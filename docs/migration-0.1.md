# Migrating to office_viewer 0.1

`0.1.0` is one package. The three engine packages are merged into it and the
controller/engine API is reworked. This guide covers hosts (apps that show
documents) and engine authors. `0.1.0-dev.N` releases are prereleases of it.

What stays missing in the prereleases: legacy **DOC / XLS / PPT** (pure-Dart
readers land before 0.1.0; until then they report `UnsupportedFormatError`),
web/desktop, and the new viewport. See [roadmap-0.1.md](roadmap-0.1.md).

## Hosts

### 1. pubspec

```yaml
dependencies:
  office_viewer: ^0.1.0-dev.1      # was: office_viewer + office_viewer_engine_pdf
                                   #      + office_viewer_engine_dart
                                   #      (+ office_viewer_engine_convert)
```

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
| `package:office_viewer_engine_convert/...` | removed (legacy: pure Dart, later) |
| `FakeOfficeEngine` from `office_viewer.dart` | `package:office_viewer/testing.dart` |
| (custom engines) | `package:office_viewer/engine_support.dart` for helpers |

### 4. Old to new API

| 0.0.x | 0.1 |
|---|---|
| `PdfOfficeEngine`, `DartOfficeEngine`, `ConvertOfficeEngine` | built in: `PdfEngine`, `OfficeSuiteEngine` (not exported) |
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
| `OfficeViewOptions` on the controller, `lockZoom()` ... | unchanged in the prerelease (they move to the view with the new viewport) |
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
- Build size: PDFium (via pdfrx) is still bundled in the prerelease; the size
  budget is enforced from 0.1.0 on.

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
| `packages/office_viewer_engine_pdf/lib/src/engine.dart` | `lib/src/engines/pdf/pdfrx_adapter.dart` (`PdfEngine`) |
| `packages/office_viewer_engine_convert` | `tool/oracle/office_oxide/` (dev-only, standalone) |
| engine tests and fixtures | `test/engines/{office,pdf}/`, `test/fixtures/{office,pdf,legacy}/` |
| `assets/fonts` (engine package) | `assets/fonts/`; font asset keys are `packages/office_viewer/assets/fonts/...` |
