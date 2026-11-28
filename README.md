A Flutter package to view **PDF, Word, Excel and PowerPoint** documents (including the legacy `.doc`, `.xls` and `.ppt` formats) on Android and iOS. **One package, no engine registration, no platform setup, under 3 MB added to your download.**

```bash
flutter pub add office_viewer
```

> [!NOTE]
> **Upgrading from 0.0.x?** `0.1` merges `office_viewer_engine_pdf`, `office_viewer_engine_dart` and `office_viewer_engine_convert` into this package and reworks the controller, engine and view options. Read the [migration guide](docs/migration-0.1.md); for most apps it means deleting three dependencies and the engine registration block.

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

- One dependency, zero setup: PDF, DOCX / XLSX / PPTX and the legacy DOC / XLS / PPT are built in and registered on first use
- Light: about 2.7 MB added to an Android arm64 download (PDF is drawn by the operating system, legacy formats are pure Dart, fonts are subset); see [Size](#size)
- A custom viewport: pan, pinch zoom anchored under the fingers, double-tap, fling, scrollbars, tiles rendered off the UI thread with bounded memory
- Fit-width zoom with pinch / double-tap, a zoom ladder (`zoomIn` / `zoomOut` / `fitWidth` / `fitPage` / `actualSize`) and true percentages
- Part switching (pages, sheets, slides) with `next` / `previous` / `goToPart`, queued until the view is ready
- Typed load status (`idle` / `loading` / `passwordNeeded` / `ready` / `failed`), a built-in password prompt and error view with retry
- Loads are cancellable: a newer `load()` cancels the one before it
- Search, selection, links and outline APIs over the engines that provide text (PDF today; the viewer UI for them follows in 0.1.x)
- Custom engines go before the built-ins with `register()`; host tests use `FakeOfficeEngine`

## Requirements

| | |
|---|---|
| Flutter | `>=3.47.0` |
| Dart | `^3.13.0` |
| Platforms | **Android** and **iOS** (macOS builds and runs, and is used for development and tests; it is not a release target yet) |
| Android `minSdk` | 21 |
| iOS deployment target | **15.0+** |

## Support

| | Android | iOS | Notes |
|---|:---:|:---:|---|
| **PDF** | ✓ | ✓ | Drawn by the OS: Android `PdfRenderer`, Apple CoreGraphics. No bundled PDFium |
| **Word (DOCX)** | ✓ | ✓ | Pure Dart |
| **Excel (XLSX)** | ✓ | ✓ | Pure Dart, with charts |
| **PowerPoint (PPTX)** | ✓ | ✓ | Pure Dart, with charts |
| **Excel 97–2003 (XLS)** | ✓ | ✓ | Pure-Dart reader |
| **Word 97–2003 (DOC)** | ✓ | ✓ | Pure-Dart reader |
| **PowerPoint 97–2003 (PPT)** | ✓ | ✓ | Pure-Dart reader |
| **OpenDocument text (ODT)** | ✓ | ✓ | Pure-Dart reader (ODF 1.2 / 1.3) |
| **OpenDocument spreadsheet (ODS)** | ✓ | ✓ | Pure-Dart reader; shows the stored cell text, no formula evaluation |
| **OpenDocument presentation (ODP)** | ✓ | ✓ | Pure-Dart reader; basic shapes, text and pictures |
| **Comma-separated values (CSV)** | ✓ | ✓ | CSV and TSV: encoding and delimiter detection, shown as a sheet |
| **Plain text (TXT)** | ✓ | ✓ | `.txt`, `.text`, `.log`: monospace pages, encoding detection |
| **Pan / zoom / fit-width** | ✓ | ✓ | |
| **Password-protected PDF** | ✓ | ✓ | RC4 40/128, AES-128, AES-256; built-in prompt |
| **Password-protected OOXML / legacy** | ✓ | ✓ | Standard and Agile encryption, RC4 and RC4 CryptoAPI (XLS, DOC, PPT); built-in prompt |

How PDF passwords work everywhere: the pure-Dart PDF layer verifies the password and, where the OS renderer cannot unlock a file itself (Android 10 and older, and 11 to 14 without the PDF SDK extension), the page content is decrypted by the Dart layer and drawn by the OS. Encrypted Office files are decrypted in Dart too: password-protected DOCX / XLSX / PPTX (Standard and Agile encryption, SHA-1 to SHA-512, integrity check) and XLS / DOC / PPT with RC4 or RC4 CryptoAPI. Without a password they report `PasswordRequiredError` (Excel's default `VelvetSweatshop` password is tried silently for XLSX / XLS), with a wrong one `IncorrectPasswordError`. Rights-managed (IRM) files, extensible encryption, XOR-obfuscated Office 95-era files and encrypted OpenDocument files report `EncryptionUnsupportedError` / `UnsupportedFormatError`.

### Limitations

- **Mobile first.** Android and iOS are the release targets. macOS builds and runs but is not tested as a product; web, Windows and Linux are not available yet.
- **OpenDocument fidelity.** ODT shows text, styles, lists, tables, images and page layout; footnotes, floating-image wrapping, columns and charts are not shown. ODS shows the text the file stores for each cell (no formula evaluation, charts or conditional formats; very large or repeated ranges are clamped to the used extent). ODP draws text boxes, pictures, tables and basic shapes (freeform paths, gradients, notes and animations are skipped). Encrypted OpenDocument files are not supported.
- **CSV and text.** A CSV is shown as one text sheet: a cell that starts with `=` is shown literally, never evaluated, and a file larger than the cell limit (2 million cells by default) is cut with a "(truncated)" sheet name and a notice row. A `.txt` that is binary (NUL bytes or mostly control characters) is refused as unsupported; Chinese, Japanese and Korean text uses the platform's fallback font.
- **Older binary formats.** Excel 95 (BIFF5/7), Word 6/95 and PowerPoint 95 are not supported; XLS, DOC and PPT from Office 97–2003 open through pure-Dart readers.
- **Legacy DOC fidelity.** Floating shapes and text boxes, WordArt, embedded OLE objects (shown as a grey placeholder), EMF/WMF pictures (placeholder), multiple columns, even-page headers, text highlight and revision marks are not rendered; RC4-encrypted DOC opens with a password. Details in [docs/legacy-readers.md](docs/legacy-readers.md).
- **Legacy PPT fidelity.** Pictures stored as EMF, WMF or PICT draw as grey placeholders; WordArt, tables and charts are drawn as plain shapes; text hyperlinks are read but not clickable yet; notes, animations and transitions are skipped. RC4 CryptoAPI-encrypted PPT files open with a password.
- **Not verified on iOS hardware for 0.1.0.** The iOS code is shared with macOS (CoreGraphics + Swift) and compiles; the release device smoke ran on Android API 24 and 37 and on macOS. See [docs/deviations.md](docs/deviations.md).
- **Viewing only.** Edit, print, and annotations are out of scope; your app owns the chrome and those workflows.
- **You open the file.** Pass bytes or a local path after your own download / picker; `content://` and security-scoped URLs are not paths, pass bytes. Cloud open is not built in.
- **Large sheets.** Huge workbooks can pressure mid-range phones; sheet extent is clamped and tiles are culled.
- **Fidelity.** Complex floats, SmartArt, animations and advanced effects are out of scope for now.

## Install

```bash
flutter pub add office_viewer
```

That is the whole setup. There is nothing to register, no asset to declare and no platform configuration; the fonts ship as package assets and the Android / iOS glue is a plugin.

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

These work on documents whose engine provides text (the `OfficeCapability.text` / `outline` / `links` capabilities). The built-in PDF engine does (from its pure-Dart layer); the Office engine does not yet. The viewer UI for highlights, selection and links follows in 0.1.x.

### Options

Scroll modes, zoom bounds and gesture locks are `OfficeViewOptions` on the controller; the paper look (colour, shadow, spacing) is `OfficeDocumentView(partDecoration: OfficePartDecoration(...))`:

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
| `PdfEngine` | pdf | OS renderers (Android PdfRenderer, Apple CoreGraphics) plus a pure-Dart PDF layer for structure, passwords, text, links and outline. No bundled PDFium. |
| `OfficeSuiteEngine` | docx/xlsx/pptx/xls/doc/ppt/odt/ods/odp/csv/txt | Pure Dart OOXML plus pure-Dart XLS (BIFF8), DOC (Word 97–2003), PPT (PowerPoint 97–2003), OpenDocument, CSV and plain-text readers and the Office decryption schemes, drawn in a worker isolate. No native Office binaries. |

Add your own with `OfficeEngineRegistry.instance.register(MyEngine())`: custom engines take precedence over the built-ins. `clear()` empties the registry, `resetToDefaults()` restores the built-ins. For a file picker, use `OfficeEngineRegistry.instance.supportedExtensions`. Writing an engine: `package:office_viewer/engine_support.dart` and [docs/engine-contract.md](docs/engine-contract.md). Host tests: `package:office_viewer/testing.dart` (`FakeOfficeEngine`).

## Concepts

- **Part**: a page, sheet, or slide. Geometry is in *part points* (1/72 in, top-left origin).
- **Tile**: a rectangle of one part rendered at a scale (`TileRequest` → `RenderedTile`).
- **Engine**: `OfficeEngine.open()` returns an `OfficeDocumentHandle` that renders tiles and, optionally, text, links and an outline.
- **Registry**: detects the format from the content, picks the first available engine that supports it, and re-dispatches once on a `FormatMismatchError`.

## Size

Measured by [`tool/size/measure.sh`](tool/size/measure.sh) (a blank Flutter app versus the same app with only `office_viewer` added; Android arm64 release): **+2.68 MB download (+4.8 MB APK) on Android, +2.8 MB on the iOS proxy (macOS arm64)**. The budget is 3 MB added download on Android and 4 MB on iOS (iOS is checked through the macOS arm64 build). Breakdown and history: [docs/size.md](docs/size.md). For comparison the 0.0.x four-package stack added about 10.8 MB.

## Migrating

From 0.0.x: see [docs/migration-0.1.md](docs/migration-0.1.md). In short: remove the three engine packages, delete the registration code, rename a few controller members.

## License

MIT, see [LICENSE](LICENSE). Bundled fonts (SIL OFL, subset and renamed) and dependencies: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md). Contributor setup: [CONTRIBUTING.md](CONTRIBUTING.md).
