> **Baseline note (P2a):** the numbers below were measured in P0 on the four-package layout (`office_viewer_engine_pdf`, `_dart` and `_convert` are merged into `office_viewer` since `0.1.0-dev.1`; Office Oxide is gone from the package). Re-measure with `tool/size/measure.sh` once the native PDF backends replace pdfrx.

# Size baseline (P0)

Measured 2026-11-28 with `tool/size/measure.sh` on Flutter 3.47.3 / Dart 3.13.3,
macOS arm64. It builds (a) a minimal blank Flutter app (`flutter create --empty`)
and (b) `example_app/` (all three engines: PDFium via pdfrx, Office Oxide, pure
Dart OOXML, 20 bundled fonts) and compares them. This is the "before" picture for
the roadmap target of at most 3 MB added Android arm64 download and at most
4 MB added iOS size (`docs/roadmap-0.1.md`).

Re-run: `tool/size/measure.sh [--skip-android] [--skip-ios] [--skip-blank]`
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
