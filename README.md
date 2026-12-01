A Flutter package to view **PDF, Word, Excel and PowerPoint** documents (including the legacy `.doc`, `.xls` and `.ppt` formats), plus **OpenDocument**, **CSV** and **plain text**, on Android, iOS, macOS, Windows and the web (Linux: everything except PDF). **One package, no engine registration, no platform setup, and lightweight.**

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

- One dependency, zero setup: PDF, DOCX / XLSX / PPTX, the legacy DOC / XLS / PPT, OpenDocument (ODT / ODS / ODP), CSV and plain text are built in and registered on first use
- Lightweight: PDF is drawn by the operating system, legacy formats are pure Dart and fonts are subset; see [Size](#size)
- A custom viewport: pan, pinch zoom anchored under the fingers, double-tap, fling, scrollbars, tiles rendered off the UI thread with bounded memory
- Fit-width zoom with pinch / double-tap, a zoom ladder (`zoomIn` / `zoomOut` / `fitWidth` / `fitPage` / `actualSize`) and true percentages
- Part switching (pages, sheets, slides) with `next` / `previous` / `goToPart`, queued until the view is ready
- Typed load status (`idle` / `loading` / `passwordNeeded` / `ready` / `failed`), a built-in password prompt and error view with retry
- Loads are cancellable: a newer `load()` cancels the one before it
- Text search with highlights, text selection and copy (mouse, touch handles, Ctrl/Cmd+C), tappable links (external ones go to your `onExternalLink`), an outline, page thumbnails and screen-reader support, for every built-in format; optional `OfficeSearchBar`, `OfficeOutlineView` and `OfficeThumbnailStrip` widgets
- Custom engines go before the built-ins with `register()`; host tests use `FakeOfficeEngine`

## Requirements

| | |
|---|---|
| Flutter | `>=3.47.0` |
| Dart | `^3.13.0` |
| Platforms | **Android**, **iOS**, **macOS**, **Windows** and **web**; **Linux** opens everything except PDF (no PDF renderer there). See the [platform matrix](#platforms) |
| Android `minSdk` | 21 |
| iOS deployment target | **15.0+** |
| macOS deployment target | **10.15+** |

## Platforms

| | Android | iOS | macOS | Windows | Web | Linux |
|---|:---:|:---:|:---:|:---:|:---:|:---:|
| **PDF** renderer | `PdfRenderer` | CoreGraphics | CoreGraphics | `Windows.Data.Pdf` | pdf.js (lazy, web-only asset) | not available |
| **Every other format** (Office, OpenDocument, CSV, text) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Documents open from | path or bytes | path or bytes | path or bytes | path or bytes | **bytes only** | path or bytes |
| Parsing | worker isolate | worker isolate | worker isolate | worker isolate | inline, with yields | worker isolate |
| Verified | phone + emulators, every sample | iPhone, every sample | smoke on every sample | built by CI only | Chrome, by hand and `flutter test --platform chrome` | built by CI only |

Linux has no OS PDF renderer and the package ships none, so a PDF there fails with `EngineUnavailableError('PDF rendering is not available on Linux')` and `OfficeEngineRegistry.instance.supportedExtensions` leaves `pdf` out. Register your own `OfficeEngine` for PDF if you need it (see [Engines](#engines)).

### Web

- **Bytes only.** A `DocumentSource.file` on the web fails with `UnsupportedFormatError('File paths are unavailable on web; use DocumentSource.bytes')`. Read the file with a picker (for example `file_picker`'s `bytes`) or `fetch` and pass `DocumentSource.bytes`.
- **pdf.js is loaded lazily** on the first PDF open, from the package assets `assets/packages/office_viewer/assets/web/pdfjs/` (pdf.js 6.5.438, Apache-2.0). Mobile and desktop builds never contain it (declared with `platforms: [web]`); Office-only pages never download it. Serve the assets from your own origin; if a Content Security Policy or a wrong base href blocks them the open fails with an `EngineUnavailableError` that names the asset URL. If your page already defines `globalThis.pdfjsLib`, that copy is used instead.
- **Parsing is inline.** There are no isolates on the web, so Office and PDF parsing run on the main thread with yields between stages: very large files can cause visible jank while they open. A web-worker build is not planned for 0.1.
- **Fonts.** The bundled metric-compatible Latin, Greek and Cyrillic fonts work offline. Glyphs outside them (CJK, Arabic, ...) come from Flutter's CanvasKit fallback fonts, which it downloads from a CDN: **offline, those glyphs can show as boxes** unless your app bundles a fallback font.
- **Offline.** Everything else is local; pdf.js is same-origin and cached by the Flutter service worker once fetched.
- **Clipboard** access works only inside a user gesture. `flutter build web --wasm` builds and runs too.

## Support

Every format opens on every platform in the [table above](#platforms); the one exception is PDF on Linux.

| Format | How |
|---|---|
| **PDF** | Drawn by the OS (Android `PdfRenderer`, Apple CoreGraphics, `Windows.Data.Pdf`, pdf.js on the web); structure, text, links and passwords in pure Dart. No bundled PDFium |
| **Word (DOCX)** | Pure Dart |
| **Excel (XLSX)** | Pure Dart, with charts |
| **PowerPoint (PPTX)** | Pure Dart, with charts |
| **Excel 97–2003 (XLS)** | Pure-Dart reader |
| **Word 97–2003 (DOC)** | Pure-Dart reader |
| **PowerPoint 97–2003 (PPT)** | Pure-Dart reader |
| **OpenDocument text (ODT)** | Pure-Dart reader (ODF 1.2 / 1.3) |
| **OpenDocument spreadsheet (ODS)** | Pure-Dart reader; shows the stored cell text, no formula evaluation |
| **OpenDocument presentation (ODP)** | Pure-Dart reader; shapes (preset and custom), text, pictures, tables and gradient fills |
| **Comma-separated values (CSV)** | CSV and TSV: encoding and delimiter detection, shown as a sheet |
| **Plain text (TXT)** | `.txt`, `.text`, `.log`: monospace pages, encoding detection |
| **Password-protected PDF** | RC4 40/128, AES-128, AES-256; built-in prompt |
| **Password-protected OOXML / legacy** | Standard and Agile encryption, RC4 and RC4 CryptoAPI (XLS, DOC, PPT); built-in prompt |

How PDF passwords work everywhere: the pure-Dart PDF layer verifies the password and, where the OS renderer cannot unlock a file itself (Android 10 and older, and 11 to 14 without the PDF SDK extension), the page content is decrypted by the Dart layer and drawn by the OS. Encrypted Office files are decrypted in Dart too: password-protected DOCX / XLSX / PPTX (Standard and Agile encryption, SHA-1 to SHA-512, integrity check) and XLS / DOC / PPT with RC4 or RC4 CryptoAPI. Without a password they report `PasswordRequiredError` (Excel's default `VelvetSweatshop` password is tried silently for XLSX / XLS), with a wrong one `IncorrectPasswordError`. Rights-managed (IRM) files, extensible encryption, XOR-obfuscated Office 95-era files and encrypted OpenDocument files report `EncryptionUnsupportedError` / `UnsupportedFormatError`.

### Limitations

- **Platform maturity.** Android and iOS are verified on real phones (Android 12 and iOS 26: every sample, passwords, search, selection and the PDF backends), plus Android API 24 and API 37 emulators. macOS runs the full smoke on every sample. **Windows** (a C++/WinRT backend over `Windows.Data.Pdf`) and **Linux** are built by CI but have not been run by the maintainers yet; the web is verified in Chrome. See [Platforms](#platforms).
- **OpenDocument fidelity.** ODT shows text, styles, lists, tables, images, text boxes, columns, headers and footers, footnotes and endnotes and page layout; floating-image wrapping, charts, embedded objects and comments are not shown, and tracked changes show both versions of the text. ODS shows the text the file stores for each cell (no formula evaluation, charts, drawings or conditional formats; very large or repeated ranges are clamped to the used extent). ODP draws text boxes, pictures, tables, preset and custom shapes, gradients, hatches and picture fills; arcs in custom paths, notes, animations, charts and OLE objects are skipped. Encrypted OpenDocument files are not supported.
- **CSV and text.** A CSV is shown as one text sheet: a cell that starts with `=` is shown literally, never evaluated, and a file larger than the cell limit (2 million cells by default) is cut with a "(truncated)" sheet name and a notice row. A `.txt` that is binary (NUL bytes or mostly control characters) is refused as unsupported; Chinese, Japanese and Korean text uses the platform's fallback font.
- **Older binary formats.** Excel 95 (BIFF5/7), Word 6/95 and PowerPoint 95 are not supported; XLS, DOC and PPT from Office 97–2003 open through pure-Dart readers.
- **Legacy DOC fidelity.** Floating shapes and text boxes, WordArt, embedded OLE objects (shown as a grey placeholder), PICT and TIFF pictures (placeholder) and comments are not shown, and tracked changes show as plain text without markup. Equal columns, first-page and even-page headers and footers, footnotes, highlight and EMF and WMF pictures are drawn; RC4-encrypted DOC opens with a password. Details in [docs/legacy-readers.md](docs/legacy-readers.md).
- **Legacy PPT fidelity.** EMF and WMF pictures are drawn by a pure-Dart metafile player (EMF+ records are not interpreted, so an EMF+-only picture stays a placeholder; see [docs/metafiles.md](docs/metafiles.md)); pictures stored as PICT or TIFF draw as grey placeholders; tables are drawn as tables (one whose cells do not form an exact grid draws as grouped shapes), WordArt as plain text, and charts and OLE objects as their preview picture; text and shape hyperlinks (URL and slide jumps) are clickable; notes, animations and transitions are skipped. RC4 CryptoAPI-encrypted PPT files open with a password.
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

### Material apps

The built-in password prompt, search bar, outline list and selection toolbar use `package:flutter/material.dart`, so they follow your app's `ThemeData`. Since Flutter 3.50 Material is also published as the separate [`material_ui`](https://pub.dev/packages/material_ui) package. If your app has moved to `material_ui`, add the bridge that package provides so these widgets get your theme and localizations:

```dart
MaterialApp(
  builder: (context, child) => MaterialUiCompatibilityBridge(child: child!),
  home: const HomePage(),
);
```

Apps that still import `package:flutter/material.dart` need nothing. Flutter marks the bridge as temporary, for while packages migrate; office_viewer will move to `material_ui` once most apps have, and the bridge is then no longer needed.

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

### Observing and replaying the view

Everything the reader does can be read from the controller and applied to another controller, for example to show one device's view on a second screen or to other viewers. The states are plain data (JSON) in part points and zoom levels, so they do not depend on the screen size:

```dart
// Where the reader is, every frame of a scroll, pinch or fling, and why it moved.
controller.viewStateListenable.addListener(() {
  final source = controller.viewChangeSource; // user, api, applied, layout
  if (source == OfficeViewChangeSource.user || source == OfficeViewChangeSource.api) {
    send(jsonEncode(controller.viewStateListenable.value.toJson())); // throttle to ~30/s
  }
});

// On the other side: part, zoom and position at once (animated over [duration]).
other.applyViewState(OfficeViewState.fromJson(jsonDecode(message)),
    duration: const Duration(milliseconds: 33));

// Selection and search replay the same way.
controller.selectionListenable;                // DocumentTextSelection.toJson / fromJson
other.setSelection(DocumentTextSelection.fromJson(json));
controller.search;                             // query (SearchQuery.toJson / fromJson), currentIndex
await other.search.startQuery(SearchQuery.fromJson(json)!);
other.search.goToHit(index);
```

`applyViewState` reports its own moves as `OfficeViewChangeSource.applied`, so a host that sends only `user` and `api` changes never echoes a state back. `viewStateListenable` does not notify the controller itself, so listening to it does not rebuild anything on every scroll frame. Lock the follower with `controller.lockPan()` / `lockZoom()` if it should only follow.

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
| `directionalPanLock` | A drag that starts mostly vertical (or horizontal) stays on that axis until the finger lifts, so a thumb's arc does not drift sideways; clearly diagonal drags and pinches move freely. Documents never shift sideways when nothing overflows sideways | `true` |
| `selectionEnabled`, `linksEnabled`, `keyboardEnabled`, `wheelEnabled`, `scrollbarsEnabled` | Feature toggles | `true` |
| `tileCacheBytes` | Rendered-tile cache budget | 64 MB on phones, 192 MB on desktop |
| `maxPageDevicePxPerPoint` / `maxSheetDevicePxPerPoint` | Sharpest level of detail rendered | `8` / `4` |
| `announcePartChanges` | Announce the page to screen readers | `true` |

See the pub sample in [`example/`](example/) and the full example app in [`example_app/`](example_app/). Issues: [github.com/juzuli/office_viewer/issues](https://github.com/juzuli/office_viewer/issues).

## Engines

`OfficeEngineRegistry.instance` starts with the built-in engines, in this order: **PDF → Office**.

| Engine | Formats | Notes |
|---|---|---|
| `PdfEngine` | pdf | OS renderers (Android PdfRenderer, Apple CoreGraphics, `Windows.Data.Pdf`; pdf.js on the web; none on Linux) plus a pure-Dart PDF layer for structure, passwords, text, links and outline. No bundled PDFium. |
| `OfficeSuiteEngine` | docx/xlsx/pptx/xls/doc/ppt/odt/ods/odp/csv/txt | Pure Dart OOXML plus pure-Dart XLS (BIFF8), DOC (Word 97–2003), PPT (PowerPoint 97–2003), OpenDocument, CSV and plain-text readers and the Office decryption schemes, drawn in a worker isolate (inline on the web). No native Office binaries. |

Add your own with `OfficeEngineRegistry.instance.register(MyEngine())`: custom engines take precedence over the built-ins. `clear()` empties the registry, `resetToDefaults()` restores the built-ins. For a file picker, use `OfficeEngineRegistry.instance.supportedExtensions`. Writing an engine: `package:office_viewer/engine_support.dart` and [docs/engine-contract.md](docs/engine-contract.md). Host tests: `package:office_viewer/testing.dart` (`FakeOfficeEngine`).

## Concepts

- **Part**: a page, sheet, or slide. Geometry is in *part points* (1/72 in, top-left origin).
- **Tile**: a rectangle of one part rendered at a scale (`TileRequest` → `RenderedTile`).
- **Engine**: `OfficeEngine.open()` returns an `OfficeDocumentHandle` that renders tiles and, optionally, text, links and an outline.
- **Registry**: detects the format from the content, picks the first available engine that supports it, and re-dispatches once on a `FormatMismatchError`.

## Size

Measured by [`tool/size/measure.sh`](tool/size/measure.sh) (a blank Flutter app versus the same app with only `office_viewer` added; Android arm64 release): **+2.99 MB download (+5.6 MB APK) on Android, +3.15 MB compressed (+6.9 MB installed) on iOS**. The budget is 3 MB added download on Android and 4 MB on iOS. Breakdown and history: [docs/size.md](docs/size.md). For comparison the 0.0.x four-package stack added about 10.8 MB. On the **web** it adds about 0.48 MB gzip to `main.dart.js`; pdf.js (about 0.51 MB gzip) is a web-only asset fetched on the first PDF, never part of mobile builds.

## Migrating

From 0.0.x: see [docs/migration-0.1.md](docs/migration-0.1.md). In short: remove the three engine packages, delete the registration code, rename a few controller members.

## License

MIT, see [LICENSE](LICENSE). Bundled fonts (SIL OFL, subset and renamed) and dependencies: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md). Contributor setup: [CONTRIBUTING.md](CONTRIBUTING.md).
