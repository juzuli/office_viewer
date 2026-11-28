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
- Text search with highlights, text selection and copy (mouse, touch handles, Ctrl/Cmd+C), tappable links (external ones go to your `onExternalLink`), an outline, page thumbnails and screen-reader support, for PDF, DOCX / DOC, PPTX / PPT and XLSX / XLS; optional `OfficeSearchBar`, `OfficeOutlineView` and `OfficeThumbnailStrip` widgets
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
| **Pan / zoom / fit-width** | ✓ | ✓ | |
| **Password-protected PDF** | ✓ | ✓ | RC4 40/128, AES-128, AES-256; built-in prompt |
| **Password-protected OOXML / legacy** | prompt, then unsupported | prompt, then unsupported | Decryption is planned |

How PDF passwords work everywhere: the pure-Dart PDF layer verifies the password and, where the OS renderer cannot unlock a file itself (Android 10 and older, and 11 to 14 without the PDF SDK extension), the page content is decrypted by the Dart layer and drawn by the OS. Encrypted OOXML and legacy files report `PasswordRequiredError` (and `EncryptionUnsupportedError` once a password is tried).

### Limitations

- **Mobile first.** Android and iOS are the release targets. macOS builds and runs but is not tested as a product; web, Windows and Linux are not available yet.
- **OpenDocument / plain text** (ODT / ODS / ODP, CSV / TXT) are not supported yet.
- **Older binary formats.** Excel 95 (BIFF5/7), Word 6/95 and PowerPoint 95 are not supported; XLS, DOC and PPT from Office 97–2003 open through pure-Dart readers.
- **Legacy DOC fidelity.** Floating shapes and text boxes, WordArt, embedded OLE objects (shown as a grey placeholder), EMF/WMF pictures (placeholder), multiple columns, even-page headers, text highlight and revision marks are not rendered; encrypted DOC reports `PasswordRequiredError`. Details in [docs/legacy-readers.md](docs/legacy-readers.md).
- **Legacy PPT fidelity.** Pictures stored as EMF, WMF or PICT draw as grey placeholders; WordArt, tables and charts are drawn as plain shapes; text and shape hyperlinks (URL and slide jumps) are clickable; notes, animations and transitions are skipped. Encrypted PPT files report `PasswordRequiredError` (decryption is planned).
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

### Search, selection, links, outline, thumbnails

```dart
await controller.search.start('invoice');   // streams hits (cap 10 000); DOCX is searched as pages arrive
controller.search.next();                   // reveals the next hit; hits are highlighted, the current one stronger
final outline = await controller.loadOutline();      // PDF tree, DOCX/DOC headings, slide titles, sheet names
await controller.goToTarget(outline.first.target!);  // PartTarget / NamedTarget (bookmarks, named destinations)
final text = await controller.loadPartText(0);
await controller.copySelection();           // false when the document forbids copying (PDF no-copy permission)
```

All of it works for every built-in format. The viewer draws the highlights and handles selection itself:

- **Selection.** Mouse: drag over text (anywhere else a drag pans), double-click a word, triple-click a paragraph, right-click for the toolbar. Touch: long-press a word, drag the handles, then Copy or Select all in the platform toolbar. Ctrl/Cmd+C copies, Ctrl/Cmd+A selects the current page, slide or sheet; selections can span parts. A PDF that forbids copying can still be selected and highlighted, but copy is disabled (`controller.canCopy`).
- **Links.** Taps and mouse clicks on links navigate inside the document. External links go to `OfficeDocumentView(onExternalLink: (uri) => ...)` and only for `http`, `https`, `mailto` and `tel`; the viewer never opens anything itself (no `url_launcher` dependency) and blocks every other scheme.
- **Find.** Ctrl/Cmd+F calls `onFindRequested`. `OfficeSearchBar(controller: controller)` is a ready-made search field with a counter, previous / next and close; build your own on `controller.search` if you prefer.
- **Outline and thumbnails.** `OfficeOutlineView(controller: controller)` is an expandable contents list; `OfficeThumbnail(controller: controller, part: i, width: 96)` renders one part at the lowest priority from the viewer's own cache, and `OfficeThumbnailStrip` is a scrolling strip of them.
- **Accessibility.** With a screen reader on, every visible page has a node with one child per paragraph (rebuilt when the view settles), part changes are announced after 400 ms, and next / previous / zoom are semantic actions. `OfficeDocumentView(onCopied: ...)` reports what was copied.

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
| `OfficeSuiteEngine` | docx/xlsx/pptx/xls/doc/ppt | Pure Dart OOXML plus pure-Dart XLS (BIFF8), DOC (Word 97–2003) and PPT (PowerPoint 97–2003) readers, drawn in a worker isolate. No native Office binaries. |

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
