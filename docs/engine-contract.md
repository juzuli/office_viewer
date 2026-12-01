# Engine contract (0.1)

How `office_viewer` talks to engines, and what an engine author may rely on.
Derived from `lib/src/api/*`, `lib/src/registry.dart` and the built-in engines
in `lib/src/engines/`. The design is in [roadmap-0.1.md](roadmap-0.1.md) §2.3;
the list of deviations from it is in [Deviations from the roadmap](#deviations-from-the-roadmap).

Import `package:office_viewer/office_viewer.dart` for the types and
`package:office_viewer/engine_support.dart` for the helpers. Host tests use
`package:office_viewer/testing.dart`.

## Principles

1. **Extend, don't implement.** `OfficeEngine` and `OfficeDocumentHandle` are
   `abstract class`es with defaults. Later 0.1.x releases add members with
   defaults, so subclasses keep compiling; classes that `implements` them
   (host tests may) must add the new members.
2. **Capabilities, not types.** The controller looks at
   `handle.capabilities`, never at the concrete class.
3. **One coordinate space: part points.** 1/72 inch, top-left origin, after
   the part's rotation. Used for sizes, tile regions, text boxes, links, hits
   and outline targets.
4. **Ownership transfers.** A `RenderedTile` returned by `renderTile` belongs
   to the caller, who disposes it.
5. **No `dart:io`, no `switch` on `DocumentSource` in engines.** Use
   `readSourceBytes` / `readSourceHead` (web-safe, typed errors, `maxBytes`).

## `OfficeEngine`

```dart
abstract class OfficeEngine {
  String get id;                       // stable, short: 'pdf', 'office'
  Set<OfficeFormat> get formats;
  bool get isAvailable => true;        // false: skipped by the registry
  bool supports(OfficeFormat f) => isAvailable && formats.contains(f);
  Future<void> warmUp() async {}
  Future<OfficeDocumentHandle> open(DocumentSource source,
      {OpenOptions options = const OpenOptions()});
}
```

`open` throws a subtype of `OfficeError`, or `OperationCancelledException`
when `options.cancel` fires. Throw `FormatMismatchError(actual: ...)` when the
content turns out to be another format: the registry re-dispatches **once** to
an engine that supports it. Anything else an engine throws is wrapped by the
registry in `UnexpectedEngineError` (keeping the cause and stack), so engines
need not catch everything.

Engines do not keep the password: `OpenOptions.password` is for the attempt
only, and `OpenOptions.toString()` redacts it. Report progress with
`options.onProgress?.call(fraction)` when you can.

## `OfficeDocumentHandle`

```dart
abstract class OfficeDocumentHandle {
  OfficeFormat get format;
  Set<OfficeCapability> get capabilities => const {};
  List<PartInfo> get parts;
  bool get partsFinal => true;
  int? get estimatedPartCount => null;
  Stream<PartsUpdate> get partsUpdates => const Stream.empty();
  int get maxConcurrentRenders => 2;
  Future<RenderedTile> renderTile(TileRequest r, {CancellationToken? cancel});
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async => null;
  Stream<SearchHit> search(SearchQuery q, {int startPart = 0, CancellationToken? cancel});
  Future<List<PartLink>> loadLinks(int part) async => const [];
  Future<List<OutlineNode>> loadOutline() async => const [];
  Future<PartTarget?> resolveNamedTarget(String name) async => null;
  bool get canCopyText => true;        // false: the viewer disables copy (selection and highlight stay)
  void trimMemory({bool aggressive = false}) {}
  bool get isClosed;
  Future<void> close();                // idempotent
}
enum OfficeCapability { text, links, outline, progressiveParts, cancellation, renderPriority }
```

- `parts` is known after `open`. A progressive engine (DOCX still paginating)
  sets `partsFinal` false and publishes `PartsUpdate`s: parts are only
  appended, or have their `revision` bumped. The **last** update has
  `isFinal: true`. Use a broadcast stream.
- Advertise a capability only when the matching method works:
  `text` for `loadText` (and so search), `links`, `outline`,
  `progressiveParts`, `cancellation` (renders and `loadText` honour the
  token), `renderPriority` (`TileRequest.priority` is acted on).
- `search` defaults to `defaultSearch`, which runs the shared `TextMatcher`
  over `loadText`. Override it only for a faster index. For a handle that
  is still gaining parts (`partsFinal == false`) the default searches from
  `startPart` to the end **as parts arrive**, waits on `partsUpdates` until the
  document is final, and only then wraps to the parts before `startPart`; the
  stream ends once every part was searched.
- `canCopyText` is how a document forbids copying (the PDF no-copy
  permission): the viewer still highlights and selects but copy is disabled.
- `close` is idempotent, disposes every `ui` object, native handle and temp
  file, and may run while a newer handle is already in use (the controller
  closes the replaced handle in the background). A late `renderTile` after
  close may return a benign empty tile or throw; it must not crash.
- Several handles may be open at once (tabs, thumbnails). Do not keep global
  per-document state.

## Parts, tiles, requests

```dart
final class PartInfo { int index; PartKind kind; Size size; String? name; String? label; int revision; }
final class PartsUpdate { List<PartInfo> parts; bool isFinal; Set<int> changed; }

final class TileRequest {
  int partIndex; Rect region;       // part points
  double scale;                     // pixels per point
  int partRevision; TilePriority priority; bool background;
}
sealed class RenderedTile { int width, height; int get byteSize; void dispose(); }
final class ImageTile extends RenderedTile { ui.Image image; }
final class PixelTile extends RenderedTile {
  Uint8List pixels; TilePixelFormat format;   // rgba8888 | bgra8888, premultiplied
  int rowBytes; Future<ui.Image> toImage();   // ImageDescriptor.raw, no per-pixel loops
}
```

- `PartInfo.size` is in points; sheets may be huge, hence tiles. Clamp zero
  or NaN sizes to 1 pt.
- `TileRequest` equality is part, region, scale and revision: priority and
  `background` are scheduling hints and do not change the pixels.
- Return an `ImageTile` when you already hold a `ui.Image`, a `PixelTile` when
  you have raw bytes (native backends). Return premultiplied alpha. The view
  uploads `PixelTile`s with `ImageDescriptor.raw` and takes ownership of
  `ImageTile` images.
- A tile may be smaller than `region * scale` (engine caps); size it by its own
  `width`/`height`. `clipTileRegionToPart` clips a region to the part.
- Honour `cancel`: throw `OperationCancelledException` when it fires. Dropping
  a cancelled tile's result is always allowed.

## Text, links, outline

- `PartText`: `text` in reading order (paragraphs separated by `\n`) plus
  `TextFragment`s (`start`/`end`, `bounds`, optional per-code-unit
  `charBoxes`, `direction`, `paragraph`). It answers `rectsForRange`,
  `offsetAt`, `wordAt`, `paragraphAt`.
- `PartLink{partIndex, rects, target, tooltip}` with
  `LinkTarget = UriTarget | PartTarget(part, position?, zoomPercent?) | NamedTarget(name)`.
  The viewer never opens `UriTarget`s itself: the host decides.
- `OutlineNode{title, target, children}`.
- `resolveNamedTarget` turns a `NamedTarget` into a `PartTarget`
  (`goToTarget` calls it).

## Sources, options

```dart
DocumentSource.file(path, {fileName, mimeType})
DocumentSource.bytes(bytes, {fileName, mimeType})   // fileName is a basename
OpenOptions{ password, maxBytes = 50 MB, cancel, onProgress }
```

- `readSourceBytes(source, options:)` reads a source. It checks `maxBytes`
  from the file length **before** reading (`ResourceLimitError` with `limit`,
  `actual`, `max`), rejects empty input (`CorruptDocumentError`), maps a
  missing file to `CorruptDocumentError('File not found')` and a denied
  permission to `EngineUnavailableError('Permission denied')` (both keep the
  cause). On web only bytes sources work.
- `readSourceHead(source, length:)` reads only the first bytes.
- `runOffUiIsolate(task, cancel:)` runs a sendable task on a worker isolate
  (inline on web).
- Do not use `content://` URLs or security-scoped URLs as paths: the host
  passes bytes or a copied file.

## Formats and detection

`OfficeFormat` has `extensions` and `mimeTypes`. The registry detects the
format from the first 4 KB, then from the name and MIME type:

| Head | Result |
|---|---|
| `%PDF` within the first 1 KB | pdf, whatever the name says |
| zip whose first entry is `mimetype` | ODF (odt/ods/odp) |
| any other zip | OOXML by extension, else by the `word/` `xl/` `ppt/` part names |
| CFB (OLE2) | by extension: doc/xls/ppt are legacy, docx/xlsx/pptx are encrypted OOXML |
| text | csv/tsv/txt by extension |

An empty document is a `CorruptDocumentError` before any dispatch.

## Errors (`sealed OfficeError`, all keep `cause` / `stackTrace`)

| Type | Meaning |
|---|---|
| `UnsupportedFormatError` | no engine / unsupported feature |
| `EncryptionUnsupportedError` (is unsupported) | IRM/DRM, PDF public-key security, unknown handlers; also a password on an OOXML file whose decryption is not implemented |
| `FormatMismatchError` (is unsupported) | carries `actual`; the registry re-dispatches once |
| `PasswordRequiredError` | password needed |
| `IncorrectPasswordError` (is PasswordRequired) | a password was given and rejected |
| `CorruptDocumentError` | damaged, empty, missing |
| `ResourceLimitError` | `limit`, `actual`, `max` |
| `EngineUnavailableError` | none registered, platform lacks a renderer, permission denied |
| `UnexpectedEngineError` | a foreign exception, with its cause and stack |

`OperationCancelledException` is **not** an `OfficeError`.

## Registry

```dart
OfficeEngineRegistry.instance           // starts with [PdfEngine, OfficeSuiteEngine]
OfficeEngineRegistry()                   // empty, for tests
OfficeEngineRegistry.withDefaults()
register(e)         // custom engines go before the built-ins, in registration order
unregister(e)  clear()  resetToDefaults()  engines
supportedFormats / supportedExtensions / supportedMimeTypes
isSupportedFormat / isSupportedExtension / isSupportedMimeType / isSupportedFileName
pick(format)  detect(source)  open(source, {options})  warmUp()
```

Priority is registration order; there is no numeric priority.
`OfficeViewer.warmUp()` is optional.

## Controller behaviour engines can rely on

- A newer `load()` cancels the previous one (its `OpenOptions.cancel` token
  fires). A superseded open that still returns a handle gets that handle
  closed unused.
- The previous handle is closed in the background and never blocks the next
  open.
- Capabilities gate the features: `search.start` does nothing without `text`.

## Built-in engines

- **`PdfEngine`** (`lib/src/engines/pdf/pdf_engine.dart`): the operating
  system draws, a pure-Dart layer understands the file. Tiles come from an OS
  backend (Android `PdfRenderer`, Apple CoreGraphics; a Pigeon channel with
  temp-file hand-off, no third-party native code) and are `PixelTile`s;
  page count, sizes, labels, the outline, links and text come from the Dart PDF
  layer (`dartpdf/`) running in a worker isolate. Passwords are verified by the
  Dart security handler (RC4 40/128, AESV2, AESV3) before any native open; a
  wrong or missing password is `PasswordRequiredError` / `IncorrectPasswordError`.
  A file the OS rejects but the Dart layer parses is opened from a Dart
  rewrite. Cancellation and priority are honoured per tile.
- **`OfficeSuiteEngine`** (`lib/src/engines/office/`): DOCX/XLSX/PPTX in pure
  Dart plus the legacy XLS, DOC and PPT readers (`legacy/`, see
  [legacy-readers.md](legacy-readers.md)), all producing the same IR that one
  painter draws in a worker isolate. Tiles are premultiplied RGBA
  `PixelTile`s. Routing is by content: encrypted OOXML or an encrypted legacy
  file is `PasswordRequiredError`; Excel 95, Word 6/95 and PowerPoint 95 are
  `UnsupportedFormatError`; a compound file of another kind is a
  `FormatMismatchError`.

## Deviations from the roadmap

Where the Dart type system or the surrounding code forced a difference from
roadmap §2.3:

- The built-in Office engine class is `OfficeSuiteEngine` (the roadmap calls it
  `OfficeEngine`, which is the base class's name). Built-in engines are not
  exported from `office_viewer.dart`.
- `OfficeDocumentHandle.resolveNamedTarget` is an additive hook (default null)
  so `goToTarget(NamedTarget)` can resolve names; `canCopyText` (default true)
  is another, and `OfficeDocumentController.canCopy` / `selectAll()` read and
  use it.
- `OpenOptions.copyWith` and `CancellationToken.addListener/whenCancelled`,
  `CancellationSource.linked` are additions.
- `FormatMismatchError` and `EncryptionUnsupportedError` extend
  `UnsupportedFormatError` so an unresolved mismatch surfaces as "unsupported".
- `ZoomLevel`'s percent factory is `ZoomLevel.percent(double)`; the zoom value
  type is `OfficeZoom`; the status classes are `LoadIdle`, `LoadLoading`,
  `LoadPasswordNeeded`, `LoadReady`, `LoadFailed` (with `OfficeLoadState` as
  the coarse enum).
