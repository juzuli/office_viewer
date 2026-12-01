# Size

The roadmap budget (`docs/roadmap-0.1.md` §2.1): adding `office_viewer` to an
app adds **at most 3 MB to the Android arm64 download and at most 4 MB on iOS**.
`tool/size/measure.sh` enforces it (exit status 1 when over) and the
`size-budget` workflow runs it on every pull request that touches the package.

## Current result (measured 2026-11-29, after P6–P9 and the EMF/WMF player)

Same method as below (`tool/size/measure.sh`, Flutter 3.47.3, a blank app
versus the same app with `office_viewer` added).

| | added (raw) | **added (compressed)** | budget |
|---|---:|---:|---|
| Android arm64 download estimate (zlib-9) | +6,498,954 B | **+2,978,888 B (2.98 MB)**; +2,980,259 B with the view-sync API; **+2,992,028 B (2.99 MB)** with xml 7 (2026-12-01) | 3,000,000 B: **pass, 8 KB headroom** |
| iOS arm64 `Runner.app` | +6,936,855 B | **+3,148,643 B (3.15 MB)**; **+3,160,264 B (3.16 MB)** with xml 7 (2026-12-01) | 4,000,000 B: **pass, 0.84 MB headroom** |

Android components (compressed): Dart AOT +1,863,155, fonts +1,095,306, dex
+15,594, other Flutter assets +4,820. iOS: Dart AOT +1,985,144, fonts
+1,095,306, runner binary with the Swift plugin +61,079, the rest under 7 KB.

P6–P9 (search, selection, links, thumbnails, web/desktop, CSV/TXT/ODF,
decryption, the fidelity work) and the EMF/WMF player took Android from 2.68
to 3.20 MB, over budget. Three changes brought it back without removing a
feature:

| Change | Android saving (compressed) |
|---|---:|
| `archive` is no longer a dependency: the package inflates zip entries, OfficeArt pictures and `.emz` / `.wmz` with its own decoder (`lib/src/support/inflate.dart`, shared with the PDF filters), computes CRC-32 itself and writes stored zips with `buildStoredZip`. `archive` stays a dev dependency for test fixtures | about 180 KB |
| The preset-shape helpers (`_Geo.a`, the `PathBuilder` verbs, `arcParam`, `polygon`, ...) carry `@pragma('vm:never-inline')`: inlined into some 180 builders they cost 90 KB of instructions | about 37 KB |
| The legacy TrueType `kern` tables of OV Sans and OV Serif are dropped: HarfBuzz uses the `GPOS` kerning, so text renders pixel for pixel the same (checked on kerning pairs in all 8 files) | about 21 KB |

Dart AOT instructions now: `office_viewer` 1,962,916 B (40.8%), `flutter`
1,578,968 B (32.8%), then `dart:core`, `dart:ui` and the rest; the largest
`office_viewer` libraries are the preset shapes (126 KB), the metafile player
(68 KB), the DOCX parser, chart painter, ODP converter and DOCX paginator
(60 to 66 KB each).

**Android headroom is 20 KB.** Anything that adds code or font coverage must
pay for itself; the next candidates are a data-driven preset-shape table
(the shapes are still about 50 KB compressed of code), and `xml` with
`petitparser` (83 KB of instructions).

## Result for 0.1.0 at P2c (historical)

Flutter 3.47.3 / Dart 3.13.3, macOS arm64 host. `tool/size/measure.sh` creates
two throwaway apps outside the repository (so `example_app`, its sample
documents and the `pdf_corpus` symlink cannot affect the numbers):

* **blank**: `flutter create --empty`, a Material "hello" app;
* **with**: the same app plus `office_viewer` as its only added dependency and
  one tiny `OfficeDocumentView` usage (so the built-in engines are not
  tree-shaken away).

"Compressed" is the sum over archive entries of zlib level 9: the proxy for a
store download (an APK stores native libraries uncompressed; Play serves
compressed splits). `bundletool` is not installed on the maintainer's machine,
so the script prints `bundletool get-size` only when it is available (`PATH` or
`$BUNDLETOOL`); the gate is enforced on the compressed estimate.

### Android arm64 release (`flutter build apk --release --target-platform android-arm64`)

| | blank | with office_viewer | added |
|---|---:|---:|---:|
| APK file | 15,043,320 B | 19,857,571 B | +4,814,251 B (4.81 MB) |
| App bundle (`appbundle`) | 15,388,788 B | 19,744,854 B | +4,356,066 B |
| **Download estimate (zlib-9)** | 6,967,521 B | 9,644,179 B | **+2,676,658 B (2.68 MB)** |
| Budget | | | 3,000,000 B: **pass, 0.32 MB headroom** |

Breakdown of the added bytes (with minus blank):

| Component | Raw | Compressed | Notes |
|---|---:|---:|---|
| Dart AOT (`libapp.so`) | +3,670,016 | +1,540,094 | all of `office_viewer` plus the parts of `archive`, `xml`, `pointycastle`, `crypto` it uses and the extra Flutter framework it retains |
| Fonts (20 TTF, `assets/fonts/OV*.ttf`) | +1,972,172 | +1,115,895 | subset, unhinted, renamed (see below) |
| Kotlin / Java (dex) | +33,956 | +15,594 | the PdfRenderer backend, Pigeon channel and temp-file manager |
| Other Flutter assets | +12,871 | +5,062 | font manifest, licences |
| Native libraries | 0 | 0 | no `.so` besides `libflutter.so` / `libapp.so` (no PDFium, no Office Oxide, no `jni`) |
| **Total** | **+5,689,018** | **+2,676,658** | |

Dart AOT instruction bytes per package in the with-app (4,179,460 B in all;
`--print-instructions-sizes-to`): `flutter` 1,577,532 (37.7%), **`office_viewer`
1,095,328 (26.2%)**, `archive` 265,684 (6.4%), `dart:core` 197,664, `dart:ui`
157,648. The package's own code is 1.1 MB of instructions; the rest of the AOT
delta is framework code the viewer pulls in (gestures, painting, Material
widgets of the default states) and snapshot data.

### iOS release (`flutter build ios --release --no-codesign`, measured 2026-11-29)

Xcode 27.2 on macOS 27 builds iOS (Xcode 16.2 could not: its asset-catalog step
failed), so the gate now measures the arm64 `Runner.app` itself.

| | blank | with office_viewer | added |
|---|---:|---:|---:|
| `Runner.app` (raw, roughly the installed size) | 13,805,906 B | 21,048,985 B | +7,243,079 B (7.24 MB) |
| **`Runner.app` compressed (zlib-9 per file)** | | | **+3,274,865 B (3.27 MB)** |
| Budget | | | 4,000,000 B: **pass, 0.73 MB headroom** |

Breakdown of the compressed added bytes: Dart AOT (`App.framework/App`)
+2,090,534, fonts +1,115,895, runner binary with the Swift plugin +61,082, other
Flutter assets +5,062, signing and resources under 3 KB. The App Store encrypts
executables, which compresses less than zlib-9 here, so the real download sits
between the compressed and raw figures; the App Store Connect size report of a
real upload is the final word.

### macOS release (formerly the iOS proxy)

Before iOS could be built, the arm64 slices of the macOS `.app` stood in for it
(`flutter build macos --release` builds a universal binary; the script thins to
arm64 before compressing). The proxy read **0.48 MB low** against the real iOS
build, almost all of it Dart AOT (iOS +2.09 MB, macOS arm64 +1.61 MB). The
script still gates on the proxy, but only when iOS cannot be built on the host.

| | raw added | compressed added |
|---|---:|---:|
| macOS `.app`, universal (arm64 + x86_64) | +10,327,362 B | +4,512,100 B |
| macOS `.app`, arm64 slices (former iOS proxy) | +6,067,522 B | **+2,797,048 B (2.80 MB)** |
| Budget | | 4,000,000 B: **pass** |

Components of the arm64 slices: Dart AOT +1,610,772 compressed (`App.framework`),
fonts +1,115,895, runner binary with the Swift plugin +62,901, everything else
under 10 KB.

### Against the P0 baseline

| | P0 (four packages: PDFium + Office Oxide + 20 full fonts + Dart) | 0.1.0 |
|---|---:|---:|
| Added APK size | +17,400,497 B | **+4,814,251 B** |
| Added download estimate | +10,759,863 B | **+2,676,658 B** |

What removed the difference: PDFium (3.30 MB compressed) is replaced by the OS
renderers and about 34 KB of Kotlin; Office Oxide (1.17 MB) by pure-Dart readers
(part of the AOT figure above); fonts went from 3.69 MB to 1.12 MB compressed;
the `jni` native libraries are gone.

Nothing needed fixing to meet the budget: no test fixture, unsubset font or
data table ships in the package. The published package contains only `lib/`,
`assets/fonts/`, `android/`, `darwin/`, `pigeons/`, `example/` and the metadata
(see `.pubignore`); `test/`, `tool/`, `example_app/`, `docs/` and `website/` are
excluded and `flutter pub publish --dry-run` reports a 3 MB archive (3,724,501 B, 325
files: fonts 1.1 MB, screenshots 1.3 MB, the example's samples 1.0 MB), none of
which reaches an app other than the fonts.

### Where the next growth will come from (written at P2c)

Headroom was 0.32 MB on Android then (21 KB now, see the current result above). P6 (search, selection, links, thumbnails), P7
(web, desktop) and P8 (CSV / TXT / ODF / OOXML decryption) add Dart code; every
change that touches `lib/`, `assets/`, `android/` or `darwin/` runs the gate. If
it goes red first look at: the Dart AOT per-package table above, any new
dependency, and font coverage (each extra family or script costs 100 to 350 KB
compressed).

### Re-running

```bash
tool/size/measure.sh                 # Android + iOS + macOS, enforcing; builds take ~20 min cold
tool/size/measure.sh --skip-ios --skip-macos    # Android only
tool/size/measure.sh --no-enforce    # report only
tool/size/web_size.sh                # web bundle and pdf.js (lazy) report
SIZE_WORK=/tmp/size tool/size/measure.sh   # keep the throwaway apps between runs
ANDROID_BUDGET_BYTES=3000000 IOS_BUDGET_BYTES=4000000 tool/size/measure.sh
```

Output: `build/size/report.txt`, `summary.json`, per-app build logs and the
`--analyze-size` JSON. Exit status: 0 within budget, 1 over budget, 3 a build or
tool failed.

## Web (measured 2026-11-29, P7)

`flutter build web --release` (dart2js, CanvasKit), same blank-versus-with
method as above (`flutter create --empty --platforms=web`; the "with" app adds
`office_viewer` and one `OfficeDocumentView`):

| | raw | gzip -9 |
|---|---:|---:|
| `main.dart.js`, blank app | 1,736,928 B | 511,531 B |
| `main.dart.js`, with `office_viewer` | 3,191,097 B | 988,020 B |
| **Added to every visitor's first load** | **+1,454,169 B** | **+476,489 B** |

The added code is the Office engine, the viewer and the pure-Dart PDF layer; the
bundled fonts (about 1.1 MB compressed) are Flutter assets, fetched when a
document needs them.

**pdf.js is lazy and web-only.** It is declared in `pubspec.yaml` with
`platforms: [web]` (`assets/web/pdfjs/`, pdf.js 6.5.438, Apache-2.0), so Android,
iOS and macOS builds never contain it (`tool/size/measure.sh` fails if one does),
and web pages that never open a PDF never download it. On the first PDF:

| fetched | raw | gzip -9 |
|---|---:|---:|
| `pdf.min.mjs` | 474,284 B | 136,151 B |
| `pdf.worker.min.mjs` | 1,271,915 B | 378,396 B |
| **Total for an ordinary PDF** | **1,746,199 B** | **514,547 B** |

pdf.js then fetches, only when a document needs them, its `cmaps/` (predefined
CJK CMaps), `standard_fonts/`, `iccs/` and `wasm/` decoders (JPEG 2000, JBIG2,
colour); all five directories together are 4.6 MB raw. `flutter_bootstrap.js`
does not preload any of it; the Flutter service worker caches it after the
first fetch, which makes PDFs work offline on a revisit.

Re-run: `tool/size/web_size.sh` (builds `example_app` for the web and checks the
lazy-asset layout).

## Fonts after P3 (measured 2026-11-28)

`tool/fonts/build_fonts.py` (fontTools 4.60.2) subsets the 20 TTFs to Basic
Latin, Latin-1, Latin Extended-A/B, Greek, Cyrillic, general punctuation,
currency, letterlike, arrows, maths, box drawing, geometric shapes and the fi/fl
ligatures, drops hinting, and renames the families (OFL Reserved Font Names).
Output: `assets/fonts/OV*.ttf`, `OFL.txt`, `PROVENANCE.md`.

| | 20 TTFs raw | gzip -9 (APK/IPA deflate proxy) |
|---|---:|---:|
| P0 baseline (Liberation, Carlito, Caladea as shipped) | 7,426,636 | 3,688,159 |
| After P3 | 1,972,172 | 1,116,135 (1.06 MiB, 1.12 MB) |

That is 70% smaller compressed and under the 1.5 MB threshold (P0 spike: 1.116
MB; same recipe). Per family (gzip -9): OV Sans 229 KB, OV Serif 236 KB, OV Mono
213 KB, OV Humanist Metric (Calibri metrics) 344 KB, OV Caladea Metric 94 KB.
Only the families a document uses are registered at runtime, but all 20 files
stay in the asset bundle (the size above is what the app ships).

# Size baseline (P0, historical)

Measured 2026-11-28 with `tool/size/measure.sh` on Flutter 3.47.3 / Dart 3.13.3,
macOS arm64. It builds (a) a minimal blank Flutter app (`flutter create --empty`)
and (b) `example_app/` (all three engines: PDFium via pdfrx, Office Oxide, pure
Dart OOXML, 20 bundled fonts) and compares them. This is the "before" picture for
the roadmap target of at most 3 MB added Android arm64 download and at most
4 MB added iOS size (`docs/roadmap-0.1.md`).

Re-run: `tool/size/measure.sh [--skip-android] [--skip-ios] [--skip-macos] [--skip-blank]`
(slow on the first run; output in `build/size/`, override with `SIZE_OUT`). The
`size-budget` workflow runs it warn-only.

## Android arm64 (measured)

`flutter build apk --release --target-platform android-arm64 --analyze-size`.

| | blank app | example_app | delta |
|---|---:|---:|---:|
| arm64 release APK | 15,043,320 B (14.35 MiB) | 32,443,817 B (30.94 MiB) | **+17,400,497 B (+16.6 MiB)** |
| estimated download (contents deflated with zlib-9) | 6,969,487 B (6.65 MiB) | 17,729,350 B (16.91 MiB) | **+10,759,863 B (+10.26 MiB)** |

The APK stores native libraries uncompressed, so APK size overstates what a
store download transfers; the "estimated download" row compresses every entry
with zlib level 9 and is the closer proxy. A real `bundletool get-size total`
on an AAB was not run (bundletool is not installed here and may not be
downloaded in P0): treat the estimate as a proxy, to be replaced in CI.

Breakdown, example_app minus blank (bytes):

| Component | In APK (raw) | Deflated estimate | Where it comes from |
|---|---:|---:|---|
| PDFium (`libpdfium.so`) | 6,598,376 | 3,303,632 | pdfrx / `office_viewer_engine_pdf` |
| Bundled fonts (20 TTF) | 3,692,960 (7,428,480 raw, deflated in the APK) | 3,689,013 | `office_viewer_engine_dart/assets/fonts` |
| Dart AOT (`libapp.so`) | +3,145,728 (6,030,216 vs 2,884,488) | +1,295,058 | all Dart code, see below |
| Office Oxide (`liboffice_oxide.so`) | 2,293,504 | 1,172,063 | `office_viewer_engine_convert` |
| Other native libs (`libdartjni.so` for 3 ABIs, pdfrx gate) | 336,420 | 80,510 | transitive (`jni`) |
| Sample documents | about 1,140,301 | about 1,140,000 | `example_app/assets` (host only, not library cost) |
| dex, resources, other | about +100,000 | about +90,000 | |

Excluding the host's sample documents, the four-package stack adds about
**15.5 MiB to the APK and roughly 9 MiB to an estimated download**, against a
target of 3 MiB. The four large items (PDFium, fonts, Dart AOT delta, Office
Oxide) are 15.7 MB of the 16.3 MB of library cost.

Shared baseline (identical in both apps): `libflutter.so` 11,747,864 B raw /
5,463,343 B deflated; the blank app's `libapp.so` is 2,884,488 B.

Dart AOT per package in `example_app` (instruction bytes only, 3,761,868 B total;
from `--print-instructions-sizes-to`): `flutter` 1,852,856 (49%),
`office_viewer_engine_dart` 342,780 (9%), `dart:core` 197,596, `archive`
165,864 (4%), `dart:ui` 163,416, `pdfrx_engine` 47,208. The engine code itself is
small; most of the AOT delta over the blank app is more of the Flutter framework
being retained (Material, scrolling, gestures) plus snapshot data.

Fonts are the single most reducible item: subsetting the 20 TTFs takes 3.69 MB
deflated to about 1.1 MB (`tool/spikes/font_subset/RESULTS.md`).

## iOS (not measured: build blocked)

`flutter build ios --release --no-codesign --analyze-size` fails for both apps
before compiling anything:

> iOS 18.2 is not installed. To use with Xcode, first download and install the platform

Xcode 16.2 on this machine has the iOS 18.2 SDK but no installed iOS platform
runtime, so `xcodebuild` refuses the `generic/platform=iOS` destination. Fixing it
means downloading the platform in Xcode > Settings > Components, which is not done
in P0. `Runner.app` sizes are therefore **not available**; run
`tool/size/measure.sh` after installing the platform (or in the macOS CI job).

What can be read from on-disk artifacts, arm64 device slices only (not an app
size, and not additive in a store download):

| Component | Raw | Deflated |
|---|---:|---:|
| `Flutter.framework` (release engine, shared with the blank app) | 9,416,288 | n/a |
| `PDFium.framework` (ios-arm64, pdfium_flutter 0.4.3 via Swift Package Manager) | 7,021,200 | 3,236,950 |
| `OfficeOxide.framework` (ios-arm64) | 3,056,088 | n/a |
| Bundled fonts (20 TTF) | 7,426,636 | 3,688,642 |

So the iOS native and font payload added by the engines is about 17.5 MB raw
(PDFium 7.0 + Office Oxide 3.1 + fonts 7.4), before the Dart AOT delta, against a
4 MB target. Treat it as an estimate until a real build is possible.

## Reading this against the plan

- The plan's "about 11 to 17 MB of native code and fonts" holds: measured
  PDFium + Office Oxide + fonts is 12.6 MB raw in the arm64 APK (about 8.2 MB
  deflated).
- To reach 3 MiB added download the one-package design has to remove PDFium
  (about 3.3 MB deflated by itself), Office Oxide (1.2 MB) and most of the font
  payload (3.7 MB to about 1.1 MB), and keep the Dart AOT delta small. These
  are exactly the P3/P4/P6 items, so no new work is implied here.
