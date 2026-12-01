> **Implementation note (2026-11-28):** implementation started on branch `feat/one-package`. All open decisions (Q1–Q24) use the **Recommendation** column as the default unless the decision table in the plan doc says otherwise. Publishing (pub.dev, discontinuing packages, GitHub releases) is out of scope for automated work and needs explicit approval.

# office_viewer: one package, every document, zero setup
## End-to-end implementation plan for the next-phase roadmap

> **User decisions already made:**
> - **Scope:** the whole roadmap, at full depth.
> - **API changes:** breaking changes are allowed, shipped as a 0.x minor bump.
> - **Packaging:** one package; `flutter pub add office_viewer` is the only step.
> - **PDF:** the operating system's own renderer draws pages, and a pure-Dart PDF layer adds text, search, links, outline and password decryption.
> - **Legacy DOC/XLS/PPT:** pure-Dart readers, with no native converter.
>
> **This request delivers:** this plan, published as an artifact. **No code is written yet.**

## Context

**What exists today.** Developers need four packages and a registration ritual:
- `office_viewer` (core)
- `office_viewer_engine_pdf` (pdfrx/PDFium)
- `office_viewer_engine_dart` (OOXML)
- `office_viewer_engine_convert` (Office Oxide Rust FFI for DOC/XLS/PPT)
- engines registered in order: PDF → Convert → Dart

**Measured cost** (per platform, in this repo and the pub cache):

| Component | Size |
|---|---|
| PDFium | ~5–7 MB (macOS dylib 7.0 MB; web WASM 5.0 MB) |
| Office Oxide | 2.2 MB (Android arm64), 2.9 MB (iOS) |
| Bundled fonts | 7.1 MB raw, ~3.5 MB compressed |
| **Total** | **≈ 11–17 MB** of native code and fonts before any app code |

Office Oxide also needs native builds for every ABI and OS, and cannot run on web.

**Problems found by the code review (file:line evidence):**
- **Correctness bugs:**
  - DOCX headers/footers never render.
  - Encrypted OOXML is reported as "legacy".
  - PPTX groups are offset twice.
  - XLSX alignment is applied twice.
  - Large PDF pages paint only their top-left tiles.
- **Structural performance limits:**
  - Everything parses, lays out and decodes on the UI isolate, eagerly.
  - Every zoom remounts all tiles (white flash).
  - There is no tile cache.
- **Missing features:**
  - Search is a stub.
  - No links, outline, thumbnails, selection or accessibility.
  - Mobile-only.
  - No CSV/TXT/ODF and no encrypted OOXML.
- **No CI, and no viewer tests.**

**The user's direction:**
- A developer adds **one package** and every document works (PDF, DOCX/XLSX/PPTX, DOC/XLS/PPT, later CSV/TXT/ODF) with **no extra setup**.
- The package must be **lightweight and optimised**.

**How this plan delivers it:**
1. **One plugin package with no third-party native binaries.**
   - PDF pages are drawn by the OS renderer: Android `PdfRenderer` (itself PDFium inside the OS), Apple CoreGraphics, `Windows.Data.Pdf`, and pdf.js loaded lazily on web only.
   - A **pure-Dart PDF layer** provides structure, text, search, links, outline and decryption identically on every platform.
   - Office formats, legacy included, are pure Dart.
2. **The size target is ≤ 3 MB added download** (Android arm64, compressed), enforced in CI.
3. **Releases:** a non-breaking fix release (R1) first, then one coordinated 0.1.0 (R2) that replaces the four packages with one at feature parity, then additive releases.

---

## 1. Overview

### 1.1 Goal
**Developer experience:**
- `flutter pub add office_viewer` → `OfficeDocumentView(controller: c)` + `c.load(DocumentSource.file(path))`.
- No engine registration, no extra packages, no native build steps, no platform setup.

**Formats** (all built in):
- PDF
- DOCX, XLSX, PPTX
- DOC, XLS, PPT
- later CSV, TXT, ODT/ODS/ODP and encrypted Office files

**Lightweight:**
- ≤ 3 MB added Android arm64 download.
- ≤ 4 MB added iOS app size.
- Web-only assets (pdf.js) never ship to mobile.

**Fast:**
- The UI isolate never blocks on parsing.
- Lazy per-part rendering, with tiles that are cached, cancellable and prioritised.
- Zoom is focal-point stable, with no white flash.

**Complete viewer:**
- Search with highlights, links, outline/TOC, thumbnails, selection/copy.
- Screen-reader support; keyboard and mouse.
- Zoom and navigation helpers; a built-in password prompt.

**Platforms:**

| Platform | Support |
|---|---|
| Android, iOS | R2 |
| macOS, Windows, web | R4 |
| Linux | Office formats only. There is no OS PDF renderer, so Linux PDF is open question Q18 |

### 1.2 Workstreams
| # | Workstream | Summary |
|---|---|---|
| W0 | Foundation | CI, pinned toolchain, size-budget gate, view characterization tests, golden harness, docs-drift check, de-risking spikes |
| W1 | Correctness (R1) | Every bug in §4/P1, each with a regression test written to fail before the fix; shipped on the current packages |
| W2 | One package + core API 0.1 | Merge engines into `office_viewer`; plugin scaffolding; auto-registered built-ins; new API (capabilities, cancellation, progressive parts, text/search/link/outline models, typed errors, registry/controller redesign) |
| W3 | Viewer | Single custom viewport (one transform), tile LOD/cache/scheduler, scroll modes, builders, keyboard/mouse/scrollbars |
| W4 | Office pipeline | Worker-isolate parse, sendable display lists, lazy prepare, progressive DOCX pagination, XLSX tile painter, fonts subset/rename/lazy-load |
| W5 | PDF | OS render backends (Android, Apple, Windows, web pdf.js) plus a pure-Dart PDF layer (parser, filters, security handlers, structure, links, outline, page labels, text extraction, decrypt-rewrite for renderers without password support) |
| W6 | Legacy readers | Pure-Dart CFB, XLS (BIFF8), DOC (Word 97–2003), PPT (PowerPoint 97–2003) and OfficeArt, each feeding the existing OOXML pipeline |
| W7 | Viewer features | Search, links, outline, thumbnails, selection/copy, semantics, zoom/navigation helpers, password flow |
| W8 | Platforms | macOS (shares Apple code), Windows, web; Linux Office-only |
| W9 | Formats and fidelity | CSV, TXT, encrypted OOXML, legacy RC4/CryptoAPI encryption, ODF, per-format fidelity backlog |

### 1.3 Out of scope
- Editing, annotations, form filling, printing, saving.
- A pure-Dart PDF *rasteriser*. Pixels always come from the OS (or pdf.js on web).
- PDF rendering on Linux inside the package (Q18).
- Cloud/URL/streaming sources. The host acquires files; `UrlSource` is deferred.
- Decrypting DRM/IRM files (detected and reported only).
- Excel 95 (BIFF5/7) and Word 6/95 binary formats. Legacy readers target the 97–2003 formats only and report others as unsupported.
- Charts and OLE objects inside legacy files for the first release, matching Office Oxide today. Legacy charts move to fidelity (P9).
- Macros, formula recalculation, external data. Cached values are shown.
- Off-UI-isolate text *measurement*: `dart:ui` text is root-isolate-only.
- Web Workers for Dart parsing on web. Parsing runs inline with yields in 0.1.

### 1.4 Assumptions
- Flutter 3.47.x / Dart ≥ 3.13.
- Android `minSdk` stays 21; iOS 15.0. Android `PdfRenderer` rendering is available from API 21.
- PDF passwords, text and links are handled by our Dart layer, so they do not depend on Android 15 / SDK extension 13 (Android 11+ with Play system updates).
- Microsoft Open Specifications ([MS-CFB], [MS-XLS], [MS-DOC], [MS-PPT], [MS-ODRAW], [MS-OFFCRYPTO]) and ISO 32000 (PDF) are the references. Apache POI, xlrd, pdf.js and pdfminer are **behaviour references only**; no code is copied.
- Office Oxide is kept as a **dev-time oracle** (not shipped) to check legacy-reader parity on a corpus.
- One primary maintainer, so phases are ordered for one engineer. Parallel tracks are marked.
- All processing is local and offline.
- Hosts migrate using a written guide. YChat is a known downstream user.
- In pub, `^0.0.8` means `>=0.0.8 <0.1.0`. With one package, the multi-package coordinated-publish problem disappears after R2.

---

## 2. Architecture

### 2.1 Package shape: one plugin package

```
office_viewer/                               (single pub package, Flutter plugin)
├─ lib/office_viewer.dart                    public API: controller, view, widgets, models, registry
├─ lib/engine_support.dart                   for custom-engine authors (advanced; optional)
├─ lib/testing.dart                          FakeOfficeEngine for host tests
├─ lib/src/api/ …                            engine/handle base classes, tiles, parts, text, links, outline, errors
├─ lib/src/controller/ …                     OfficeDocumentController, search, selection, zoom, status
├─ lib/src/view/ …                           custom viewport, tiles, overlays, semantics, widgets
├─ lib/src/engines/defaults.dart             built-in engines, auto-registered on first use
├─ lib/src/engines/pdf/                      PdfEngine
│   ├─ backend/  pdf_backend.dart (interface) + android/apple/windows (Pigeon channel) + web (pdf.js interop)
│   └─ dartpdf/  lexer, parser, xref, repair, filters, security, structure, text, writer
├─ lib/src/engines/office/                   OfficeEngine (OOXML, legacy, text formats)
│   ├─ container/  sniff, zip_index, cfb_reader
│   ├─ ooxml/      opc, docx, xlsx, pptx, drawing, charts, theme   (today's Dart engine, moved)
│   ├─ legacy/     xls (biff8), doc (word97), ppt (ppt97), odraw (OfficeArt), crypto (rc4/cryptoapi)
│   ├─ text/       csv, txt, encoding
│   ├─ odf/        (P8)
│   ├─ model/ paint/ fonts/ pipeline/   sendable display lists, prepared parts, image store, font registry
├─ android/   Kotlin: PdfRendererBackend, TileExecutor, temp-file manager        (no third-party .so)
├─ darwin/    Swift (shared iOS+macOS): CGPDFBackend                             (no frameworks added)
├─ windows/   C++/WinRT: WinPdfBackend (Windows.Data.Pdf + WIC)                  (R4)
├─ assets/fonts/ subset + renamed metric-compatible fonts (all platforms, lazy per family)
└─ assets/web/pdfjs/  pdf.min.mjs + pdf.worker.min.mjs  (`platforms: [web]`, loaded on first PDF)
```

**Zero-config:**
- `OfficeEngineRegistry.instance` starts with the built-in engines `[PdfEngine, OfficeEngine]`.
- Custom engines added with `register()` take **precedence** over built-ins.
- `clear()` empties the registry; `resetToDefaults()` restores the built-ins.
- `OfficeViewer.warmUp()` is optional: it preloads common fonts and initialises the PDF backend at startup.

**Old packages:** `office_viewer_engine_pdf`, `_dart` and `_convert` get one final release that documents the move, then are marked **discontinued** on pub.dev with "replaced by office_viewer". Their code moves into `office_viewer`; the `packages/` folder is removed after R2.

**How "lightweight" is achieved:**

| Item | How |
|---|---|
| Native code | Only small Kotlin/Swift/C++ glue (≪ 100 KB). No PDFium, no Rust |
| Fonts | Subset to Latin, Latin-Ext, Greek and Cyrillic; hinting stripped; renamed to satisfy OFL Reserved Font Names; lazy per-family load. Estimated 1–1.5 MB compressed, to be measured in P0 |
| Dart code | AOT snapshot; tree-shaking drops unused code. Estimate ~1 MB compressed, measured in P0 |
| Web | pdf.js (~1.3 MB) and the worker are web-only assets, fetched on the first PDF open |
| Gate | CI builds a blank app with and without `office_viewer` and fails if the added download exceeds the budget |

### 2.2 Runtime architecture

```
Host ──load()/unlock()──▶ OfficeDocumentController (status / parts / zoom / search / selection listenables)
          │ registry.open(source): detect(ext + 512-byte head) → pick → open → re-dispatch on FormatMismatch
          ▼
   ┌──────────────────────────── PdfEngine ─────────────────────────────┐
   │ Worker isolate (Dart PDF layer):                                    │
   │   xref/objects → [security handler + password] → page tree, sizes,  │
   │   rotation, labels, outline, links, named dests; text lazily/page   │
   │ Render backend (OS):                                                │
   │   Android PdfRenderer · Apple CGPDF · Windows.Data.Pdf · web pdf.js │
   │   renderTile(region, scale) on native threads → pixels/ImageBitmap  │
   │   password: native where supported; else Dart decrypt → rewrite →   │
   │   temp file (Android without native password support)              │
   └─────────────────────────────────────────────────────────────────────┘
   ┌──────────────────────────── OfficeEngine ───────────────────────────┐
   │ Worker isolate: read → sniff (zip | CFB | text) → [decrypt] →       │
   │   OOXML: ZipIndex → guarded XML → IR                                │
   │   Legacy: CfbReader → XLS/DOC/PPT readers → same IR                 │
   │   CSV/TXT → sheet / document IR                                     │
   │ UI isolate: needed fonts → DOCX paginator (time-sliced, streams     │
   │   PartsUpdate) → PreparedPart LRU → cull → Picture.toImage          │
   └─────────────────────────────────────────────────────────────────────┘
          ▲ TileRequest{part, region, scale, priority, revision} + CancellationToken
   OfficeDocumentView → DocumentViewport (one ViewportTransform)
     ├─ DocumentLayout (StripLayout / SinglePartLayout) + SnapPolicy
     ├─ Gestures (one Scale recognizer: pan + pinch + trackpad; double-tap@pos; wheel; Ctrl+wheel; keys)
     ├─ TileLayer (RenderObject): base underlay + LOD tiles ◀ TileCache ◀ TileScheduler
     ├─ HighlightLayer · LinkLayer · PartOverlayLayer · DocumentSemantics · Scrollbars
```

### 2.3 Core API 0.1 (public)

**Principles**
1. **Ship the full anticipated surface in 0.1.0, with defaults.** Later releases are additive (0.1.x).
2. **`OfficeEngine` and `OfficeDocumentHandle` are `abstract class` with defaults.**
   - Built-in engines and custom engines `extend` them.
   - The controller checks `capabilities`, not types.
   - Not `abstract base`, so host tests can still use `implements`.
3. **One coordinate space: part points** (1/72 in, top-left origin, after rotation). It is used for tiles, text, links, hits, outline targets and selection.
4. **Rendered tiles transfer ownership** to the caller.
5. **Engines never touch `dart:io` or switch on `DocumentSource`.** They use `engine_support.dart` helpers.

```dart
abstract class OfficeEngine {
  String get id; Set<OfficeFormat> get formats; bool get isAvailable => true;
  bool supports(OfficeFormat f) => isAvailable && formats.contains(f);
  Future<void> warmUp() async {}
  Future<OfficeDocumentHandle> open(DocumentSource s, {OpenOptions options = const OpenOptions()});
}
enum OfficeCapability { text, links, outline, progressiveParts, cancellation, renderPriority }
abstract class OfficeDocumentHandle {
  OfficeFormat get format; Set<OfficeCapability> get capabilities => const {};
  List<PartInfo> get parts; bool get partsFinal => true; int? get estimatedPartCount => null;
  Stream<PartsUpdate> get partsUpdates => const Stream.empty();
  int get maxConcurrentRenders => 2;
  Future<RenderedTile> renderTile(TileRequest r, {CancellationToken? cancel});
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async => null;
  Stream<SearchHit> search(SearchQuery q, {int startPart = 0, CancellationToken? cancel}) => defaultSearch(this, q, ...);
  Future<List<PartLink>> loadLinks(int part) async => const [];
  Future<List<OutlineNode>> loadOutline() async => const [];
  void trimMemory({bool aggressive = false}) {}
  bool get isClosed; Future<void> close();            // idempotent; disposes every ui object / native handle
}
final class PartInfo { index, kind, size /*pt, rotated*/, name, label /*PDF "iv"*/, revision }
final class PartsUpdate { List<PartInfo> parts; bool isFinal; Set<int> changed; }
final class TileRequest { partIndex, region, scale, partRevision, priority /*hint*/, background }
enum TilePriority { visible, nearby, prefetch, thumbnail }
sealed class RenderedTile { int width, height; int get byteSize; void dispose(); }
final class ImageTile extends RenderedTile { final ui.Image image; }       // Office engine, web pdf.js (ImageBitmap)
final class PixelTile extends RenderedTile { Uint8List pixels; TilePixelFormat format /*rgba|bgra premul*/; int rowBytes;
  Future<ui.Image> toImage(); }                                              // native PDF backends; ImageDescriptor.raw
final class CancellationToken / CancellationSource; final class OperationCancelledException;   // not an OfficeError
final class TextFragment { int start, end; Rect bounds; Float32List? charBoxes; TextDirection direction; int paragraph; }
final class PartText { int partIndex; String text; List<TextFragment> fragments;
  List<Rect> rectsForRange(int s, int e); int? offsetAt(Offset p, {bool nearest}); TextRange wordAt(int o); TextRange paragraphAt(int o); }
final class SearchQuery { String text; bool caseSensitive, wholeWord; Set<int>? parts; }
final class SearchHit { int partIndex, start, end; List<Rect> rects; String? context; }
sealed class LinkTarget;  UriTarget(Uri) | PartTarget(part, {Offset? position, double? zoomPercent}) | NamedTarget(name)
final class PartLink { int partIndex; List<Rect> rects; LinkTarget target; String? tooltip; }
final class OutlineNode { String title; LinkTarget? target; List<OutlineNode> children; }
```

**Errors.** The sealed `OfficeError` gains `cause` and `stackTrace`.

| Type | Meaning |
|---|---|
| `UnsupportedFormatError` | Base type |
| `EncryptionUnsupportedError` | IRM/DRM, PDF public-key security, unknown security handlers |
| `FormatMismatchError` | Carries `actual`; the registry re-dispatches once |
| `PasswordRequiredError` | Base type |
| `IncorrectPasswordError` | Extends PasswordRequired |
| `CorruptDocumentError` | |
| `ResourceLimitError` | Carries `limit`, `actual`, `max` |
| `EngineUnavailableError` | e.g. Linux PDF, or the web PDF assets blocked |
| `UnexpectedEngineError` | Keeps the foreign cause and stack |

**Sources and options**
- `DocumentSource.file(path, {fileName, mimeType})` / `.bytes(bytes, {fileName, mimeType})`. `fileName` is a basename only, never the full path.
- `OpenOptions{password, maxBytes, cancel, onProgress}`; its `toString` redacts the password.
- On web, a `FileSource` gives a clear error.

**Formats and registry**
- `OfficeFormat` gains `extensions` and `mimeTypes`.
- The registry gains: `supportedFormats`, `supportedExtensions` (for pickers), `supportedMimeTypes`, `isSupported*`, `detect`, `open`, `warmUp`, `unregister`, `resetToDefaults`, and an instantiable constructor for tests.
- Detection by head bytes:
  - `%PDF` (or within the first 1 KB) → pdf.
  - Zip whose first entry is `mimetype` → ODF.
  - Other zip → OOXML by extension, falling back to sniffing `[Content_Types]`.
  - CFB → sniffed by its directory (encrypted OOXML / Word / Excel / PowerPoint / unknown).
  - Text → csv/tsv/txt by extension.

**Controller**
- **Fine-grained listenables:**
  - `statusListenable`: sealed `Idle` / `Loading{progress}` / `PasswordNeeded{previousAttemptFailed, attempts}` / `Ready` / `Failed`
  - `partsListenable`, `currentPartListenable`
  - `zoomListenable` (`scale`, true `percent`, `fit`, `canZoomIn`/`canZoomOut`)
  - `selectionListenable`, `search`
- **Loading:** `load(source, {options, initialPart, initialZoom, restore})`, `unlock(pw)`, `reload()`, `unload()`, `viewState`.
- **Navigation:** `goToPart`, `next`/`previous`/`first`/`lastPart`, `hasNext`/`hasPrevious`, `goToTarget`, `reveal`.
- **Zoom:** `setZoom(ZoomLevel.fitWidth|fitPage|percent, {focalPoint})`, `zoomIn`/`zoomOut` (step ladder), `fitWidth`/`fitPage`/`actualSize`.
- **Content:** `loadOutline`, `loadPartText`, `selectedText`, `copySelection`, `selectAllInPart`, `clearSelection`.
- **Internals:**
  - Loads are serialised and cancellable; the previous handle closes unawaited.
  - Notify calls are dispose-guarded.
  - View plumbing is `@internal`; one view per controller.

### 2.4 Viewer: a single custom document viewport

The nested PageView / SingleChildScrollView design is the root cause of these bugs:
- pinch gets stolen by inner scrollables;
- an overflowing page can't hand off to its neighbour;
- the zoom focal point is lost;
- tile culling is approximate (the 8×3 window, the 24-tile cap).

Every planned overlay would also have to map through four coordinate spaces.

**Coordinates**

| Space | Definition |
|---|---|
| Part | Points, top-left |
| Document | Points; part *i* sits at `layout.partRect(i)` |
| Viewport | `(doc − origin) × scale` logical px; content smaller than the viewport is centred |
| Device px | Only for LOD selection and seam snapping |

`ViewportTransform.zoomedAround(focal, s)` keeps the point under the fingers fixed. `DocumentGeometry` maps part ↔ viewport and does hit-testing for every overlay.

**Layout and snapping**
- Scroll modes:

  | Mode | Implementation |
  |---|---|
  | `continuousVertical` | `StripLayout` |
  | `pagedVertical` / `pagedHorizontal` | `StripLayout` + `PartSnapPolicy` |
  | `singlePart` | One part at a time (sheets) |

- `StripLayout` uses prefix sums. `append()` never shifts existing parts; cross-axis growth gives a compensating `LayoutDelta`.
- `PartSnapPolicy`:
  - A part that fits the viewport behaves like a pager.
  - A zoomed part scrolls freely within its bounds.
  - A fling past the edge pages to the neighbour.
- Defaults (Q1): pages continuous, slides paged, sheets single part.

**Gestures**
- **One** `ScaleGestureRecognizer` handles pan, pinch and trackpad PanZoom: `t = start.zoomedAround(focal, s₀ × d.scale).panned(d.focalPointDelta)`, rubber-band clamp, then a fling or snap simulation.
- `onDoubleTapDown` provides the double-tap position.
- **Mouse:** drag to select over text, otherwise pan. Wheel pans; Ctrl/Cmd+wheel zooms at the cursor.
- The LOD is frozen during a pinch (tiles are GPU-scaled) until the scale has been stable for ~120 ms.

**Tiles**
- **Levels:** `2^(k/2)` device px per point, capped at 8 for pages and 4 for sheets. This replaces the hard-coded 2.0/3.0 and the unused `maxPaintPx`.
- **Tile size:** 512 device px.
- **Visible set:** the visible document rect plus half a viewport, for **every** part kind. A low-res base underlay is fetched per visible part.
- **`TileCache`:**
  - Byte-budget LRU of `ui.Image`: 64 MB on mobile, 192 MB on desktop.
  - Pins visible tiles, disposes on evict, trims on memory pressure and app pause.
  - Owned by the controller, so it survives view remounts.
- **`TileScheduler`:**
  - Priority queue with `handle.maxConcurrentRenders` slots.
  - Cancels tiles that leave view and drops late results.
  - Failed tiles go to a negative cache with backoff and a hatch pattern.
  - Only base images are fetched during a fling.
- **Paint order:** page colour/shadow → scaled base underlay → exact-level tile, or the nearest cached level clipped. Result: **no white flash**.
- `RenderTileLayer` is a single render object, so panning only repaints.

**Overlays**
- Search hits and selection, drawn as highlights.
- **Links:**
  - Loaded lazily per visible part, with tap hit-testing and a hover cursor.
  - `javascript:`, `file:` and `data:` are blocked; external URIs go to the host's `onExternalLink`.
- **Selection** uses our own model, `DocumentTextSelection{(part, offset) base/extent}`. `SelectionArea` breaks with virtualised parts (Q7).
  - Touch: long-press to select a word, then drag the handles.
  - Mouse: drag, double-click for a word, triple-click for a paragraph.
  - `AdaptiveTextSelectionToolbar`.
- **Semantics:**
  - Root node "Document, page 3 of 12" with next/previous/zoom actions.
  - One node per visible part, plus per-paragraph nodes once text loads.
  - Debounced `SemanticsService.sendAnnouncement` (verified in Flutter 3.47.3).
- **Keyboard:** arrows, PageUp/Down, Space, Home/End, Ctrl ±/0, Ctrl+C/A, Ctrl+F → host callback.
- **Scrollbars:** `ScrollbarPainter` with synthesised metrics.

**Public widget**

```dart
OfficeDocumentView({required controller,
  idleBuilder, loadingBuilder, errorBuilder(ctx, error, retry), passwordBuilder(ctx, needed, unlock),
  partDecoration: OfficePartDecoration(pageColor, shadow, border, gap, padding),
  partOverlayBuilder, partPlaceholderBuilder, onLinkTap, onExternalLink(Uri), onTap,
  focusNode, autofocus, backgroundColor, strings: OfficeViewerStrings()})
```

- The defaults include a working password prompt, an error view with retry, and a progress loader.
- `OfficeViewOptions` holds per-kind scroll modes, `ZoomLevel` min/max/initial, `zoomSteps`, `pointsToLogicalPixels` (96/72 defines "100%"; Q2), the selection/links/keyboard/wheel/scrollbars toggles, cache bytes, device-px caps, and `announcePartChanges`.

### 2.5 PDF engine: OS renderers plus a pure-Dart PDF layer

**Division of labour.** The OS draws pixels. The Dart layer owns structure and content, so features behave identically everywhere and are testable on the host.

**Capability matrix** (in package):

| | Render | Password | Text/search/selection | Links | Outline / labels |
|---|---|---|---|---|---|
| Android | `PdfRenderer` (API 21+) | Dart decrypt (see below) | Dart | Dart | Dart |
| iOS, macOS | CoreGraphics `CGPDFDocument` | Native (`CGPDFDocumentUnlockWithPassword`) | Dart | Dart | Dart |
| Windows | `Windows.Data.Pdf` | Native (`LoadFromStreamAsync(stream, password)`) | Dart | Dart | Dart |
| Web | pdf.js (lazy) | Native in pdf.js | Dart | Dart | Dart |
| Linux | — (Q18) | — | — | — | — |

**Android password handling.** `PdfRenderer` gained password support only in Android 15 (`LoadParams`), and on Android 11–14 only through SDK extension 13. Elsewhere it throws `SecurityException`.
- Use the native password path where it is available.
- Otherwise the Dart layer decrypts and **rewrites** the PDF (all objects decrypted, `/Encrypt` removed, new xref) to a private temp file that `PdfRenderer` opens. The temp file is deleted on close, with a startup sweep for leftovers.

**Render backend contract** (`lib/src/engines/pdf/backend/pdf_backend.dart`; native side generated with **Pigeon**, a dev-only dependency):
- `openDocument(bytes | path, password?) → docId, pageSizes`. Page sizes are cross-checked against the Dart layer.
- `renderTile(docId, page, region(pt), scale, requestId)` → premultiplied RGBA/BGRA bytes and size.
- `cancel(requestId)`, `closeDocument(docId)`, `trimMemory()`.

**Per-platform backends:**
- **Android (Kotlin, `android/`):**
  - Bytes go to a seekable temp file in `cacheDir/office_viewer/` (required by `ParcelFileDescriptor`).
  - **`PdfRenderer` is not thread-safe and allows one open page at a time**, so each document gets a small pool of renderers (default 2) on a bounded executor.
  - Tiles render into a pooled `ARGB_8888` `Bitmap` via `page.render(bitmap, clip, matrix, RENDER_MODE_FOR_DISPLAY)` and are copied out with `copyPixelsToBuffer` (RGBA, premultiplied).
  - The queue is cancellable before start. `OutOfMemoryError` is caught and surfaced as a retryable failure at a lower level.
- **Apple (Swift, `darwin/`, shared by iOS and macOS):**
  - `CGPDFDocument(CGDataProvider(data:))`.
  - Tiles are drawn into a `CGContext` (BGRA, premultiplied-first, little-endian) with translate/scale and `drawPDFPage` on a concurrent queue (max 3).
  - Memory warnings trim the pools.
- **Windows (C++/WinRT, `windows/`, R4):**
  - `PdfDocument::LoadFromStreamAsync`.
  - `PdfPage::RenderToStreamAsync` with `PdfPageRenderOptions{SourceRect, DestinationWidth/Height, BitmapEncoderId = BMP}`, then WIC decodes to BGRA.
- **Web (Dart JS interop, R4):**
  - pdf.js is loaded on demand from `assets/web/pdfjs/` (web-only asset) with its worker.
  - Pages render into an `OffscreenCanvas` with the tile viewport transform, then `createImageBitmap` → `ui_web.createImageFromImageBitmap` (the API pdfrx already uses) gives an `ImageTile`.

**Pure-Dart PDF layer** (`lib/src/engines/pdf/dartpdf/`, runs in the worker isolate, inline on web):
- **Lexer and parser:**
  - Objects, indirect references.
  - Classic xref tables, **xref streams and object streams** (PDF 1.5+), incremental updates (`/Prev` chains), hybrid-reference files.
- **Repair:**
  - Rebuild the xref by scanning for `obj` markers when offsets are broken.
  - If the Dart parse still fails, the document opens in **render-only mode** (native page info; capabilities exclude text/links/outline) instead of failing.
- **Filters** (structure and text only; no image codecs needed):
  - Flate via `archive`'s pure-Dart inflate (web-safe), with PNG/TIFF predictors.
  - LZW, ASCIIHex, ASCII85, RunLength.
- **Security handlers:** Standard handler R2–R4 (RC4 40–128, AES-128 `AESV2`) and R5/R6 (AES-256, SHA-256/384/512 hardened hash).
  - User and owner passwords; password strings are SASLprep-normalised for R6.
  - A wrong password gives `IncorrectPasswordError`.
  - Owner-only (permissions) PDFs open without a prompt.
  - The public-key handler (`/Adobe.PubSec`) and unknown handlers give `EncryptionUnsupportedError`.
  - Crypto uses the same dependencies as OOXML encryption: `crypto` and `pointycastle` AES (Q8).
- **Structure:**
  - Page tree with inherited attributes: MediaBox, CropBox, Rotate, UserUnit.
  - Page labels (`/PageLabels` number tree) → `PartInfo.label`.
  - Named destinations (`/Dests` and the `/Names` name tree).
  - Outline (`/Outlines`, with action `/GoTo` / `/URI` resolution).
  - Link annotations (`/Link` with `/A` or `/Dest`; QuadPoints → rects).
- **Text extraction** (lazy per page; cached):
  - Content-stream interpreter for the text operators (BT/ET, Tf, Tm, Td/TD, T*, Tc, Tw, Tz, TL, Ts, Tj/TJ/'/") and the graphics-state CTM (q/Q, cm).
  - Form XObjects are recursed with a depth limit.
  - **Fonts:**
    - Simple fonts use `/Encoding` and `/Differences`, the standard encodings (Standard/WinAnsi/MacRoman/PDFDoc/Symbol/ZapfDingbats) and the Adobe Glyph List.
    - Type0/CID fonts use `/ToUnicode` CMaps and predefined Identity-H/V. CJK predefined CMaps are a compact subset of Adobe-*-UCS2, to be measured for size.
    - Type3 fonts are supported.
  - **Advance widths:** from `/Widths`, `/W`, `/DW`, embedded-font metrics (hmtx for TrueType/CFF when needed), and the **standard-14 AFM widths** (a small table).
  - **Output:** each glyph's box goes through Tm × CTM into page space, then is rotated and Y-flipped into part points. Glyphs are grouped into lines and fragments by reading order (pdfminer-style heuristics), with direction per fragment, giving `PartText`.
  - If extraction produces nothing (e.g. a scanned PDF), the result is an empty `PartText`.
  - Optional later: fall back to native text APIs (Q23).
- **Writer:** used only for the Android decrypt-rewrite path. It is a full rewrite with object streams expanded, plus a round-trip test.

**Search** uses the core `TextMatcher` (case-fold, NBSP, soft-hyphen, ligatures, whitespace across fragments) over `PartText`.

### 2.6 Office engine: OOXML pipeline plus pure-Dart legacy readers

**Rule:** display lists are **sendable data**. Native `Path`/`Paragraph`/`Image` objects live only in a UI-isolate `PreparedPart` LRU.

| Stage | Where | Output |
|---|---|---|
| Read (inside the worker for `FileSource`) | worker (`runOffUiIsolate`) | bytes |
| Sniff: zip / CFB / text | worker | container kind |
| OOXML: `ZipIndex` (lazy inflate, per-entry guards), guarded XML (depth/element pre-scan), existing parsers | worker | `DocxDocument` / `PptxDocument` / `XlsxWorkbook` IR |
| Legacy: `CfbReader`, then the XLS/DOC/PPT readers (below) | worker | **the same IR types** |
| CSV/TXT readers (P8) | worker | sheet IR / document IR |
| PPTX/XLSX → sendable `SlideContent` / `SheetContent` (`PathData`, `TextBlock`, `ImageRef`, `ChartModel`) | worker | content |
| Needed font families reported → lazy font registration | UI | — |
| DOCX pagination: time-sliced (4 ms, `SchedulerBinding.scheduleTask`), resumable, line-level splits, per-section geometry, PAGE/NUMPAGES (revision bump) | UI | progressive `PageContent` and `PartsUpdate` |
| Prepare part: Path/Paragraph/Image (decoded at target size) | UI, lazy LRU | `PreparedPart` |
| Tile: cull the `GroupOp` tree by bounds, record, `Picture.toImage` | UI / raster | `ImageTile` |

- **Display-list ops:**
  - `GroupOp{transform, clip, opacity, children}`, `FillRectOp`, `PathOp{PathData, PaintSpec}`.
  - `TextOp{TextBlock(paras: [TextPara{text, runs: [StyledRun], style, links: [LinkSpan]}], lineRange)}`.
  - `ImageOp{ImageRef, dst, srcCrop}`, `ChartOp{ChartModel}`.
  - Every op has absolute bounds.
- **`ImageStore`** is per handle (fixes the cross-document image collision): a bounded LRU with target-size decode and EMF/WMF/TIFF placeholders, disposed on close.
- **`XlsxTilePainter`** binary-searches the visible cell range and paints fills, computed gridlines, borders, text with overflow, and charts, for visible cells only. It replaces whole-sheet op lists.
- **Text, links, outline:**
  - Text: per-grapheme boxes via `Paragraph.getGlyphInfoAt` (verified); one fragment per cell for sheets.
  - Links: DOCX `w:hyperlink` (`r:id`/`w:anchor`), PPTX `a:hlinkClick` (run/shape, `hlinksldjump`), XLSX `<hyperlinks>`.
  - Outline: DOCX headings (`outlineLvl`, or the built-in style *name*), PPTX title placeholders, XLSX sheet names.

**Legacy readers** (`lib/src/engines/office/legacy/`), all pure Dart, implemented from the open specs:
- **`CfbReader`** ([MS-CFB], shared with OOXML encryption):
  - 512 and 4,096-byte sectors, FAT/DIFAT/miniFAT chains with loop detection, directory red-black tree flattened.
  - Limits: chain ≤ sector count, ≤ 4,096 entries, stream ≤ file.
- **XLS (BIFF8, [MS-XLS]) → `XlsxWorkbook` IR:**
  - **Globals:** BOF/EOF, BOUNDSHEET8 (hidden state), SST with CONTINUE (rich and phonetic runs skipped), FONT, FORMAT, XF, PALETTE, STYLE, DATEMODE (1904), CODEPAGE, NAME (ignored).
  - **Sheets:** DIMENSIONS, ROW, COLINFO, DEFCOLWIDTH/DEFAULTROWHEIGHT, LABELSST, LABEL, NUMBER, RK, MULRK, BOOLERR, BLANK/MULBLANK (styled empty cells), FORMULA cached results (number / bool / error / string via the following STRING record), MERGECELLS, HLINK, WINDOW2/PANE (gridlines, frozen panes), SCL zoom ignored.
  - **Number formats** reuse the existing `number_format.dart`.
  - **Later (P9):** charts (chart substreams) and pictures (MSODRAWING).
  - **Encryption:** `FILEPASS` gives `PasswordRequiredError`; decryption is RC4/CryptoAPI in P8.
  - BIFF5/7 gives `UnsupportedFormatError('Excel 95 not supported')`.
- **DOC (Word 97–2003, [MS-DOC]) → `DocxDocument` IR:**
  - **FIB** gives the table stream (0Table/1Table), `fComplex`, `fEncrypted` and the CLX location.
  - **Text** comes from the piece table (CLX/PlcPcd), with 8-bit CP1252 vs UTF-16 pieces.
  - **Paragraphs and runs:** PlcBtePapx/PlcBteChpx, then FKPs (PAPX/CHPX), then **sprm decoding**.
    - Character: bold/italic/underline kinds/strike, size, font (`ftc` via SttbfFfn), colour (`ico`/`cv`), highlight, super/subscript.
    - Paragraph: alignment, indents, spacing, line spacing, keep, page-break-before, outline level, list (`ilfo`/`ilvl`).
    - Table: `sprmPFInTable`, `sprmPFTtp`, `sprmTDefTable` cell widths, merges, shading.
  - **Styles:** STSH and style inheritance.
  - **Sections:** PlcfSed/SEPX (page size, margins, header/footer distances, columns recorded for P9).
  - **Lists:** PlfLst/PlfLfo (LSTF/LVL, number formats, start values).
  - **Fields:** 0x13/0x14/0x15 shown as results; HYPERLINK fields become links.
  - **Headers/footers:** PlcfHdd (default/first/even), **footnotes** (PlcffndRef/Txt), **bookmarks** (SttbfBkmk/PlcfBkf/Plcfbkl).
  - **Inline pictures:** `sprmCPicLocation`, then the Data stream PICF, then the OfficeArt BLIP (PNG/JPEG/DIB; EMF/WMF use placeholders).
  - Encrypted (`fEncrypted`) gives `PasswordRequiredError` (decryption in P8). Word 6/95 gives Unsupported.
- **PPT (PowerPoint 97–2003, [MS-PPT] + [MS-ODRAW]) → slide IR (`PptxSlide`/shapes):**
  - **Persist model:** CurrentUser → UserEditAtom chain → PersistDirectoryAtom → DocumentContainer, giving slide size (DocumentAtom), the font collection, and SlideListWithText.
  - **Slides:** SlideContainer, MainMaster/TitleMaster, notes skipped; SlideAtom gives the master link and layout.
  - **Drawing:** OfficeArtDgContainer → SpgrContainer → SpContainer.
    - Shape type → preset geometry mapping.
    - FOPT properties: fill colour/type, line colour/width/dash, rotation, flips.
    - ChildAnchor/ClientAnchor geometry; group transforms.
  - **Text:** ClientTextbox → TextHeaderAtom + TextCharsAtom/TextBytesAtom + StyleTextPropAtom (paragraph/character runs) + TextRulerAtom; master text styles (TxMasterStyleAtom) for inheritance; placeholders via OEPlaceholderAtom.
  - **Pictures:** BLIP store from the Pictures stream.
  - **Hyperlinks:** InteractiveInfo / ExHyperlink.
  - Encryption (CryptSession) gives `PasswordRequiredError` (decryption in P8). PowerPoint 95 gives Unsupported.
- **Parity gate:** on a licensed corpus, each reader's IR must match or exceed today's Office Oxide → OOXML → IR output on text content, table/sheet structure and slide shape count. Office Oxide is a dev-time oracle only, never shipped.

**Fonts** (`lib/src/engines/office/fonts/`):
- **Metric-compatible set:** Arial/Helvetica → *sans*, Times → *serif*, Courier → *mono*, Calibri → Carlito-metric, Cambria → Caladea-metric.
- **Build-time tooling** (`tool/fonts/build_fonts.py`, run by maintainers, output committed): fontTools subset to Latin, Latin-Ext-A/B, Greek, Cyrillic, punctuation and symbols; drop hinting; **rename families** (e.g. "OV Sans", "OV Carlito Metric"). Renaming is required because Liberation reserves "Liberation" (plus "Arimo", "Tinos", "Cousine") and Carlito reserves "Carlito" under OFL 1.1. Record provenance and the OFL text.
- Caladea's licence source must be confirmed: the repo says OFL 1.1, while some mirrors list Apache-2.0.
- **Runtime:**
  - Lazy per-family registration, memoised, of only the families a document needs.
  - Unknown families fall back by name heuristics.
  - Missing glyphs (CJK, Arabic, Devanagari…) use the platform's system fallback fonts.
  - `FontRegistry.custom(...)` lets hosts add fonts.

### 2.7 Encryption (formats other than PDF)
- **Encrypted OOXML** ([MS-OFFCRYPTO], inside CFB):
  - **Standard:** SHA-1, 50,000 rounds, AES-ECB, verifier check.
  - **Agile:** spec hash (usually SHA-512), `spinCount` rounds, AES-CBC, 4,096-byte segments, HMAC integrity. An integrity failure gives `CorruptDocumentError`, not a wrong password.
  - **Extensible and IRM** give `EncryptionUnsupportedError`.
- **Legacy (P8):**
  - XLS `FILEPASS`, DOC `fEncrypted`, PPT CryptSession.
  - RC4 and RC4 CryptoAPI decryption (same crypto dependencies). XOR obfuscation (Excel 95-era) gives Unsupported.
- **Limits:**
  - `spinCount ≤ 10,000,000`; key bits ∈ {128, 192, 256}; salt 16–64 bytes.
  - The declared size must be ≤ the stream size and ≤ `maxUncompressedBytes`.
  - Key derivation runs in a killable isolate that checks for cancellation every 10,000 rounds.
- **VelvetSweatshop** (the default Excel password) is tried silently for xlsx/xls when no password is given (Q9).

### 2.8 Data flows
1. **Open (any format):**
   1. `load(src)` → `Loading`.
   2. `registry.detect` → engine.
   3. In the worker: read → sniff → (decrypt) → parse.
   4. On `FormatMismatchError`, re-dispatch once.
   5. Typed errors map to `Failed` or `PasswordNeeded`.
   6. Success gives `Ready(handle)` → parts stream → viewport fits to the initial zoom.
2. **Open PDF:**
   1. The Dart layer parses structure in the worker; at the same time the native backend opens (bytes/path, plus the password when natively supported).
   2. Page sizes are cross-checked against the backend.
   3. On Android without native password support for an encrypted PDF, the Dart layer decrypts and rewrites → temp file → backend opens it.
   4. If the Dart parse fails, the document opens render-only.
3. **Tile:**
   1. A transform change triggers a visible-set computation.
   2. `TileScheduler` cancels and enqueues.
   3. `handle.renderTile`: Office returns an `ImageTile`; native PDF returns a `PixelTile`, converted to `ui.Image` via `ImageDescriptor.raw` with no per-pixel loops; web PDF returns an `ImageTile`.
   4. `TileCache.put` → repaint.
4. **Search:**
   1. `search.start(q)` cancels the previous search and calls `handle.search(q, startPart: current)` (a stream).
   2. Hits arrive per part; highlights repaint.
   3. `next()` → `reveal`.
   4. DOCX search continues while pages stream in.
5. **Link tap:**
   1. Hit-test → `onLinkTap`.
   2. Default handling: `PartTarget` → `goToTarget`; `NamedTarget` resolves via named destinations or bookmarks (DOCX waits for `partsFinal`); `UriTarget` → host `onExternalLink`.
6. **Password:**
   1. `PasswordRequiredError` → `PasswordNeeded(attempts: 0)` → `passwordBuilder` (the default prompt is built in).
   2. `unlock(pw)` re-opens the remembered source.
   3. `IncorrectPasswordError` → `previousAttemptFailed: true`.
   4. Cancel → `Failed`, with retry available.

---

## 3. Changes, file by file

**N** = new, **M** = modified, **D** = deleted, **MV** = moved (paths are repo-relative).

### 3.1 `office_viewer`: public surface and package files
| File | | Change |
|---|---|---|
| `pubspec.yaml` | M | 0.0.12 (R1), then 0.1.0 (R2). `sdk: ^3.13.0`. Becomes a **plugin**: `flutter.plugin.platforms` android (Kotlin, `pluginClass`), ios + macos (`sharedDarwinSource: true`), windows (R4), web (`fileName`, R4). Dependencies: `meta`, `xml`, `archive`, `crypto`, `pointycastle`. Dev: `pigeon`. Assets: `assets/fonts/`, plus `assets/web/pdfjs/` with `platforms: [web]` |
| `lib/office_viewer.dart` | M | Barrel: API, controller, view, widgets, registry. No engine internals |
| `lib/engine_support.dart`, `lib/testing.dart` | N | Custom-engine helpers; `FakeOfficeEngine` (moved, configurable) |
| `lib/src/api/{engine,handle,parts,tiles,cancellation,text,search,links,outline,open_options}.dart` | N | §2.3 |
| `lib/src/engine.dart`, `lib/src/controller.dart`, `lib/src/view.dart`, `lib/src/view_options.dart`, `lib/src/fake_engine.dart` | D | Replaced or moved |
| `lib/src/errors.dart`, `source.dart`, `format.dart`, `registry.dart`, `viewer_limits.dart` | M | §2.3. The registry gains built-in defaults and `resetToDefaults` |
| `lib/src/io/source_reader{,_io,_web}.dart`, `lib/src/support/{lru,isolate_runner{,_io,_web},text_matcher}.dart` | N | Conditional on `dart.library.js_interop` (web) |
| `lib/src/controller/{document_controller,load_status,zoom,search_controller,selection,viewport_binding,render_caches,view_state}.dart` | N | §2.3 |
| `lib/src/view/office_document_view.dart`, `view_options.dart`, `part_decoration.dart`, `strings.dart` | N | §2.4 |
| `lib/src/view/viewport/{viewport_transform,document_layout,viewport_controller,snapping,gestures,pointer_signals,keyboard,scrollbars}.dart` | N | §2.4 |
| `lib/src/view/tiles/{tile_key,lod,tile_cache,tile_scheduler,thumbnail_cache,tile_layer}.dart` | N | §2.4 (`lod.dart` reuses `clipTileRegionToPart`) |
| `lib/src/view/overlays/{highlight_layer,link_layer,selection_gestures,part_overlay_layer}.dart`, `semantics/document_semantics.dart`, `widgets/{thumbnail,password_prompt,default_states}.dart` | N | §2.4 |
| `lib/src/engines/defaults.dart` | N | Built-in engine list and lazy registration |
| `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `docs/migration-0.1.md` (N), `docs/engine-contract.md` (rewrite), `docs/perf.md`, `docs/size.md` (N) | M | One-package install; support matrix (generated); size budget; migration from the four packages |
| `docs/spike-findings.md`, `docx-pagination.md`, `api-change-proposals.md`, `deviations.md` | M | Fix drift (isolate claim, "layout not wired", `replica/` links, single-handle claim) |

### 3.2 `office_viewer`: PDF engine
| File | | Change |
|---|---|---|
| `lib/src/engines/pdf/pdf_engine.dart`, `pdf_handle.dart` | N | Engine/handle; capabilities; render-only fallback |
| `lib/src/engines/pdf/backend/pdf_backend.dart` | N | Backend interface |
| `lib/src/engines/pdf/backend/native_backend.dart` + `pigeons/pdf_api.dart` (dev) → generated `pdf_api.g.dart`, Kotlin, Swift, C++ | N | Channel |
| `lib/src/engines/pdf/backend/web_backend.dart` | N | pdf.js interop (`dart:js_interop`), lazy loader, `ImageBitmap` → `ui.Image` |
| `lib/src/engines/pdf/dartpdf/{lexer,objects,parser,xref,repair}.dart` | N | Parsing, xref streams, object streams, incremental updates, repair |
| `lib/src/engines/pdf/dartpdf/filters/{flate,lzw,ascii_hex,ascii85,run_length,predictors}.dart` | N | Decoders (no image codecs) |
| `lib/src/engines/pdf/dartpdf/security/{standard_handler,rc4,aes,sasl_prep}.dart` | N | R2–R6 |
| `lib/src/engines/pdf/dartpdf/structure/{page_tree,page_labels,names,outline,annotations}.dart` | N | Structure → `PartInfo`/`OutlineNode`/`PartLink` |
| `lib/src/engines/pdf/dartpdf/text/{interpreter,fonts,encodings,glyph_list,cmap,std14_metrics,layout}.dart` | N | Text extraction → `PartText` |
| `lib/src/engines/pdf/dartpdf/writer/pdf_writer.dart` | N | Decrypt-rewrite |
| `android/build.gradle`, `android/src/main/kotlin/.../{OfficeViewerPlugin,PdfRendererBackend,RendererPool,TileExecutor,TempFiles}.kt` | N | Android backend (min SDK 21; no dependencies beyond the AndroidX annotations) |
| `darwin/office_viewer/Sources/office_viewer/{OfficeViewerPlugin,CGPDFBackend,TileQueue}.swift`, `darwin/office_viewer.podspec`, `darwin/office_viewer/Package.swift` | N | iOS/macOS backend (CocoaPods + SwiftPM) |
| `windows/{CMakeLists.txt,office_viewer_plugin.cpp,win_pdf_backend.cpp}` | N | (R4) WinRT backend |
| `assets/web/pdfjs/{pdf.min.mjs,pdf.worker.min.mjs,LICENSE}` | N | (R4) pdf.js, Apache-2.0; pinned version and provenance |

### 3.3 `office_viewer`: Office engine (code moved from `packages/office_viewer_engine_dart`, plus new work)
| File | | Change |
|---|---|---|
| `lib/src/engines/office/office_engine.dart`, `handles/{docx,pptx,xlsx,handle_base}.dart`, `pipeline/open_pipeline.dart` | N | Engine; worker entry; per-format handles |
| `lib/src/engines/office/container/{sniff,zip_index,cfb_reader}.dart` | N | Containers. R1 ships a directory-only CFB subset in the old Dart engine for the encryption fix |
| `lib/src/engines/office/ooxml/**` | MV + M | `opc/`, `docx/`, `xlsx/`, `pptx/`, `drawing/`, `theme/`, `xml/` moved, with the P1 bug fixes and P3 changes (§4) |
| `lib/src/engines/office/ooxml/docx/{docx_paginator,docx_outline,docx_anchors}.dart` | N | Progressive pagination, headings, bookmarks |
| `lib/src/engines/office/ooxml/xlsx/{xlsx_sheet_index,xlsx_tile_painter}.dart` | N | Replace `xlsx_painter.dart` (D) |
| `lib/src/engines/office/ooxml/charts/{chart_model,chart_painter}.dart` | N / R | Parsed once; painted from the model |
| `lib/src/engines/office/model/{display_list,path_data,text_block,part_content}.dart` | R / N | Sendable display list |
| `lib/src/engines/office/paint/{display_list_painter,tile_renderer,prepared_part,prepared_part_cache,image_store}.dart` | R / N | Lazy prepare, culling, `ImageTile`; `cache.dart` and `drawing/images.dart` (D) |
| `lib/src/engines/office/fonts/font_registry.dart` | M | Lazy per family, renamed families, custom fonts. `font_metrics.dart` (D, dead) |
| `lib/src/engines/office/legacy/xls/{biff_reader,records,sst,xf_styles,xls_to_ir}.dart` | N | XLS → `XlsxWorkbook` |
| `lib/src/engines/office/legacy/doc/{fib,piece_table,fkp,sprm,stsh,sections,lists,fields,hdd,footnotes,bookmarks,pictures,doc_to_ir}.dart` | N | DOC → `DocxDocument` |
| `lib/src/engines/office/legacy/ppt/{records,persist,document,slides,text_atoms,masters,ppt_to_ir}.dart` | N | PPT → slide IR |
| `lib/src/engines/office/legacy/odraw/{records,fopt,blip,shape_types}.dart` | N | OfficeArt (DOC pictures, PPT shapes) |
| `lib/src/engines/office/crypto/{encryption_info,standard,agile,key_derivation,rc4_cryptoapi}.dart` | N | OOXML (P8) and legacy (P8) decryption |
| `lib/src/engines/office/text/{csv_reader,txt_reader,encoding}.dart`, `odf/**` | N | P8 |
| `lib/src/engines/office/limits.dart` | MV + M | All `ResourceLimits` fields enforced, plus `maxSheetCells`, `maxCfbEntries`, `maxSpinCount`, `maxPdfObjects`, `maxContentStreamOps` |
| `assets/fonts/*` | M | Subset, renamed, re-licensed files with `assets/fonts/PROVENANCE.md` and the OFL text |
| `tool/fonts/build_fonts.py` + `tool/fonts/README.md` | N | Reproducible subsetting (maintainer-only, not published) |

### 3.4 Tests, examples, tooling, old packages
| File | | Change |
|---|---|---|
| `test/api/`, `test/controller/`, `test/view/`, `test/goldens/` | N | §6 |
| `test/engines/pdf/**` + `test/fixtures/pdf/**` (+ `PROVENANCE.md`) | N | Parser, xref repair, filters, security R2–R6, structure, links, outline, labels, text (expected JSON), writer round-trip |
| `test/engines/office/**` (moved from the Dart engine's `test/unit`), `test/fixtures/office/**` | MV + N | OOXML, legacy readers, crypto, CFB fuzz, limits, CSV/TXT, ODF |
| `example_app/integration_test/**` | M / N | Device smoke per platform; PDF backend checks (passwords on old/new Android emulators) |
| `test/view_characterization_test.dart` | N (P0) | Deleted after P2 |
| `test/e2e_flows_test.dart`, `e2e/**` | M / D | Remove the duplicate; flows move to `test/controller/` |
| `example/lib/main.dart`, `example/pubspec.yaml` | M | **No engine registration.** Depends only on `office_viewer` |
| `example_app/lib/main.dart`, `example_app/pubspec.yaml` | M | Delete the duplicated chrome; use the built-in prompt, zoom helpers, `supportedExtensions`, prev/next, search bar, outline drawer, thumbnails. Single dependency |
| `example_app/{macos,windows,linux}/` (R4), `example_app/web/` | N / M | Desktop runners (macOS read-only user-selected-file entitlement); web |
| `.github/workflows/ci.yml`, `release-dry-run.yml`, `size-budget.yml` | N | Analyze/format/test (ubuntu); goldens and Apple tests (macOS); Android emulator tests (API 24 and 35) for the PDF backend; `flutter build web\|macos\|windows` (R4); size gate |
| `.fvmrc` | N | Pinned Flutter for CI and scripts |
| `tool/publish.sh` | M | Single package (dry-run and publish); drops engine ordering |
| `tool/publish_pdf_engine.sh` | D | Not needed |
| `tool/check_docs.dart`, `tool/size/measure.sh` | N | Docs drift; size measurement |
| `tool/oracle/` (dev only, `.pubignore`d) | N | Office Oxide and PDFium/pdf.js reference dumps used to produce expected-output JSON for parity tests |
| `packages/office_viewer_engine_{pdf,dart,convert}/` | M → D | R1 patch releases. At R2, final releases whose README points to `office_viewer` 0.1.0, then marked discontinued (replaced by `office_viewer`). The folders are removed from `main` after R2 (git history keeps them) |
| `.pubignore` | M | Exclude `tool/`, `example_app/`, `docs/`, `test/fixtures` large files, and `website/` |

---

## 4. Implementation plan

### 4.1 Phase graph

```
P0 Foundation + spikes ─┬─▶ P1 Correctness ─▶ [R1: patch current 4 packages, non-breaking]
                        └─▶ P2a One package + API freeze (0.1.0-dev.1)
                                 ├─▶ P2b Viewport ────────────────────────────┐
                                 ├─▶ P3 Office pipeline + fonts ─▶ P5 Legacy readers (CFB → XLS → DOC → PPT)
                                 └─▶ P4 PDF: Android/Apple backends + Dart PDF layer ─┤
                                                                              ▼
                                       P2c Integrate, parity + size gates ─▶ [R2: office_viewer 0.1.0, one package]
                                                                              ▼
                     P6 Viewer features ─▶ [R3]   P7 Platforms (macOS, Windows, web) ─▶ [R4]
                     P8 Formats (CSV/TXT → OOXML + legacy encryption → ODF) ─▶ [R5]   P9 Fidelity (continuous)
```

**Rough single-engineer effort:**

| Phase | Effort |
|---|---|
| P0 | 1.5–2 wk (including spikes) |
| P1 | 2–3 wk |
| P2a | 1.5 wk |
| P2b | 4–5 wk |
| P3 | 4–5 wk |
| P4 | 7–9 wk (backends 3–4, Dart PDF layer 5–6, overlapping) |
| P5 | 10–15 wk (CFB 1, XLS 2–3, DOC 3–5, PPT 4–6) |
| P2c | 1.5 wk |
| P6 | 5–7 wk |
| P7 | 3–5 wk |
| P8 | CSV/TXT 1.5, encryption 3, ODF 6–8 wk |

- **Parallelism:** P2b, P3, P4 and P5 can proceed in parallel once the API is frozen (P2a). With 2–3 contributors, R2 is roughly 4–5 months out; with one, roughly 8–10 months.
- **Bridge:** if PPT slips, Q20 allows keeping `office_viewer_engine_convert` as a temporary optional engine.

### 4.2 Phases

**P0 — Foundation and de-risking spikes** (blocks everything)
1. `.fvmrc`; CI (`ci.yml`, `release-dry-run.yml`); fix `publish.sh` toolchain discovery; `sdk: ^3.13.0`.
2. **Size baseline:** measure a blank app vs the current four-package example (Android arm64 AAB download via `bundletool get-size total`; iOS via `flutter build ipa --analyze-size`). Record in `docs/size.md`. Add the `size-budget.yml` gate (warning-only until R2).
3. Characterization widget tests for the *current* view (snap paging, fit-width minimum, centring, horizontal pan only on overflow, sheet culling, `goToPart` animation) → the P2b checklist.
4. Golden harness: tolerant comparator, macOS runner, bundled fonts.
5. Docs drift fixes plus `tool/check_docs.dart`; remove the duplicate e2e file.
6. **Spikes** (throwaway, in `tool/spikes/`), each answering one question with numbers:
   - **(a) Android `PdfRenderer` tile render:** 512² tiles at 3 scales on API 24 and 35 emulators — latency, transfer cost via a Pigeon `Uint8List`, renderer pool of 2.
   - **(b) Apple `CGPDF` tile render** on iOS: latency, memory.
   - **(c) Dart PDF parser** on a 50-file corpus: parse success rate, time, xref-stream handling.
   - **(d) Font subsetting:** output size, glyph coverage report.
   - **(e) BIFF8 reader:** reading SST and cells from the sample XLS.

**P0 done when:**
- CI is green for all packages and `example_app`.
- At least one characterization test per view mode.
- Two goldens.
- Size baseline recorded.
- Each spike has a short results note. Go/no-go thresholds:
  - Android tile p95 < 60 ms at 2× on a mid-range device.
  - Dart parser opens ≥ 95% of the corpus (the rest fall back to render-only).
  - Font set ≤ 1.5 MB compressed.

**P1 — Correctness** (non-breaking, on the *current* four packages; ships R1). Each item gets a regression test that fails before the fix.

*Core and view*
- Overlapping `load()` calls run two opens: serialise and cancel (`lib/src/controller.dart:112-163`).
- The previous handle's close blocks the next open for up to 15 s (`:129-137`).
- Several methods notify after dispose.
- Non-`OfficeError` exceptions lose their type.
- Big non-culled parts mount only a top-left 8×3 tile window (`viewer_limits.dart:59-70`), so big PDF pages paint partially: give the inner scroll views controllers and cull pages.
- The sheet 24-tile row-major cap drops tiles: prioritise by distance from the centre.
- A pinch that ends at the clamp still remounts tiles.
- A failed tile stays blank forever: retry once with backoff.
- The single-handle doc comment is wrong (`engine.dart:83-84`).

*PDF (old engine)*
- Catch `PdfPasswordException` instead of matching on the message.
- A null render after close must not be reported as corrupt.
- Call `pdfrxFlutterInitialize()`.
- Raise the sdk/pdfrx floors.

*Dart engine (old)*
- **DOCX:**
  - Headers/footers never render: `_parseBodyBlocks` requires `w:body` (`docx_parser.dart:302-313`, callers 82/97).
  - Direct paragraph formatting is ignored (`:414`).
  - `fldSimple` is searched under `w:r` (`:511`).
  - `w:u="none"` turns underline on (`docx_xml.dart:30-45`).
  - List `start`/`lvlOverride` are ignored (`:891-895`).
  - `mc:AlternateContent` drawings are dropped (`:469-509`).
  - Calibri/Cambria map to Liberation (`docx_styles.dart:389-412`).
- **PPTX:**
  - The group offset is applied twice (`pptx_layout.dart:45,106,114-134`).
  - The rotation pivot is wrong (`shapes.dart:307-321`).
  - The hidden slide check reads `sldId@show` instead of `p:sld@show` (`pptx_parser.dart:194`).
  - Inheritance is merged twice (`dart_office_engine.dart:258` and `pptx_layout.dart:22-24`).
  - Group recursion is unbounded: enforce `maxGroupNesting`/`maxSlideShapes`.
- **XLSX:**
  - Alignment is applied twice (`xlsx_painter.dart:147,158-165`).
  - Hidden rows/cols are ignored (`xlsx_layout.dart:115-132`).
  - A bogus `dimension` makes the paint range unbounded.
  - Cells without `r` get the wrong column (`xlsx_parser.dart:334-338`).
  - Underline/strike are not painted.
- **Encrypted OOXML** is reported as "legacy" (`encrypted_detector.dart:42-43`): add a directory-only CFB check and return `PasswordRequiredError`.
- **Images:**
  - The image cache is shared across documents.
  - The `TileRenderer` image cache is unbounded with a weak key.
  - `close()` disposes nothing.

*Convert (old)*
- Move `convertToFile` to `Isolate.run`.
- Add `.pubignore` (stop shipping the test dylib and `tool/`).
- Fix the provenance mismatch.
- Use a real test `skip:`.

**P1 done when:**
- Each item has a regression test and CI is green.
- R1 is published (core 0.0.12, pdf 0.0.4, dart 0.1.2, convert 0.1.1).
- Device smoke passes on Android and iOS.

**P2a — One package and API freeze** (breaking; `0.1.0-dev.1`)
- Make `office_viewer` a plugin (Android Kotlin, darwin Swift, empty stubs at first).
- Move the Dart engine code into `lib/src/engines/office/`.
- Add `engines/defaults.dart` (auto-registration).
- Implement the §2.3 API, controller, errors, sources, detection and registry.
- Temporarily adapt the old pdfrx engine *inside* the package behind the new `PdfEngine` interface, so `-dev.1` is usable end to end. It is removed in P2c, once the native backends replace it.
- Migrate both examples to zero registration.

**P2a done when:**
- The API is fully documented.
- Every public type has a test.
- `example/` works with only `office_viewer` in its pubspec.
- The migration guide is drafted.
- `0.1.0-dev.1` is published, if Q12 = yes.

**P2b — Viewport** (in parallel)
- Transform, layout, snapping, gestures, pointer signals, keyboard, scrollbars.
- LOD/cache/scheduler/underlay; `RenderTileLayer`.
- Decoration, builders, scroll modes, per-sheet transforms, re-fit on resize/rotation, reduced motion.
- Port the characterization checklist, then delete the old view.

**P2b done when these tests pass:**
- focal invariance (≤ 0.5 px)
- no-white-flash (0 uncovered slots after a zoom commit once base images are loaded)
- big-page corners and wide-sheet coverage
- cancellation on fast fling
- cache budget and pinning
- `ui.Image` leak balance after dispose
- gesture widget tests (pinch, double-tap at a position, fling/snap, Ctrl+wheel)

**P3 — Office pipeline and fonts** (in parallel)
- Worker `open_pipeline`, `ZipIndex`, guarded parse, sendable display list, `PreparedPartCache`, `ImageStore`.
- DOCX paginator (progressive), `XlsxSheetIndex` + `XlsxTilePainter`, PPTX `SlideContent`, `ChartModel`.
- All limits enforced; `ImageTile` path.
- Font subsetting, renaming and lazy load.

**P3 done when:**
- Opening the 5 MB corpus DOCX/PPTX/XLSX has no UI-isolate task over 16 ms outside font registration (timeline test).
- DOCX emits a non-final `PartsUpdate` first.
- No part is laid out at open.
- Every limit has a breach test.
- The font set meets the P0 size threshold.
- Perf numbers are recorded against these budgets: first tile < 1.5 s, steady tile < 50 ms, RSS growth < 150 MB.

**P4 — PDF engine** (in parallel)
- Android and Apple backends (Pigeon), renderer pool, cancellation, temp files.
- Dart PDF layer: lexer, parser, xref streams/object streams, repair, filters, security R2–R6, structure, page labels, named dests, outline, link annotations, decrypt-rewrite writer.
- Text extraction is built here but surfaced in P6 (search UI); P4 exposes `loadText` behind the capability flag.
- Render-only fallback.
- Remove the temporary pdfrx adapter.

**P4 done when:**
- PDF corpus: Dart structure matches reference dumps (page count/sizes/rotation exact; outline/links/labels match).
- Text extraction recall ≥ 98% of reference characters on the text corpus, with box IoU ≥ 0.8 on 95% of glyphs.
- Password matrix passes on API 24, API 30 (without the extension), API 35 and iOS:
  - user password, owner-only, AES-256, wrong password
  - Android decrypt-rewrite renders pixel-equivalent to the native-password path on API 35 (SSIM ≥ 0.99)
- Tile p95 meets the P0 threshold.
- No pdfrx anywhere in the dependency graph.

**P5 — Legacy readers** (in parallel after P3's IR changes; order CFB → XLS → DOC → PPT)
- Implement §2.6 readers with limits and typed errors.
- Use the dev-only Office Oxide oracle for parity reports.

**P5 done when:** the parity gate passes for each format on the licensed corpus:
- text content ≥ 99% character match
- sheet cell values and number formats match
- table/merge structure matches
- slide shape and text box counts are within 2%

Also: encrypted legacy files give `PasswordRequiredError`, Excel 95/Word 6/PowerPoint 95 give `UnsupportedFormatError`, and CFB fuzzing runs for 10 minutes in CI nightly without crashes.

**P2c — Integrate and release R2**
- Wire everything together.
- Run the size gate in enforcing mode (≤ 3 MB Android arm64 download, ≤ 4 MB iOS).
- Parity smoke versus R1 on all bundled samples.
- Prereleases `-dev.N` → `0.1.0`.
- Final discontinued releases of the three engine packages.
- GitHub release `v0.1.0` with the migration guide.

**P2c done when:**
- R2 is on pub.dev.
- Old packages are marked discontinued with a pointer to `office_viewer`.
- `example/` and `example_app/` have a single dependency and no registration code.
- Device smoke passes on Android (API 24, 35) and iOS.
- The size gate is green.

**P6 — Viewer features** (R3, additive)
1. Search (PDF via the Dart layer; DOCX/PPTX/XLSX/legacy via the Office text extractor).
2. Links (all formats; scheme allow-list).
3. Outline.
4. Thumbnails and the optional strip.
5. Selection and copy (honouring the PDF copy-permission bit; Q19).
6. Semantics and announcements.
7. Full exercise of the zoom/navigation/password helpers.

**P6 done when:** each feature × format has an acceptance test, semantics tests pass, and `example_app` demonstrates every feature.

**P7 — Platforms** (R4)
- macOS: shared darwin backend; mouse/keyboard polish; entitlements.
- Windows: C++/WinRT backend; CI build.
- Web:
  - pdf.js backend (web-only assets, lazy).
  - The Office engine runs inline with yields.
  - `FileSource` is rejected with guidance.
  - CI `flutter build web`.
- Linux: Office formats only; PDF gives `EngineUnavailableError` (Q18).

**P7 done when:**
- CI builds `example_app` for every platform.
- Web (Chrome) and macOS integration smoke opens and searches a PDF and a DOCX.
- Windows smoke passes.
- The size gate shows web PDF assets don't appear in mobile builds.

**P8 — Formats** (R5, additive)
- **CSV:** encoding detection (BOM / UTF-16 / UTF-8 / Windows-1252), delimiter sniffing, RFC 4180, ragged rows, caps.
- **TXT:** encoding detection, NUL rejection, long-line wrap via the paginator.
- **Encrypted OOXML:** Standard + Agile.
- **Legacy RC4/CryptoAPI** decryption (XLS/DOC/PPT).
- **ODF:** ODT → document IR, ODS → sheet IR (clamp `number-*-repeated`), ODP → slide IR.

**P8 done when:**
- Fixtures open.
- Wrong password gives `IncorrectPasswordError`; IRM gives `EncryptionUnsupportedError`.
- The ODF basic corpus renders.

**P9 — Fidelity** (continuous)

| Format | Backlog |
|---|---|
| DOCX | Multi-section page sizes, tab stops/leaders, float wrap, `w:cols`, first/even headers, footnotes per page, endnotes, text boxes, table borders/vertical alignment, nested tables, bidi |
| XLSX | Frozen panes as sticky regions (`PartInfo.stickyRows/Cols` + viewport pinning), conditional formatting subset, `showGridLines`, optional row/column headers, rotation/indent, pictures, wrapped rows |
| PPTX | Expanded presets, custom geometry, connectors, real gradients, picture/pattern fills, `p:style`, `bodyPr` (insets/anchor/autofit), spacing, master decorations, table merges, `a:fld` |
| Charts | Horizontal/stacked/percent, area, scatter, doughnut, combo, series colours, axis formats |
| Legacy | XLS charts and pictures, DOC floating shapes and text boxes, PPT gradients and tables |

The SSIM scoreboard per fixture fails CI on regression.

### 4.3 Release mapping

| Release | What ships | Packages |
|---|---|---|
| **R1** | Fixes (P1), non-breaking | `office_viewer` 0.0.12, `_engine_pdf` 0.0.4, `_engine_dart` 0.1.2, `_engine_convert` 0.1.1 |
| **R2** | One package: new API and viewport, Office pipeline, native PDF and Dart PDF layer, pure-Dart legacy readers; Android and iOS; size gate | `office_viewer` **0.1.0**. The three engine packages get final releases and are marked **discontinued** |
| **R3** | Search, links, outline, thumbnails, selection, semantics | `office_viewer` 0.1.x |
| **R4** | macOS, Windows, web (Linux Office-only) | `office_viewer` 0.1.x |
| **R5** | CSV/TXT, encrypted OOXML and legacy, ODF | `office_viewer` 0.1.x / 0.2.0 if the API changes |

---

## 5. Edge cases and failure scenarios

**Input and loading**

| Case | Handling | Phase |
|---|---|---|
| 0-byte file / empty bytes | `CorruptDocumentError('empty')` before dispatch | P2a |
| Unknown or wrong extension | Head-byte detection wins (PDF named .docx → PDF) | P2a |
| CFB with `.docx` extension (encrypted OOXML) vs. CFB legacy mislabelled | CFB directory sniff → password flow or `FormatMismatchError` → re-dispatch once | P1/P2a |
| Missing file / permission denied | `CorruptDocumentError('File not found')` / `EngineUnavailableError('Permission denied')`, cause kept | P2a |
| `content://` / security-scoped URL passed as a path | Documented unsupported; host passes bytes or a copied file; the error names the cause | P2a |
| File > `maxBytes` | `ResourceLimitError(maxBytes)` from a length check before a full read | P2a |
| Zip bombs, huge entries, deep XML, element floods | Per-entry guards before inflating; guarded XML pre-scan | P3 |
| Bogus XLSX `dimension`; PPTX group nesting / shape floods | Clamped / limits enforced | P1 |
| 10,000-page PDF | Prefix-sum layout; lazy text/links per page; page tree walked iteratively | P2b/P4 |
| Zero/NaN part size | Clamp to 1 pt, warn | P2a |
| EMF/WMF/TIFF images in Office files | Placeholder box | P3 |

**PDF-specific**

| Case | Handling | Phase |
|---|---|---|
| Broken xref / wrong offsets | Dart repair scan; if it still fails → **render-only mode** (native page info; text/links/outline disabled; `capabilities` reflects it) | P4 |
| Linearised, incremental-update, hybrid-xref files | Supported by the parser; tested | P4 |
| Dart page count ≠ native page count | Trust the native count for rendering; disable features for unmatched pages; log | P4 |
| User password / owner-only / AES-256 R6 | Native unlock where available, Dart decrypt-rewrite on Android otherwise; owner-only opens without prompt | P4 |
| Public-key security (`/Adobe.PubSec`) or unknown handler | `EncryptionUnsupportedError` | P4 |
| Wrong password | `IncorrectPasswordError` (from the Dart verifier before the native open) | P4 |
| XFA-only forms | Render whatever static content the OS renderer shows; documented | P4 |
| Scanned (image-only) PDF | Empty `PartText`; search reports 0 hits for that page | P6 |
| Type3 fonts, missing ToUnicode, custom encodings | Glyph-name → AGL; unmappable glyphs become U+FFFD (excluded from search); boxes kept for selection | P4 |
| Rotated pages (90/180/270), non-zero MediaBox origin, UserUnit | Normalised into part points; tested against reference boxes | P4 |
| Android `PdfRenderer`: one page at a time, not thread-safe, needs a seekable fd | Per-document renderer pool on a bounded executor; bytes → private temp file; files deleted on close + startup sweep | P4 |
| Android `Bitmap` OOM | Caught → retry at a lower LOD; tile negative-cache backoff | P4 |
| iOS memory warning | Trim renderer contexts and the tile cache | P4 |
| Very large page sizes (A0, architectural) | Tile-only rendering; LOD cap; never a full-page bitmap | P2b/P4 |
| Web: pdf.js assets blocked (CSP) or fail to load | `EngineUnavailableError` with the asset URL | P7 |
| Linux PDF | `EngineUnavailableError('PDF rendering is not available on Linux')` (Q18) | P7 |

**Legacy Office**

| Case | Handling | Phase |
|---|---|---|
| Excel 95 (BIFF5/7), Word 6/95, PowerPoint 95 | `UnsupportedFormatError` naming the version | P5 |
| Fast-saved/complex DOC (`fComplex`, many pieces) | Piece table handles it | P5 |
| Corrupt FAT/DIFAT chain, cycles, out-of-range sectors | `CorruptDocumentError`; fuzzed | P5 |
| Huge SST / many records / huge cells | `maxSheetCells`, record-length caps | P5 |
| Encrypted XLS/DOC/PPT | `PasswordRequiredError` (decrypted in P8); XOR obfuscation → Unsupported | P5/P8 |
| OLE embedded objects, charts in XLS/PPT | Placeholder (P9 for charts) | P5 |
| Unknown sprms / records | Skipped by length; counted in warnings | P5 |
| Code pages (CODEPAGE record, 8-bit pieces) | CP1252 default; CODEPAGE table for common code pages | P5 |

**Passwords (general)**

| Case | Handling |
|---|---|
| Empty-string password | Treated as an attempt |
| User cancels the prompt | `Failed(PasswordRequiredError)` with retry |
| Password in logs | Redacted in `OpenOptions.toString`; never stored after the attempt |
| Huge `spinCount` | Capped; cancellable derivation isolate |

**Concurrency and lifecycle**

| Case | Handling |
|---|---|
| Rapid successive `load()` | Previous load cancelled; superseded handles closed |
| `dispose()` mid-load / mid-render | Cancel all; late results disposed; native documents closed; temp files removed |
| Tile result after handle change | Dropped (the TileKey includes the doc id) |
| Close while native renders are in flight | Native queue drained or cancelled; results ignored; no crash on closed `docId` |
| Search while DOCX parts stream | Continues on arrival; complete when `partsFinal` |
| `goToPart` beyond the paginated count | Queued, resolved on arrival, clamped on final |
| Two views on one controller | Asserted |
| View remount | Caches survive (owned by the controller); transform restored |
| App backgrounded / memory pressure | Trim tile cache, prepared parts, image store, native pools |
| Multiple open documents (tabs, thumbnails) | Supported; native doc ids are independent |
| Hot restart | `resetToDefaults()`; instantiable registries for tests |

**Viewing, text and accessibility**

| Case | Handling |
|---|---|
| Rotation / resize | Re-fit in fit modes, else keep the anchor |
| Pinch beyond the limits | Rubber-band then clamp; no tile remount when clamped |
| Reduced motion | No animations |
| Invalid view options (min > max) | Assert in debug, clamp in release |
| RTL, CJK, emoji clusters, ligatures, soft hyphens, NBSP, Turkish dotted/dotless i | Grapheme boxes; `TextMatcher` normalisation and offset map; locale-independent folding |
| Empty query / regex characters / thousands of hits | No search / literal / cap 10,000 with `isTruncated` |
| Dangerous link schemes; links to missing targets | Blocked / no-op with a debug log |
| Screen reader on | Debounced announcements; per-paragraph nodes after text loads |
| PDF "no copy" permission | Copy disabled when the flag is set (Q19); selection highlight still works |
| Clipboard on web | Inside a user gesture; failures surfaced via callback |

**Platform, offline and permissions**

| Case | Handling |
|---|---|
| Offline | All processing is local. Web: pdf.js is served same-origin (cached by the PWA service worker). CanvasKit fallback fonts for missing glyphs come from a CDN, so CJK may show boxes offline on web (documented; optional bundled fallback font, Q10) |
| No isolates on web | Inline pipeline with yields; documented jank for huge files |
| macOS sandbox | Read-only user-selected-files entitlement in `example_app` |
| Android/iOS storage permissions | Host-owned (pickers); our temp files live in the app cache directory, which needs no permission |
| Low-memory devices | Smaller mobile defaults; trim on pressure |
| High-DPR (3×+) | LOD caps per part kind; budget-driven level drop |

**Text formats (P8)**

| Case | Handling |
|---|---|
| CSV BOM / UTF-16 / invalid UTF-8 | Detection, falling back to Windows-1252 |
| Quoted newlines, ragged rows, single column | RFC 4180 parser; blanks for missing cells |
| Huge CSV | Truncate at `maxSheetCells` with a visible notice (Q17) |
| `=` formulas in CSV | Displayed literally |
| TXT with NUL/binary | `UnsupportedFormatError('binary data')` |
| One 10 MB line | Hard-wrapped; chunked text extraction |
| ODS repeated columns/rows | Clamped to the used extent |

---

## 6. Testing

### 6.1 Strategy

| Kind | What it covers |
|---|---|
| Unit (pure Dart, host) | API models, detection, `TextMatcher`, viewport math, layout, snapping, LOD, cache, scheduler. Office parsers, paginator, sheet index. **Dart PDF layer:** lexer, xref, repair, filters, security R2–R6 known-answer vectors, structure, labels, outline, links, text extraction vs expected JSON, writer round-trip. **Legacy readers** vs oracle JSON. CFB, crypto, CSV/TXT, ODF |
| Widget | Gestures (multi-pointer `TestGesture`), wheel, keyboard, semantics, builders, password flow |
| Golden | Viewport via `FakeOfficeEngine`; Office engine corpus; macOS CI with bundled fonts and a tolerant comparator |
| Integration (device/emulator/desktop/web) | `example_app/integration_test` per platform. **PDF backend matrix:** Android API 24 and 35 emulators, iOS simulator, macOS, Windows, Chrome |
| Performance | Timeline UI-isolate budget test; open / first-tile / steady-tile benchmarks; native tile latency (p50/p95); `ui.Image` and native-handle leak balance |
| Size | `size-budget.yml`: blank app vs app + `office_viewer`; per-platform report; fails over budget |
| Fuzz | CFB reader, zip index, PDF lexer/xref, BIFF/DOC/PPT record walkers, XML guards. Deterministic seeds in CI plus nightly runs |
| Oracle tooling (dev only) | `tool/oracle` dumps reference structure and text from PDFium/pdf.js and Office Oxide → committed expected JSON. Never shipped |

### 6.2 Per phase

**P0**
- Unit/widget: characterization tests; golden smoke; docs check; size baseline.
- Spikes: results notes with numbers.
- Manual: CI runs on a PR, and a broken analyze fails it.

**P1**
- Unit: one regression test per listed bug.
  - DOCX: header/footer, direct `jc`, `fldSimple` PAGE, `w:u none`, list start, AlternateContent image.
  - PPTX: rotated group, hidden slide.
  - XLSX: centred/right cells, hidden row/col, bogus dimension, cells without `r`.
  - Encrypted `.docx` → `PasswordRequiredError`.
  - Two decks sharing an image path render different images.
  - 65-level group nesting → `ResourceLimitError`.
  - Controller: overlapping loads open once; dispose mid-load does not throw.
  - Large page: all tiles requested.
- Manual (Android and iOS): each sample; pinch to max and release with no flash; A0 PDF lower-right visible; wide sheet at fit-width; encrypted docx prompts; DOC opens without UI freeze.

**P2a**
- Unit: every public type; detection matrix (extension × head); registry defaults, precedence and `resetToDefaults`; error hierarchy; cancellation; password redaction; controller transitions and the unlock flow.
- Manual: `example/` with **zero registration code** opens every sample on Android and iOS.

**P2b**
- Unit:
  - Focal invariance property test.
  - `StripLayout.append` never shifts existing parts.
  - Snap matrix; LOD choice; far-corner visible ranges.
  - Cache budget, pinning and evict-dispose; scheduler ordering and cancellation.
- Widget: pinch, double-tap at a position, fling/snap per mode, Ctrl+wheel, keyboard, scrollbars, builders, reduced motion, no-flash counter, leak balance.
- Golden: decoration, underlay, modes at fit and 300%.
- Manual (phone, tablet): pinch feel vs native apps; 500-page fling; sheet 2D pan; TalkBack/VoiceOver doesn't trap focus.

**P3**
- Unit: sendable pipeline round trip; paginator progressive updates, line splits and `NUMPAGES` revision; tile painter visible-only; `ImageStore` per handle; limits; chart parse-once; font lazy-load memoisation; renamed font families resolve.
- Performance: timeline < 16 ms; benchmarks recorded.
- Golden: Office corpus at least as good as R1 (diffs reviewed).
- Manual: 5 MB DOCX on a mid-range Android — first page appears early, scroll stays smooth during pagination.

**P4**
- Unit (host):
  - Parser and repair corpus.
  - Filters; security R2/R3/R4/R5/R6 known-answer vectors; wrong password; owner-only.
  - Page tree inheritance; labels; named destinations; outline; links (QuadPoints, rotated pages).
  - Text: expected JSON for Latin, CJK (ToUnicode), Type3, rotated, multi-column; recall and IoU thresholds.
  - Writer round-trip (re-parse equals the decrypted object graph).
- Integration:
  - Android API 24, 30 and 35 emulators: render, cancellation, pool, temp-file cleanup, the password matrix; decrypt-rewrite vs native SSIM on API 35.
  - iOS simulator: render, password, memory warning.
- Manual: 300-page PDF fast fling on a low-end Android (Go edition class); password PDFs on an Android 9 device; iPhone large PDF.

**P5**
- Unit:
  - CFB reader (sector sizes, mini stream, cycles).
  - XLS records (RK/MULRK decoding, SST with CONTINUE, XF/FONT/FORMAT, merges, HLINK, PANE).
  - DOC (FIB variants, piece table 8-bit/UTF-16, sprm decoding table, PAPX/CHPX, tables, lists, fields, headers, footnotes, bookmarks, pictures).
  - PPT (persist chain, slide list, OfficeArt shapes, text atoms, master styles, pictures, hyperlinks).
  - Oracle parity JSON per corpus file; fuzzing.
- Golden: legacy sample renders.
- Manual: real-world legacy files from users (anonymised), opened side by side with R1 Office Oxide output.

**P2c**
- Integration: device smoke (Android API 24 and 35, iOS) against `-dev.N`; publish dry-run; size gate enforcing.
- Manual: YChat migration trial with `docs/migration-0.1.md`; a new-project quick start that adds one package with no setup and must open all formats.

**P6**
- Unit/widget:
  - Search per format (PDF rotated coordinates, DOCX multi-run, PPTX, XLSX cell, legacy).
  - Normalisation, hit cap, streaming.
  - Links per format, scheme blocking.
  - Outline (PDF tree, DOCX localised heading names, PPTX titles).
  - Selection (word, paragraph, cross-part, copy); copy permission.
  - Semantics labels, actions and announcements; thumbnails priority and cache.
- Golden: highlights and selection.
- Manual: search a 300-page PDF at 400% (highlight alignment); tap a TOC link; copy from PPTX; VoiceOver reads a page.

**P7**
- Integration: macOS, Chrome and Windows smoke (open, search, zoom); Linux Office smoke; size gate proves no pdf.js in mobile builds.
- Manual: web drag-drop bytes; offline reload; Ctrl+wheel; macOS trackpad pinch; Windows high-DPI.

**P8**
- Unit: CSV encodings, delimiters, quoting, caps; TXT NUL and long lines; OOXML Standard/Agile vectors, wrong password, integrity failure, IRM; legacy RC4/CryptoAPI vectors; ODF parsers and repeat clamps.
- Manual: password files from Office 365 and LibreOffice; Excel `;` CSV; Google Sheets UTF-8 CSV.

**P9**
- SSIM scoreboard per fixture; monthly review against Office renders.

---

## 7. Risks and open questions

### 7.1 Risks
| # | Risk | Mitigation |
|---|---|---|
| R1 | **Dart PDF text extraction accuracy** (font encodings, CMaps, Type3, reading order) is lower than PDFium's mature extractor | Large expected-JSON corpus with recall/IoU gates; U+FFFD handling; optional native-text fallback (Q23) |
| R2 | **Legacy binary formats are large specs**: PPT and DOC schedules may slip | Spec-driven readers, oracle parity gate, XLS first; Q20 bridge keeps Office Oxide as an optional temporary engine if PPT slips |
| R3 | **Android `PdfRenderer` quirks**: one page at a time, not thread-safe, needs an fd, OEM variations on old versions | Renderer pool, bounded executor, temp files with cleanup; emulator matrix (API 24/30/35) plus a real low-end device in manual QA |
| R4 | **Rendering differs by platform** (Apple CoreGraphics vs PDFium inside Android/Windows), so pixels won't match across platforms | Accepted; goldens per platform; fidelity issues triaged per backend |
| R5 | **Decrypt-rewrite correctness** (object streams, incremental updates, odd encryption dictionaries) | Writer round-trip tests; SSIM vs native password render on API 35; fall back to `PasswordRequiredError` with the message "this PDF can't be unlocked on this Android version" if the rewrite fails |
| R6 | **Viewport rewrite** (~3k lines) regresses gesture feel | Characterization checklist first; `-dev` prereleases; manual device passes |
| R7 | `dart:ui` is root-isolate-only, so DOCX pagination stays on the UI thread | 4 ms time-slicing; first page early; jump-to-page waits |
| R8 | **Size budget creep** (fonts, CMap data, Dart code) | CI gate from P0 (warn) and R2 (enforce); CJK CMap data subset or lazy; tree-shaking audit |
| R9 | **Font licensing:** subsetting under OFL Reserved Font Names requires renaming; Caladea's licence source is ambiguous | Rename families; keep OFL text and provenance; confirm Caladea's licence upstream before shipping |
| R10 | **Windows C++/WinRT plugin build complexity** | Deferred to R4; CI Windows runner; WinRT kept to one file |
| R11 | **Web:** pdf.js integration and version churn, CSP, inline-parse jank, offline CJK fonts | Pinned pdf.js, same-origin assets, documented limits |
| R12 | Discontinuing three packages breaks downstream pins | R1 first; migration guide; discontinued notices point to the one package; old versions keep working with core 0.0.x |
| R13 | Using GPL/AGPL code by accident (e.g. copying from AGPL PDF libraries) | Clean-room from the specs; contributors acknowledge in CONTRIBUTING; dependency licence check in CI |

### 7.2 Decisions needed before work starts (recommendation first)
| # | Question | Recommendation | Alternatives |
|---|---|---|---|
| Q1 | Default scroll modes | Pages continuous vertical, slides paged vertical, sheets single part | Everything paged vertical (today's feel) |
| Q2 | What "100%" means | 96/72 logical px per pt (Word/browser), configurable | 1 pt = 1 logical px |
| Q3 | Min / initial zoom | Min fit page; initial fit width capped at 150%; sheets 100% | Min fit width (today) |
| Q5 | Built-in chrome scope | APIs plus default builders, password prompt and `OfficeThumbnail`; search bar and thumbnail strip as optional widgets | APIs only |
| Q6 | External links | Host supplies `onExternalLink` (no `url_launcher` dependency, keeps it light) | Depend on `url_launcher` |
| Q7 | Text selection | Own selection model and overlays | `SelectionArea` integration |
| Q8 | Crypto dependencies (PDF, OOXML, legacy) | `crypto` (BSD-3) + `pointycastle` AES only (MIT) | pointycastle only; hand-rolled AES (not advised) |
| Q9 | Auto-try "VelvetSweatshop" for Excel | Yes for xls/xlsx | Never |
| Q10 | Font coverage | Subset Latin/Greek/Cyrillic (renamed); system fallback for other scripts; no bundled CJK | Bundle a Noto CJK subset (+several MB) |
| Q12 | Prereleases | Publish `0.1.0-dev.N` before R2 | Local testing only |
| Q13 | Web Office parsing | Inline with yields for 0.1 | Web-worker build now |
| Q14 | ODF in this roadmap | Yes, last (P8), ODT first | Defer |
| Q15 | Product scope wording | Search, links, selection now in scope; print/edit/annotate out | — |
| Q16 | Ship R1 first | Yes | Fold into R2 |
| Q17 | Huge CSV | Truncate at `maxSheetCells` with a notice | Fail with `ResourceLimitError` |
| Q18 | **Linux PDF** | Unsupported in-package (clear error); document a custom-engine hook | Later optional add-on package with PDFium for Linux only |
| Q19 | Honour the PDF "no copy" permission | Yes (disable copy, keep highlight) | Ignore permissions (viewer-only) |
| Q20 | **R2 gate for legacy** | Wait until all three pure-Dart readers pass parity, so R2 has no regressions | Ship R2 with XLS+DOC and keep `office_viewer_engine_convert` 0.2 as a temporary optional engine for PPT |
| Q21 | Old engine packages | Mark discontinued (replaced by `office_viewer`); no shims | Publish shim versions re-exporting deprecated typedefs |
| Q22 | Android `minSdk` | Keep 21 | Raise to 24 (simplifies the emulator matrix and the Bitmap/fd APIs slightly) |
| Q23 | Native text fallback | Not in R2; add later if corpus recall < 98% (PDFKit text on Apple, `PdfRenderer` text on API 35) | Use native text wherever available from the start |
| Q24 | Size budget numbers | ≤ 3 MB Android arm64 download, ≤ 4 MB iOS, web PDF assets lazy | Different targets |

---

## Verification
- **Every phase:**

  ```bash
  flutter pub get && flutter analyze && flutter test
  ```

  Plus goldens on macOS CI, `tool/check_docs.dart`, and the size report.
- **R1:** CI green; `example_app` device smoke (`flutter test integration_test/viewer_smoke_test.dart -d <device>`) on Android and iOS; manual P1 scenarios.
- **R2:**
  - `./tool/publish.sh --dry-run`, then `0.1.0-dev.N` on pub.
  - A brand-new Flutter app with `flutter pub add office_viewer` only (no registration, no setup) opens PDF, DOCX, XLSX, PPTX, DOC, XLS and PPT, including a password PDF on Android API 24 and API 35 emulators and on iOS.
  - The size gate is ≤ budget.
  - Focal, no-flash, leak and timeline tests are green.
  - PDF and legacy parity gates are green.
  - Perf numbers in `docs/perf.md` are within budget.
- **R3–R5:** feature × format acceptance tests; macOS/web/Windows smoke in CI; fixtures with provenance for each new format.

## After approval
- Publish this plan as a page (Artifact) for review and sharing.
- **No code changes** are part of this request. Implementation starts only on a later go-ahead, beginning with P0, whose de-risking spikes validate the OS-renderer and pure-Dart assumptions with real numbers before the big phases begin.
