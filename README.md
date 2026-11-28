A Flutter package to view **PDF, Word, Excel, and PowerPoint** documents on Android and iOS. **One package, no engine registration, no platform setup.**

> [!IMPORTANT]
> **`0.1.0-dev`: a prerelease of the one-package rewrite.** `office_viewer` 0.1 merges the former `office_viewer_engine_pdf`, `office_viewer_engine_dart` and `office_viewer_engine_convert` into this package and replaces the controller/engine API. Read the [migration guide](docs/migration-0.1.md) before upgrading from 0.0.x. Legacy XLS, DOC and PPT open through pure-Dart readers. PDF renders through the operating system's own renderer (no bundled PDFium).

<p align="center">
  <img src="https://raw.githubusercontent.com/juzuli/office_viewer/main/screenshots/word.png" width="180" alt="Word (DOCX) device preview" />
  <img src="https://raw.githubusercontent.com/juzuli/office_viewer/main/screenshots/excel.png" width="180" alt="Excel (XLSX) device preview" />
  <img src="https://raw.githubusercontent.com/juzuli/office_viewer/main/screenshots/powerpoint.png" width="180" alt="PowerPoint (PPTX) device preview" />
  <img src="https://raw.githubusercontent.com/juzuli/office_viewer/main/screenshots/pdf.png" width="180" alt="PDF device preview" />
</p>

<p align="center">
  <sub>Example app on Android: one package, no setup.</sub>
</p>

## Features

- One dependency: PDF and DOCX / XLSX / PPTX are built in and registered on first use
- Fit-width zoom with pinch / double-tap, a zoom ladder (`zoomIn` / `zoomOut` / `fitWidth` / `fitPage` / `actualSize`) and true percentages
- Part switching (pages, sheets, slides) with `next` / `previous` / `goToPart`, queued until the view is ready
- Typed load status (`idle` / `loading` / `passwordNeeded` / `ready` / `failed`), a built-in password prompt and error view with retry
- Loads are cancellable: a newer `load()` cancels the one before it
- Search, selection, links and outline APIs over the engines that provide text (the viewer UI for them follows in 0.1.x)
- Custom engines go before the built-ins with `register()`; host tests use `FakeOfficeEngine`

## Requirements

| | |
|---|---|
| Flutter | `>=3.47.0` |
| Dart | `^3.13.0` |
| Platforms | **Android** and **iOS** only |
| Android `minSdk` | 21 |
| iOS deployment target | **15.0+** |

## Support

| | Android | iOS |
|---|:---:|:---:|
| **PDF** | ✓ | ✓ |
| **Word (DOCX)** | ✓ | ✓ |
| **Excel (XLSX)** | ✓ | ✓ |
| **PowerPoint (PPTX)** | ✓ | ✓ |
| **Excel 97–2003 (XLS)** | ✓ | ✓ |
| **Word 97–2003 (DOC)** | ✓ | ✓ |
| **PowerPoint 97–2003 (PPT)** | ✓ | ✓ |
| **Pan / zoom / fit-width** | ✓ | ✓ |
| **Password-protected PDF** | ✓ | ✓ |
| **Password-protected OOXML** | prompt, then unsupported | prompt, then unsupported |

Password-protected OOXML files report `PasswordRequiredError` (and `EncryptionUnsupportedError` once a password is tried): decryption is planned. PDF passwords work.

### Limitations

- **Mobile only for now.** Web, Windows, macOS, and Linux are not available yet.
- **OpenDocument / plain text** (ODT / ODS / ODP, CSV / TXT) are not supported yet.
- **Older binary formats.** Excel 95 (BIFF5/7), Word 6/95 and PowerPoint 95 are not supported; XLS, DOC and PPT from Office 97–2003 open through pure-Dart readers.
- **Legacy DOC fidelity.** Floating shapes and text boxes, WordArt, embedded OLE objects (shown as a grey placeholder), EMF/WMF pictures (placeholder), multiple columns, even-page headers, text highlight and revision marks are not rendered; encrypted DOC reports `PasswordRequiredError`. Details in [docs/legacy-readers.md](docs/legacy-readers.md).
- **Legacy PPT fidelity.** Pictures stored as EMF, WMF or PICT draw as grey placeholders; WordArt, tables and charts are drawn as plain shapes; text hyperlinks are read but not clickable yet; notes, animations and transitions are skipped. Encrypted PPT files report `PasswordRequiredError` (decryption is planned).
- **Viewing only.** Edit, print, and annotations are out of scope; your app owns the chrome and those workflows.
- **You open the file.** Pass bytes or a local path after your own download / picker; `content://` and security-scoped URLs are not paths, pass bytes. Cloud open is not built in.
- **Large sheets.** Huge workbooks can pressure mid-range phones; sheet extent is clamped and tiles are culled.
- **Fidelity.** Complex floats, SmartArt, animations and advanced effects are out of scope for now.

## Install

```bash
flutter pub add office_viewer:^0.1.0-dev.1
```

That is the whole setup. There is nothing to register and no platform configuration.

```dart
import 'package:office_viewer/office_viewer.dart';
```

## Getting started

Own an `OfficeDocumentController` in a `State`, load a file, show the view, dispose the controller:

```dart
class DocumentViewerPage extends StatefulWidget {
  const DocumentViewerPage({super.key, required this.path});
  final String path; // from file_picker, a cache download, etc.

  @override
  State<DocumentViewerPage> createState() => _DocumentViewerPageState();
}

class _DocumentViewerPageState extends State<DocumentViewerPage> {
  final controller = OfficeDocumentController();

  @override
  void initState() {
    super.initState();
    controller.load(DocumentSource.file(widget.path));
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Loading, errors (with retry) and the password prompt are built in.
    return OfficeDocumentView(controller: controller);
  }
}
```

`load()` never throws: it settles with the controller in `LoadReady`, `LoadPasswordNeeded` or `LoadFailed`. Bytes work the same way (keep the extension in `fileName`, or pass a `mimeType`):

```dart
await controller.load(
  DocumentSource.bytes(bytes, fileName: 'report.docx'),
);
```

The format is detected from the content (a PDF called `a.docx` opens as a PDF), with the name and MIME type as hints.

### Status, passwords and errors

```dart
ValueListenableBuilder<OfficeLoadStatus>(
  valueListenable: controller.statusListenable,
  builder: (context, status, _) => switch (status) {
    LoadIdle() => const Text('Nothing open'),
    LoadLoading(:final progress) => LinearProgressIndicator(value: progress),
    LoadPasswordNeeded(:final previousAttemptFailed) => Text(
        previousAttemptFailed ? 'Wrong password' : 'Password needed'),
    LoadReady() => const Text('Ready'),
    LoadFailed(:final error) => Text(error.message),
  },
);
```

`OfficeDocumentView` already renders every state; override them with `idleBuilder`, `loadingBuilder`, `errorBuilder(context, error, retry)` and `passwordBuilder(context, needed, unlock)`. To drive your own prompt call `controller.unlock(password)`; a wrong password leaves the status at `LoadPasswordNeeded(previousAttemptFailed: true)`. `controller.cancelUnlock()` gives up (the status becomes `LoadFailed`, and `controller.reload()` asks again). Passwords are never stored by the library and `OpenOptions.toString()` redacts them.

Errors are a sealed `OfficeError` hierarchy: `UnsupportedFormatError` (with `EncryptionUnsupportedError`, `FormatMismatchError`), `PasswordRequiredError` (with `IncorrectPasswordError`), `CorruptDocumentError`, `ResourceLimitError`, `EngineUnavailableError` and `UnexpectedEngineError`. All keep `cause` and `stackTrace`.

### Zoom, parts, state

```dart
controller.zoomIn();                       // up the ladder: 25 50 75 100 125 150 200 300 400 500 %
controller.setZoom(const ZoomLevel.percent(150));
controller.fitWidth();                     // or fitPage() / actualSize()

controller.zoomListenable;                 // OfficeZoom: scale, true percent, fit, canZoomIn / canZoomOut
controller.partsListenable;                // List<PartInfo>
controller.currentPartListenable;          // int
controller.nextPart();                     // previousPart() / firstPart() / lastPart() / goToPart(i)

final saved = jsonEncode(controller.viewState.toJson());          // persist where the reader is
await controller.load(source, restore: OfficeViewState.fromJson(jsonDecode(saved)));
```

100% is actual size: one point (1/72 in) is 96/72 logical pixels, like word processors and browsers.

### Search, selection, outline

```dart
await controller.search.start('invoice');   // streams hits; cap 10 000
controller.search.next();                   // reveals the next hit
final outline = await controller.loadOutline();
final text = await controller.loadPartText(0);
await controller.copySelection();
```

These work on documents whose engine provides text (the `OfficeCapability.text` / `outline` / `links` capabilities). The built-in PDF adapter and Office engine do not provide text yet; the viewer UI for highlights, selection and links follows in 0.1.x.

### Options

Scroll modes, zoom bounds and gesture locks are `OfficeViewOptions` on the controller; the paper look is `OfficeDocumentView(partDecoration: ...)`:

```dart
final controller = OfficeDocumentController(
  viewOptions: const OfficeViewOptions(
    pagesScrollMode: OfficeScrollMode.pagedVertical,
    maxZoom: ZoomLevel.percent(400),
  ),
);
controller.lockZoom(); // lockPan(), setInteraction(panEnabled: false)
```

| Name | Description | Default |
|---|---|---|
| `pagesScrollMode` / `slidesScrollMode` / `sheetsScrollMode` | `continuousVertical`, `pagedVertical`, `pagedHorizontal` or `singlePart` | pages continuous, slides paged, sheets one at a time |
| `minZoom` / `maxZoom` | Zoom range as a `ZoomLevel` | `fitPage` / `percent(500)` |
| `initialZoom` | Where a document opens | pages and slides fit the width (at most 150%), sheets 100% |
| `panEnabled`, `zoomEnabled`, `doubleTapZoomEnabled` | Gesture locks | `true` |
| `selectionEnabled`, `linksEnabled`, `keyboardEnabled`, `wheelEnabled`, `scrollbarsEnabled` | Feature toggles | `true` |
| `tileCacheBytes` | Rendered-tile cache budget | 64 MB on phones, 192 MB on desktop |
| `maxPageDevicePxPerPoint` / `maxSheetDevicePxPerPoint` | Sharpest level of detail rendered | `8` / `4` |
| `announcePartChanges` | Announce the page to screen readers | `true` |

See the pub sample in [`example/`](example/) and the full Leafpane host in [`example_app/`](example_app/). Issues: [github.com/juzuli/office_viewer/issues](https://github.com/juzuli/office_viewer/issues).

## Engines

`OfficeEngineRegistry.instance` starts with the built-in engines, in this order: **PDF → Office**.

| Engine | Formats | Notes |
|---|---|---|
| `PdfEngine` | pdf | OS renderers (Android PdfRenderer, Apple CoreGraphics) plus a pure-Dart PDF layer. No bundled PDFium. |
| `OfficeSuiteEngine` | docx/xlsx/pptx/xls/doc/ppt | Pure Dart OOXML plus pure-Dart XLS (BIFF8), DOC (Word 97–2003) and PPT (PowerPoint 97–2003) readers. No native Office binaries. |

Add your own with `OfficeEngineRegistry.instance.register(MyEngine())`: custom engines take precedence over the built-ins. `clear()` empties the registry, `resetToDefaults()` restores the built-ins. For a file picker, use `OfficeEngineRegistry.instance.supportedExtensions`. Writing an engine: `package:office_viewer/engine_support.dart` and [docs/engine-contract.md](docs/engine-contract.md). Host tests: `package:office_viewer/testing.dart` (`FakeOfficeEngine`).

## Concepts

- **Part**: a page, sheet, or slide. Geometry is in *part points* (1/72 in, top-left origin).
- **Tile**: a rectangle of one part rendered at a scale (`TileRequest` → `RenderedTile`).
- **Engine**: `OfficeEngine.open()` returns an `OfficeDocumentHandle` that renders tiles and, optionally, text, links and an outline.
- **Registry**: detects the format from the content, picks the first available engine that supports it, and re-dispatches once on a `FormatMismatchError`.

## Migrating

From 0.0.x: see [docs/migration-0.1.md](docs/migration-0.1.md). In short: remove the three engine packages, delete the registration code, rename a few controller members.

## License

MIT, see [LICENSE](LICENSE). Bundled fonts and dependencies: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md). Contributor setup: [CONTRIBUTING.md](CONTRIBUTING.md).
