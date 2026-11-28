#!/usr/bin/env bash
# Size baseline: a minimal blank Flutter app vs `example_app` (all engines).
#
#   tool/size/measure.sh [--skip-android] [--skip-ios] [--skip-blank]
#
# Android: `flutter build apk --release --target-platform android-arm64
#          --analyze-size` -> arm64 APK size + per-component breakdown from
#          the APK contents + analyze-size JSON totals.
# iOS:     `flutter build ios --release --no-codesign --analyze-size` ->
#          Runner.app size (raw and zipped) + framework breakdown.
#
# Output: a plain-text report on stdout and under $SIZE_OUT (default
# build/size/). Numbers are copied into docs/size.md by hand.
# Flutter discovery: $FLUTTER_PATH, else .fvmrc under ~/fvm/versions, else PATH.
# Warn-only: builds that cannot run are reported and skipped, never fatal.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${SIZE_OUT:-$ROOT/build/size}"
WORK="${SIZE_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/office_viewer_size.XXXXXX")}"
DO_ANDROID=1 DO_IOS=1 DO_BLANK=1
for a in "$@"; do
  case "$a" in
    --skip-android) DO_ANDROID=0 ;;
    --skip-ios) DO_IOS=0 ;;
    --skip-blank) DO_BLANK=0 ;;
    *) echo "unknown flag: $a" >&2; exit 2 ;;
  esac
done

if [[ -n "${FLUTTER_PATH:-}" ]]; then
  export PATH="$FLUTTER_PATH:$PATH"
elif [[ -f "$ROOT/.fvmrc" ]]; then
  VER="$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/.fvmrc" | head -n1)"
  [[ -n "$VER" && -d "$HOME/fvm/versions/$VER/bin" ]] && export PATH="$HOME/fvm/versions/$VER/bin:$PATH"
fi
command -v flutter >/dev/null || { echo "flutter not found" >&2; exit 1; }

mkdir -p "$OUT"
REPORT="$OUT/report.txt"
: > "$REPORT"
log() { echo "$@" | tee -a "$REPORT"; }
bytes() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1"; }
mb() { awk -v b="$1" 'BEGIN{printf "%.2f MB", b/1048576}'; }

log "# office_viewer size baseline  ($(date -u +%Y-%m-%dT%H:%M:%SZ))"
log "flutter: $(flutter --version 2>/dev/null | head -n1)"
log "work dir: $WORK"

# ---------------------------------------------------------------- blank app
BLANK="$WORK/blank_app"
if [[ $DO_BLANK -eq 1 && ! -d "$BLANK" ]]; then
  log "==> creating blank app"
  (cd "$WORK" && flutter create --empty --project-name blank_app \
    --platforms=android,ios --org dev.sizebaseline blank_app >/dev/null 2>&1) \
    || { log "FAILED: flutter create"; DO_BLANK=0; }
fi

# apk_report <label> <app_dir>
apk_report() {
  local label="$1" dir="$2" apk
  log "==> [$label] flutter build apk --release --target-platform android-arm64 --analyze-size"
  (cd "$dir" && flutter pub get >/dev/null 2>&1 && \
    flutter build apk --release --target-platform android-arm64 \
      --analyze-size > "$OUT/$label-apk-build.log" 2>&1)
  local rc=$?
  apk="$dir/build/app/outputs/flutter-apk/app-release.apk"
  if [[ $rc -ne 0 || ! -f "$apk" ]]; then
    log "[$label] ANDROID BUILD FAILED (rc=$rc); last lines of $OUT/$label-apk-build.log:"
    tail -n 12 "$OUT/$label-apk-build.log" | sed 's/^/    /' | tee -a "$REPORT"
    return
  fi
  cp "$apk" "$OUT/$label-arm64.apk"
  log "[$label] arm64 APK: $(bytes "$apk") bytes ($(mb "$(bytes "$apk")"))"
  # Per-component sizes from the APK contents. Native libs are stored
  # uncompressed in the APK, so "deflate" (zlib level 9) approximates what a
  # store download (Play delivers compressed APK splits) transfers.
  python3 - "$apk" <<'PY' | tee -a "$REPORT"
import sys, zipfile, zlib, re, collections
apk = zipfile.ZipFile(sys.argv[1])
def key(n):
    if "libpdfium" in n: return "pdfium"
    if "liboffice_oxide" in n: return "office_oxide"
    if n.endswith("libapp.so"): return "dart_aot (libapp.so)"
    if n.endswith("libflutter.so"): return "flutter_engine (libflutter.so)"
    if n.startswith("lib/"): return "other_native_libs"
    if re.search(r"\.(ttf|otf)$", n): return "fonts"
    if n.startswith("assets/"): return "other_assets"
    if n.endswith(".dex"): return "dex"
    return "other"
raw = collections.Counter(); inapk = collections.Counter(); defl = collections.Counter()
for i in apk.infolist():
    if i.is_dir(): continue
    k = key(i.filename)
    data = apk.read(i)
    raw[k] += len(data); inapk[k] += i.compress_size
    defl[k] += len(zlib.compress(data, 9))
print("    %-32s %12s %12s %12s" % ("component", "raw", "in-apk", "deflate-9"))
for k in sorted(raw, key=lambda k: -defl[k]):
    print("    %-32s %12d %12d %12d" % (k, raw[k], inapk[k], defl[k]))
print("    %-32s %12d %12d %12d" % ("TOTAL", sum(raw.values()), sum(inapk.values()), sum(defl.values())))
PY
  local summary
  summary=$(sed -n 's/.*analysis can be found at: //p' "$OUT/$label-apk-build.log" | tail -n1)
  if [[ -n "$summary" && -f "$summary" ]]; then
    cp "$summary" "$OUT/$label-apk-analysis.json"
    log "    analyze-size JSON: $OUT/$label-apk-analysis.json"
    python3 - "$OUT/$label-apk-analysis.json" <<'PY' | tee -a "$REPORT"
import json, sys
d = json.load(open(sys.argv[1]))
def val(n): return n.get("value", 0) or 0
def find(n, *path):
    for p in path:
        n = next((c for c in n.get("children", []) if c.get("n") == p), None)
        if n is None: return None
    return n
top = d.get("children", [])
print("    analyze-size JSON: APK tree total = %d bytes" % sum(val(c) for c in top))
for c in sorted(top, key=val, reverse=True)[:5]:
    print("      %-38s %10d" % (c.get("n"), val(c)))
for label, node in (("lib/arm64-v8a", find(d, "lib", "arm64-v8a")),
                    ("assets/flutter_assets", find(d, "assets", "flutter_assets"))):
    if node is None: continue
    print("    %s:" % label)
    for c in sorted(node.get("children", []), key=val, reverse=True)[:8]:
        print("      %-38s %10d" % (c.get("n"), val(c)))
PY
  fi
}

# Component sizes from on-disk iOS artifacts, used when a full iOS build is
# impossible (e.g. iOS platform not installed). Thin arm64 device slices only.
IOS_ESTIMATE_DONE=0
ios_component_estimate() {
  [[ $IOS_ESTIMATE_DONE -eq 1 ]] && return
  IOS_ESTIMATE_DONE=1
  log "    iOS component estimate (arm64 device slices; no full build):"
  local flutter_fw oxide pdfium_zip
  flutter_fw="$(dirname "$(command -v flutter)")/cache/artifacts/engine/ios-release/Flutter.xcframework/ios-arm64/Flutter.framework/Flutter"
  [[ -f "$flutter_fw" ]] && log "      Flutter.framework (release engine)   $(bytes "$flutter_fw") bytes"
  oxide="$ROOT/packages/office_viewer_engine_convert/ios/Frameworks/OfficeOxide.xcframework/ios-arm64/OfficeOxide.framework/OfficeOxide"
  [[ -f "$oxide" ]] && log "      OfficeOxide.framework                $(bytes "$oxide") bytes"
  for pdfium_zip in "$HOME"/Library/Caches/org.swift.swiftpm/artifacts/*pdfium*xcframework*zip; do
    [[ -f "$pdfium_zip" ]] || continue
    unzip -v "$pdfium_zip" 2>/dev/null | awk '/ios-arm64\/PDFium.framework\/PDFium$/ {printf "      PDFium.framework (ios-arm64)         raw %d bytes, deflate %d bytes\n", $1, $3}' | tee -a "$REPORT"
  done
  local fonts="$ROOT/packages/office_viewer_engine_dart/assets/fonts"
  if [[ -d "$fonts" ]]; then
    local raw gz
    raw=$(cat "$fonts"/*.ttf | wc -c | tr -d ' ')
    gz=$(for f in "$fonts"/*.ttf; do gzip -9 -c "$f" | wc -c; done | awk '{s+=$1} END{print s}')
    log "      bundled fonts (20 TTF)               raw $raw bytes, deflate $gz bytes"
  fi
}

# ios_report <label> <app_dir>
ios_report() {
  local label="$1" dir="$2" app
  log "==> [$label] flutter build ios --release --no-codesign --analyze-size"
  (cd "$dir" && flutter pub get >/dev/null 2>&1 && \
    flutter build ios --release --no-codesign --analyze-size \
      > "$OUT/$label-ios-build.log" 2>&1)
  local rc=$?
  app="$dir/build/ios/iphoneos/Runner.app"
  if [[ $rc -ne 0 || ! -d "$app" ]]; then
    log "[$label] IOS BUILD FAILED (rc=$rc); last lines of $OUT/$label-ios-build.log:"
    tail -n 12 "$OUT/$label-ios-build.log" | sed 's/^/    /' | tee -a "$REPORT"
    if grep -q "is not installed" "$OUT/$label-ios-build.log"; then
      log "    cause: the iOS platform/runtime is not installed for this Xcode (Xcode > Settings > Components); no iOS build is possible here."
    fi
    ios_component_estimate
    return
  fi
  local raw zip
  raw=$(du -sk "$app" | awk '{print $1*1024}')
  zip="$OUT/$label-Runner.app.zip"
  rm -f "$zip"
  ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
  log "[$label] Runner.app: raw $raw bytes ($(mb "$raw")), zipped $(bytes "$zip") bytes ($(mb "$(bytes "$zip")"))"
  log "    Frameworks / binaries (raw, KB):"
  (cd "$app" && du -sk Runner Frameworks/* 2>/dev/null; \
   du -sk Frameworks/App.framework/flutter_assets 2>/dev/null) | sed 's/^/      /' | tee -a "$REPORT"
  grep -E "Runner.app \(" "$OUT/$label-ios-build.log" | sed 's/^/    /' | tee -a "$REPORT"
  local j
  for j in "$HOME"/.flutter-devtools/*ios-code-size-analysis*.json \
           "$dir"/build/*ios-code-size-analysis*.json; do
    [[ -f "$j" && "$j" -nt "$OUT/$label-ios-build.log" ]] && cp "$j" "$OUT/$label-ios-analysis.json"
  done
}

# Dart AOT size per package, from the snapshot's instruction-size dump.
aot_breakdown() {
  local label="$1" dir="$2" sizes
  sizes="$OUT/$label-aot-sizes.json"
  log "==> [$label] Dart AOT size per package (--print-instructions-sizes-to)"
  (cd "$dir" && flutter build apk --release --target-platform android-arm64 \
    --split-debug-info="$OUT/$label-symbols" \
    --extra-gen-snapshot-options="--print-instructions-sizes-to=$sizes" \
    > "$OUT/$label-aot-build.log" 2>&1)
  if [[ ! -f "$sizes" ]]; then
    log "[$label] AOT breakdown unavailable (see $OUT/$label-aot-build.log)"
    return
  fi
  python3 - "$sizes" <<'PY' | tee -a "$REPORT"
import json, sys, collections
rows = json.load(open(sys.argv[1]))
by = collections.Counter()
for r in rows:
    lib = r.get("l") or ""
    if lib.startswith("package:"):
        by[lib[len("package:"):].split("/")[0]] += r.get("s", 0)
    elif lib.startswith("dart:"):
        by["dart:" + lib[5:]] += r.get("s", 0)
    else:
        by[lib or "(stubs/other)"] += r.get("s", 0)
total = sum(by.values())
print("    instructions total = %d bytes (excludes snapshot data / metadata)" % total)
for k, v in by.most_common(12):
    print("      %-40s %10d  %5.1f%%" % (k, v, 100.0 * v / total))
PY
}

if [[ $DO_ANDROID -eq 1 ]]; then
  [[ $DO_BLANK -eq 1 ]] && apk_report blank "$BLANK"
  apk_report example_app "$ROOT/example_app"
  [[ "${SIZE_AOT:-1}" == 1 ]] && aot_breakdown example_app "$ROOT/example_app"
fi
if [[ $DO_IOS -eq 1 ]]; then
  if [[ "$(uname)" != "Darwin" ]]; then
    log "iOS: skipped (not macOS)"
  else
    [[ $DO_BLANK -eq 1 ]] && ios_report blank "$BLANK"
    ios_report example_app "$ROOT/example_app"
  fi
fi
log "==> report: $REPORT"
