# EMF and WMF pictures

Office files often store pictures as Windows metafiles: pasted Visio
diagrams, charts, clip art, equation previews. `office_viewer` draws them
with a pure-Dart player on every platform (Android, iOS, macOS, Windows,
Linux, web): no native code and no extra dependency. Earlier releases drew
them as grey placeholders.

Code: `lib/src/engines/office/metafile/`. Written from Microsoft's open
specifications [MS-WMF] and [MS-EMF] only.

## Where it runs

Every picture of every format (DOCX / XLSX / PPTX parts, ODF `Pictures/`,
and the in-memory media of DOC / XLS / PPT, whose OfficeArt BLIPs are
inflated by `legacy/odraw/odraw_blip.dart`) resolves through
`ImageStore.resolve`. The store treats a picture as a metafile when its name
ends in `.emf`, `.wmf`, `.emz` or `.wmz`, or when its bytes say so whatever
the name:

* EMF: an `EMR_HEADER` (type 1) with `" EMF"` at offset 40;
* WMF: the placeable key `D7 CD C6 9A`, or a `META_HEADER` of type 1 or 2,
  9 header words and version 0x0100 / 0x0300;
* `.emz` / `.wmz` (and any gzip stream under those names) are inflated
  first, bounded by `maxUncompressedBytes` and `maxCompressionRatio`.

Then:

1. **Parse** (`wmf_reader.dart`, `emf_reader.dart`) into a `Metafile`: the
   frame, the reference device and a flat list of decoded records (plain
   Dart objects and typed data, so the result crosses isolates). A file
   larger than 128 KB is parsed on a worker isolate (inline on the web).
   Every read is bounds-checked; a record that is too short is skipped, and
   anything unreadable gives null, which keeps the placeholder. A file that
   ends inside a record keeps what was read (`Metafile.truncated`).
2. **Cache** the parsed model per picture (8 models, about 32 MB), so each
   zoom level re-renders without re-parsing. `ImageStore.trim` drops it.
3. **Render** (`metafile_renderer.dart`, `metafile_player.dart`): embedded
   bitmaps are decoded first, the fonts the records name are loaded through
   the document's `FontRegistry`, the records are replayed onto a
   `PictureRecorder` in slices (yielding between them, so a big picture
   never stalls a frame), and the picture becomes a `ui.Image`.

TIFF and PICT stay placeholders; nothing decodes them.

## Sizing

The image is rendered at the store's power-of-two target width (the width a
tile needs), never above 4096 px on either side, and shrunk until
`width x height x 4` fits `imageCacheBytes`, like a bitmap. The height comes
from the picture's aspect. The cache entry remembers the width it was
rendered at, so zooming in renders it again, sharper (a render that hit the
4096 px cap or the budget satisfies every later request).

How logical coordinates reach the image:

* **EMF.** `rclFrame` (0.01 mm) is converted to reference-device pixels
  (`frame / 100 x szlDevice / szlMillimeters`, or the more precise
  micrometre size of header extension 2 when the header has one) and that
  rectangle is mapped onto the image; a degenerate frame falls back to
  `rclBounds`. Logical to device is the world transform
  (`SetWorldTransform`, `ModifyWorldTransform` identity / left / right /
  set) followed by the page transform: window and viewport origins and
  extents (`ScaleWindowExtEx`, `ScaleViewportExtEx` too) under the map mode.
  `MM_TEXT` is one unit per pixel; `MM_LOMETRIC`, `MM_HIMETRIC`,
  `MM_LOENGLISH`, `MM_HIENGLISH` and `MM_TWIPS` use the reference device's
  pixels per millimetre with y up; `MM_ISOTROPIC` keeps units square;
  `MM_ANISOTROPIC` maps the window onto the viewport.
* **WMF.** The frame is the placeable header's box (logical units, with its
  units per inch), else the first `SetWindowOrg` / `SetWindowExt` (common in
  Office-embedded WMFs, which have no placeable header), else the extent of
  the drawn coordinates. Device space is that reference window:
  `device = (p - windowOrg) x viewportExt / windowExt + viewportOrg`, with
  the viewport defaulting to the reference window, so later window changes
  scale inside it; explicit viewport records are honoured. Negative extents
  flip an axis. WMF map modes are treated as anisotropic except
  `MM_ISOTROPIC`.

Shapes are built in logical units and transformed as paths, so ellipses,
arcs and round rectangles stay right under non-uniform or rotated
transforms.

## Records

**WMF**: window / viewport origin, extent, offset and scale; map mode;
`SaveDC` / `RestoreDC` (negative is relative); background mode and colour;
text colour and alignment; poly fill mode; ROP2; stretch mode; pen, brush,
font, DIB pattern brush, pattern brush (Bitmap16), palette and region
creation (other creators still take a slot); `SelectObject`,
`SelectPalette`, `DeleteObject`, `SetPalEntries`; `MoveTo`, `LineTo`,
`Rectangle`, `RoundRect`, `Ellipse`, `Polygon`, `Polyline`, `PolyPolygon`,
`Arc`, `Pie`, `Chord`, `SetPixel`; `TextOut`, `ExtTextOut` (rectangle when
`ETO_OPAQUE` / `ETO_CLIPPED`, or when the record size says it is there;
advances); `PatBlt`, `BitBlt` and `StretchBlt` (Bitmap16), `DIBBitBlt`,
`DIBStretchBlt` (with and without a bitmap), `StretchDIB`, `SetDIBitsToDevice`;
`IntersectClipRect`, `ExcludeClipRect`, `SelectClipRegion`, `OffsetClipRgn`;
`FillRegion`, `FrameRegion`, `PaintRegion`. The object table follows GDI: a
new object takes the lowest free slot (the table grows past the header's
count if a file needs it). 8-bit strings are decoded as Windows-1252 for the
ANSI and default character sets, as their codes for `SYMBOL_CHARSET` and
Latin-1 otherwise. `Escape` is ignored.

**EMF**: header; `PolyBezier`, `Polygon`, `Polyline`, `PolyBezierTo`,
`PolylineTo`, `PolyPolyline`, `PolyPolygon`, `PolyDraw` (32 and 16-bit);
window / viewport origin and extent and their scaling; brush origin;
`SetPixelV`; map mode, background mode, poly fill mode, ROP2, stretch mode,
text alignment, text and background colour; `OffsetClipRgn`, `MoveToEx`,
`ExcludeClipRect`, `IntersectClipRect`; `SaveDC` / `RestoreDC`; world
transforms; `SelectObject` with stock objects (white, light grey, grey, dark
grey, black and null brushes; white, black and null pens; the stock fonts;
`DC_BRUSH`, `DC_PEN`); `CreatePen`, `ExtCreatePen` (styles, caps, joins,
user dashes, cosmetic or geometric), `CreateBrushIndirect`,
`CreateDIBPatternBrushPt`, `CreateMonoBrush`, `ExtCreateFontIndirectW`,
palettes; `DeleteObject`; `AngleArc`, `Ellipse`, `Rectangle`, `RoundRect`,
`Arc`, `ArcTo`, `Chord`, `Pie`, `LineTo`, `SetArcDirection`,
`SetMiterLimit`; the path bracket (`BeginPath`, `EndPath`, `CloseFigure`,
`FillPath`, `StrokeAndFillPath`, `StrokePath`, `FlattenPath`, `WidenPath`,
`SelectClipPath`, `AbortPath`); `ExtSelectClipRgn`, `FillRgn`, `FrameRgn`,
`PaintRgn`; `BitBlt`, `StretchBlt`, `SetDIBitsToDevice`, `StretchDIBits`,
`AlphaBlend`, `TransparentBlt`, `MaskBlt`; `ExtTextOutA`, `ExtTextOutW`,
`SmallTextOut`, `PolyTextOutA/W` (first string); `GradientFill` (horizontal
and vertical rectangles, triangles). Comments are skipped; other records are
skipped by their size.

Semantics: pens draw after fills, with GDI's dash patterns (built with path
metrics), round caps and joins by default, widths in logical units scaled to
the output, and width 0 or a cosmetic pen as a one-pixel hairline; an opaque
background fills dash and hatch gaps. Hatched brushes draw lines about 8
output pixels apart; DIB pattern brushes tile in reference-device pixels; a
monochrome pattern takes the text and background colours. `COLORREF`
palette indexes resolve against the selected (or last created) palette.
`ALTERNATE` fills even-odd, `WINDING` non-zero. Arcs run counter-clockwise
as displayed unless `SetArcDirection` says otherwise (reversed in logical
space when the transform flips). The clip is a path saved and restored with
the DC. Text is laid out upright in device space (escapement rotates it; a
rotated world transform turns it too) with the font's face mapped through
`FontRegistry.familyFor`, its height (`< 0` em, `> 0` cell, read as 0.85 em),
weight, italic, underline and strike-out; `TA_LEFT/CENTER/RIGHT`,
`TA_TOP/BASELINE/BOTTOM` and `TA_UPDATECP` are honoured; with advances the
run is scaled to their sum (0.5x to 2x).

Bitmaps are decoded in Dart (`dib.dart`: core and info headers, 1, 2, 4, 8,
16, 24 and 32 bits, bit fields, RLE4 / RLE8, top-down and bottom-up,
`DIB_PAL_COLORS` through the selected palette), box-averaged while they are
read so no bitmap is ever larger than the output; `BI_JPEG` / `BI_PNG`
bitmaps go to the platform codec. A large bitmap is decoded on a worker
isolate.

## Approximations and gaps

* **EMF+** records (in `EMR_COMMENT`) are not interpreted. A "dual" file
  also carries GDI records, which are drawn; an EMF+-only file has none and
  stays a placeholder.
* **Raster operations.** `SRCCOPY` draws; `BLACKNESS` / `WHITENESS` fill;
  `PATCOPY` / `PATPAINT` fill with the brush; `DSTINVERT`, `PATINVERT` and
  `NOP` are skipped; `NOTSRCCOPY` inverts the bitmap; `SRCAND`,
  `SRCPAINT` and `SRCINVERT` use multiply, screen and difference blending.
  The classic transparency idiom, a `SRCAND` mask followed by a `SRCPAINT` /
  `SRCINVERT` picture on the same rectangle, draws the picture where the
  mask is dark and leaves the rest transparent. `AlphaBlend` honours the
  constant alpha and per-pixel alpha; `TransparentBlt` keys out its colour;
  `MaskBlt` draws the source where the mask is set. `PlgBlt`, flood fills
  and `InvertRgn` are skipped. ROP2: `R2_NOP` skips, `R2_BLACK` /
  `R2_WHITE` / `R2_NOTCOPYPEN` change the colour, the rest draw normally.
* **Regions** are rectangle lists (`RGNDATA`, WMF scans); every combine
  mode is applied with path operations. `FrameRgn` strokes each rectangle.
* **`WidenPath`** is approximated: filling a widened path strokes it with
  the pen width in the brush colour; clipping to it uses its fill area.
* **Text**: glyph-index strings (`ETO_GLYPH_INDEX`) cannot be mapped to
  characters and are skipped (their opaque rectangle is still filled);
  8-bit code pages other than Windows-1252 read as Latin-1; fonts come from
  the bundled families (or the host's `FontRegistry`), so metrics differ
  from the original typeface; the advance array scales the run instead of
  placing every glyph.
* Shapes are antialiased (GDI is not), so polygons that share an edge can
  show a faint seam.
* `SetDIBitsToDevice` draws the bits it is given as one band.

## Limits

The `ResourceLimits` metafile fields; a picture that breaks one draws as a
placeholder and the document still opens.

| Field | Default | Bounds |
| --- | --- | --- |
| `maxMetafileRecords` | 1,000,000 | records read from one picture |
| `maxMetafileObjects` | 65,535 | the declared object table and every object index |
| `maxMetafileSaveDepth` | 1,024 | `SaveDC` nesting |
| `maxMetafilePolyPoints` | 1,000,000 | points in one poly record (also region rectangles and gradient vertices) |

Besides those: gzip output is bounded by `maxUncompressedBytes` and
`maxCompressionRatio`; a render is at most 4096 px a side and fits
`imageCacheBytes`; an embedded bitmap is decoded no larger than the render,
a declared bitmap over 2^28 pixels is skipped, and an uncompressed bitmap
whose data cannot hold its declared rows is skipped.

## Tests

`test/engines/office/metafile/`: `metafile_writer.dart` builds WMF and EMF
streams record by record; `metafile_reader_test.dart` (headers, frames,
dispatch, object slots, stock objects, broken input, one breach test per
limit, DIB decoding); `metafile_render_test.dart` (pixel probes of shapes,
fill modes, pens, mappings, transforms, clipping, paths, brushes, arcs,
bitmaps, the mask idiom, text and gradients);
`metafile_image_store_test.dart` (both decode paths, `.emz` / `.wmz`,
detection by bytes, placeholders, re-render on zoom, the parse cache);
`metafile_fuzz_test.dart` (tag `fuzz`); `sample_ppt_metafile_test.dart` and
the goldens of `metafile_golden_test.dart` (tag `golden`) on the WMF and EMF
of `test/fixtures/legacy/sample.ppt`. The reader tests also run as
JavaScript in Chrome (`tool/test_web.sh`), which checks the readers and the
DIB decoder under the web's 32-bit bit operations.
