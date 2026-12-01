#!/usr/bin/env bash
# Size gate: how much does adding `office_viewer` add to a Flutter app?
#
#   tool/size/measure.sh [--skip-android] [--skip-ios] [--skip-macos] [--skip-blank] [--no-enforce]
#
# Builds two throwaway apps outside the repo (so nothing in example_app, its
# sample documents or the pdf_corpus symlink can leak into the numbers):
#   blank  - `flutter create --empty`, a Material "hello" app
#   with   - the same app + `office_viewer` (path dependency) and one tiny
#            OfficeDocumentView usage, so the built-in engines are not
#            tree-shaken away.
# and compares release builds:
#   Android arm64: `flutter build apk --release --target-platform android-arm64`
#                  (+ `appbundle`; + real `bundletool get-size` when
#                  bundletool is on PATH or $BUNDLETOOL points at a jar)
#   iOS:           `flutter build ios --release --no-codesign` (arm64
#                  Runner.app), on macOS hosts with the iOS platform installed.
#   macOS:         `flutter build macos --release`; the arm64 slices are the
#                  iOS proxy where iOS itself cannot be built.
#
# "Compressed" = zlib-9 per archive entry (what a store download transfers).
#
# Budgets (override with env): ANDROID_BUDGET_BYTES (default 3,000,000 B added
# download), IOS_BUDGET_BYTES (default 4,000,000 B added to the iOS app; applied
# to the macOS arm64 proxy only when iOS itself cannot be built).
# Exit status: 0 within budget, 1 over budget, 2 usage, 3 build/tool failure
# (unless --no-enforce, which only reports).
#
# Output: build/size/ (override SIZE_OUT): report.txt, summary.json,
# per-app build logs and analyze-size JSON. SIZE_WORK keeps the throwaway apps
# between runs (default: a fresh temp dir). Flutter: $FLUTTER_PATH, else .fvmrc
# under ~/fvm/versions, else PATH.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HERE="$ROOT/tool/size"
OUT="${SIZE_OUT:-$ROOT/build/size}"
WORK="${SIZE_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/office_viewer_size.XXXXXX")}"
ANDROID_BUDGET_BYTES="${ANDROID_BUDGET_BYTES:-3000000}"
IOS_BUDGET_BYTES="${IOS_BUDGET_BYTES:-4000000}"
DO_ANDROID=1 DO_IOS=1 DO_MACOS=1 DO_BLANK=1 ENFORCE=1
for a in "$@"; do
  case "$a" in
    --skip-android) DO_ANDROID=0 ;;
    --skip-ios) DO_IOS=0 ;;
    --skip-macos) DO_MACOS=0 ;;
    --skip-blank) DO_BLANK=0 ;;
    --no-enforce) ENFORCE=0 ;;
    *) echo "unknown flag: $a" >&2; exit 2 ;;
  esac
done

if [[ -n "${FLUTTER_PATH:-}" ]]; then
  export PATH="$FLUTTER_PATH:$PATH"
elif [[ -f "$ROOT/.fvmrc" ]]; then
  VER="$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/.fvmrc" | head -n1)"
  [[ -n "$VER" && -d "$HOME/fvm/versions/$VER/bin" ]] && export PATH="$HOME/fvm/versions/$VER/bin:$PATH"
fi
command -v flutter >/dev/null || { echo "flutter not found" >&2; exit 3; }
command -v python3 >/dev/null || { echo "python3 not found" >&2; exit 3; }

mkdir -p "$OUT"
REPORT="$OUT/report.txt"
: > "$REPORT"
FAILED=0
log() { echo "$@" | tee -a "$REPORT"; }
fail() { log "FAILED: $*"; FAILED=1; }
bytes() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1"; }

log "# office_viewer size gate  ($(date -u +%Y-%m-%dT%H:%M:%SZ))"
log "flutter: $(flutter --version 2>/dev/null | head -n1)"
log "work dir: $WORK"

# ------------------------------------------------------------------ the apps
BLANK_MAIN="import 'package:flutter/material.dart';

void main() => runApp(
  const MaterialApp(home: Scaffold(body: Center(child: Text('size baseline')))),
);
"
WITH_MAIN="import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:office_viewer/office_viewer.dart';

// One tiny usage: enough that the built-in engines stay in the build.
void main() => runApp(const _App());

class _App extends StatefulWidget {
  const _App();
  @override
  State<_App> createState() => _AppState();
}

class _AppState extends State<_App> {
  final controller = OfficeDocumentController();

  @override
  void initState() {
    super.initState();
    controller.load(DocumentSource.bytes(Uint8List(0), fileName: 'a.pdf'));
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(body: OfficeDocumentView(controller: controller)),
  );
}
"

make_app() { # make_app <dir> <with|blank>
  local dir="$1" kind="$2"
  [[ -d "$dir" ]] && return 0
  log "==> creating $kind app"
  (cd "$WORK" && flutter create --empty --project-name "size_$kind" \
    --platforms=android,ios,macos --org dev.sizegate "$(basename "$dir")" \
    >"$OUT/$kind-create.log" 2>&1) || { fail "flutter create ($kind)"; return 1; }
  if [[ "$kind" == with ]]; then
    printf '%s' "$WITH_MAIN" > "$dir/lib/main.dart"
    (cd "$dir" && flutter pub add office_viewer --path "$ROOT" \
      >>"$OUT/$kind-create.log" 2>&1) || { fail "flutter pub add ($kind)"; return 1; }
  else
    printf '%s' "$BLANK_MAIN" > "$dir/lib/main.dart"
  fi
}

BLANK="$WORK/blank_app"
WITH="$WORK/with_app"
[[ $DO_BLANK -eq 1 ]] && { make_app "$BLANK" blank || true; }
make_app "$WITH" with || true

# ------------------------------------------------- web-only assets stay out
# pdf.js lives in assets/web/pdfjs/ with `platforms: [web]` (pubspec.yaml), so
# no mobile or desktop build may contain it. Fails the gate if one does.
assert_no_pdfjs() { # assert_no_pdfjs <label> <android|ios|macos> <apk|app path>
  local label="$1" kind="$2" target="$3" hits
  if [[ "$kind" == android ]]; then
    hits=$(unzip -l "$target" 2>/dev/null | grep -ci 'pdfjs\|pdf\.min\.mjs\|pdf\.worker')
  else
    hits=$(find "$target" \( -iname '*pdfjs*' -o -iname 'pdf.min.mjs' -o -iname 'pdf.worker*' \) | wc -l | tr -d ' ')
  fi
  if [[ "${hits:-0}" -gt 0 ]]; then
    fail "[$label] $kind build contains $hits pdf.js (web-only) asset entries"
  else
    log "[$label] $kind build: no pdf.js assets (web-only assets stay out)"
  fi
}

# --------------------------------------------------------------------- android
build_android() { # build_android <label> <dir>
  local label="$1" dir="$2" apk
  log "==> [$label] flutter build apk --release --target-platform android-arm64"
  (cd "$dir" && flutter pub get >/dev/null 2>&1 &&
    flutter build apk --release --target-platform android-arm64 \
      --analyze-size >"$OUT/$label-apk-build.log" 2>&1)
  apk="$dir/build/app/outputs/flutter-apk/app-release.apk"
  if [[ ! -f "$apk" ]]; then
    tail -n 12 "$OUT/$label-apk-build.log" | sed 's/^/    /' | tee -a "$REPORT"
    fail "android build ($label)"
    return 1
  fi
  cp "$apk" "$OUT/$label-arm64.apk"
  assert_no_pdfjs "$label" android "$apk"
  python3 "$HERE/components.py" android "$apk" "$OUT/$label-android.json" || { fail "android components ($label)"; return 1; }
  local summary
  summary=$(sed -n 's/.*analysis can be found at: //p' "$OUT/$label-apk-build.log" | tail -n1)
  [[ -n "$summary" && -f "$summary" ]] && cp "$summary" "$OUT/$label-apk-analysis.json"
  # App bundle (what Play builds the download from).
  log "==> [$label] flutter build appbundle --release --target-platform android-arm64"
  (cd "$dir" && flutter build appbundle --release --target-platform android-arm64 \
    >"$OUT/$label-aab-build.log" 2>&1)
  local aab="$dir/build/app/outputs/bundle/release/app-release.aab"
  if [[ -f "$aab" ]]; then
    cp "$aab" "$OUT/$label-arm64.aab"
    log "[$label] appbundle: $(bytes "$aab") bytes"
  else
    log "[$label] appbundle build unavailable (see $OUT/$label-aab-build.log)"
  fi
}

# Dart AOT size per package, from the snapshot's instruction-size dump.
aot_breakdown() { # aot_breakdown <label> <dir>
  local label="$1" dir="$2" sizes="$OUT/$1-aot-sizes.json"
  rm -f "$sizes"
  (cd "$dir" && flutter build apk --release --target-platform android-arm64 \
    --split-debug-info="$OUT/$label-symbols" \
    --extra-gen-snapshot-options="--print-instructions-sizes-to=$sizes" \
    >"$OUT/$label-aot-build.log" 2>&1)
  [[ -f "$sizes" ]] || { log "[$label] AOT per-package breakdown unavailable"; return; }
  python3 - "$sizes" "$OUT/$label-aot.json" <<'PY'
import json, sys, collections
rows = json.load(open(sys.argv[1]))
by = collections.Counter()
for r in rows:
    lib = r.get("l") or ""
    if lib.startswith("package:"):
        by[lib[len("package:"):].split("/")[0]] += r.get("s", 0)
    elif lib.startswith("dart:"):
        by[lib] += r.get("s", 0)
    else:
        by[lib or "(stubs/other)"] += r.get("s", 0)
json.dump(by.most_common(), open(sys.argv[2], "w"))
PY
}

# ----------------------------------------------------------------------- macos
build_macos() { # build_macos <label> <dir>
  local label="$1" dir="$2"
  log "==> [$label] flutter build macos --release"
  (cd "$dir" && flutter pub get >/dev/null 2>&1 &&
    flutter build macos --release >"$OUT/$label-macos-build.log" 2>&1)
  local app
  app=$(ls -d "$dir"/build/macos/Build/Products/Release/*.app 2>/dev/null | head -n1)
  if [[ -z "$app" ]]; then
    tail -n 12 "$OUT/$label-macos-build.log" | sed 's/^/    /' | tee -a "$REPORT"
    fail "macOS build ($label)"
    return 1
  fi
  assert_no_pdfjs "$label" macos "$app"
  python3 "$HERE/components.py" macos "$app" "$OUT/$label-macos.json" || { fail "macOS components ($label)"; return 1; }
}

# ------------------------------------------------------------------------- ios
build_ios() { # build_ios <label> <dir>
  local label="$1" dir="$2" app
  log "==> [$label] flutter build ios --release --no-codesign"
  (cd "$dir" && flutter pub get >/dev/null 2>&1 &&
    flutter build ios --release --no-codesign >"$OUT/$label-ios-build.log" 2>&1)
  app="$dir/build/ios/iphoneos/Runner.app"
  if [[ ! -d "$app" ]]; then
    tail -n 12 "$OUT/$label-ios-build.log" | sed 's/^/    /' | tee -a "$REPORT"
    log "[$label] iOS build unavailable on this host; the macOS proxy applies"
    return 1
  fi
  assert_no_pdfjs "$label" ios "$app"
  python3 "$HERE/components.py" ios "$app" "$OUT/$label-ios.json" || { fail "iOS components ($label)"; return 1; }
}

# ------------------------------------------------------------------- bundletool
bundletool_total() { # bundletool_total <aab>  -> prints max download bytes or ""
  local aab="$1" bt=""
  if [[ -n "${BUNDLETOOL:-}" && -f "$BUNDLETOOL" ]]; then bt="java -jar $BUNDLETOOL"
  elif command -v bundletool >/dev/null; then bt="bundletool"; fi
  [[ -z "$bt" ]] && return 0
  local apks="$OUT/$(basename "$aab" .aab).apks"
  rm -f "$apks"
  $bt build-apks --bundle="$aab" --output="$apks" --mode=universal >/dev/null 2>&1 || return 0
  $bt get-size total --apks="$apks" 2>/dev/null | tail -n1 | awk -F, '{print $NF}' || true
}

if [[ $DO_ANDROID -eq 1 ]]; then
  [[ $DO_BLANK -eq 1 && -d "$BLANK" ]] && build_android blank "$BLANK"
  [[ -d "$WITH" ]] && build_android with "$WITH"
  [[ "${SIZE_AOT:-1}" == 1 && -d "$WITH" ]] && aot_breakdown with "$WITH"
fi
if [[ $DO_IOS -eq 1 && "$(uname)" == Darwin ]]; then
  rm -f "$OUT/blank-ios.json" "$OUT/with-ios.json"
  [[ $DO_BLANK -eq 1 && -d "$BLANK" ]] && build_ios blank "$BLANK"
  [[ -d "$WITH" ]] && build_ios with "$WITH"
fi
if [[ $DO_MACOS -eq 1 && "$(uname)" == Darwin ]]; then
  [[ $DO_BLANK -eq 1 && -d "$BLANK" ]] && build_macos blank "$BLANK"
  [[ -d "$WITH" ]] && build_macos with "$WITH"
elif [[ $DO_MACOS -eq 1 ]]; then
  log "macOS: skipped (not macOS)"
fi

# ---------------------------------------------------------------------- report
python3 - "$OUT" "$ANDROID_BUDGET_BYTES" "$IOS_BUDGET_BYTES" <<'PY' | tee -a "$REPORT"
import json, os, sys
out, a_budget, i_budget = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
def load(n):
    p = os.path.join(out, n)
    return json.load(open(p)) if os.path.exists(p) else None
def tot(d, f): return sum(c[f] for c in d["components"].values())
summary = {}

def table(title, w, b, fields):
    print("\n%s (with minus blank, bytes)" % title)
    print("    %-40s %s" % ("component", " ".join("%14s" % f for f in fields)))
    keys = sorted(set(w["components"]) | set(b["components"]),
                  key=lambda k: -(w["components"].get(k, {}).get(fields[-1], 0) - b["components"].get(k, {}).get(fields[-1], 0)))
    for k in keys:
        cw = w["components"].get(k, {}); cb = b["components"].get(k, {})
        d = [cw.get(f, 0) - cb.get(f, 0) for f in fields]
        if any(d):
            print("    %-40s %s" % (k, " ".join("%+14d" % x for x in d)))
    print("    %-40s %s" % ("TOTAL", " ".join("%+14d" % (tot(w, f) - tot(b, f)) for f in fields)))

aw, ab = load("with-android.json"), load("blank-android.json")
if aw and ab:
    table("Android arm64 APK components", aw, ab, ["raw", "compressed"])
    summary["android"] = {
        "blank_apk_bytes": ab["file_bytes"], "with_apk_bytes": aw["file_bytes"],
        "delta_apk_bytes": aw["file_bytes"] - ab["file_bytes"],
        "blank_compressed": tot(ab, "compressed"), "with_compressed": tot(aw, "compressed"),
        "delta_compressed": tot(aw, "compressed") - tot(ab, "compressed"),
        "budget_bytes": a_budget,
    }
    print("\nAndroid arm64 APK: blank %d B, with office_viewer %d B (+%d B)" % (
        ab["file_bytes"], aw["file_bytes"], aw["file_bytes"] - ab["file_bytes"]))
    print("Android estimated download: blank %d B, with %d B (+%d B)" % (
        tot(ab, "compressed"), tot(aw, "compressed"), tot(aw, "compressed") - tot(ab, "compressed")))
    bs = {x: os.path.getsize(os.path.join(out, x + "-arm64.aab")) for x in ("blank", "with")
          if os.path.exists(os.path.join(out, x + "-arm64.aab"))}
    if len(bs) == 2:
        print("appbundle (.aab): blank %d B, with %d B (+%d B)" % (bs["blank"], bs["with"], bs["with"] - bs["blank"]))
        summary["android"]["delta_aab_bytes"] = bs["with"] - bs["blank"]
aot = load("with-aot.json")
if aot:
    total = sum(v for _, v in aot)
    print("\nDart AOT instructions per package in the with-app (%d B total):" % total)
    for k, v in aot[:10]:
        print("    %-38s %10d  %5.1f%%" % (k, v, 100.0 * v / total))

iw, ib = load("with-ios.json"), load("blank-ios.json")
if iw and ib:
    table("iOS Runner.app components (arm64)", iw, ib, ["raw", "compressed"])
    summary["ios"] = {
        "delta_raw": tot(iw, "raw") - tot(ib, "raw"),
        "delta_compressed": tot(iw, "compressed") - tot(ib, "compressed"),
        "budget_bytes": i_budget,
    }
    print("\niOS Runner.app: blank %d B, with office_viewer %d B (+%d B); compressed +%d B" % (
        tot(ib, "raw"), tot(iw, "raw"), tot(iw, "raw") - tot(ib, "raw"),
        tot(iw, "compressed") - tot(ib, "compressed")))

mw, mb_ = load("with-macos.json"), load("blank-macos.json")
if mw and mb_:
    table("macOS .app components (universal, then arm64 slices)", mw, mb_,
          ["raw", "compressed", "raw_arm64", "compressed_arm64"])
    summary["macos"] = {
        "delta_raw": tot(mw, "raw") - tot(mb_, "raw"),
        "delta_compressed": tot(mw, "compressed") - tot(mb_, "compressed"),
        "delta_raw_arm64": tot(mw, "raw_arm64") - tot(mb_, "raw_arm64"),
        "delta_compressed_arm64": tot(mw, "compressed_arm64") - tot(mb_, "compressed_arm64"),
        "budget_bytes": i_budget,
    }
json.dump(summary, open(os.path.join(out, "summary.json"), "w"), indent=1)
PY

if [[ -f "$OUT/with-arm64.aab" ]]; then
  bt_with=$(bundletool_total "$OUT/with-arm64.aab")
  bt_blank=$(bundletool_total "$OUT/blank-arm64.aab")
  if [[ -n "$bt_with" && -n "$bt_blank" ]]; then
    log "bundletool get-size total (universal): blank $bt_blank B, with $bt_with B (+$((bt_with - bt_blank)) B)"
  fi
fi

echo | tee -a "$REPORT" >/dev/null
if [[ ! -f "$OUT/summary.json" ]] || ! grep -q '"android"\|"ios"\|"macos"' "$OUT/summary.json"; then
  FAILED=1
fi
python3 "$HERE/components.py" budget "$OUT/summary.json" | tee -a "$REPORT"
BUDGET_RC=${PIPESTATUS[0]}
log "==> report: $REPORT"
if [[ $ENFORCE -eq 1 ]]; then
  [[ $BUDGET_RC -ne 0 ]] && exit 1
  [[ $FAILED -ne 0 ]] && exit 3
fi
exit 0
