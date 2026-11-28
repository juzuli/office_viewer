#!/usr/bin/env bash
# Web bundle report for example_app: what office_viewer adds to a web build and
# whether pdf.js stays lazy.
#
#   tool/size/web_size.sh [--no-build]
#
# Builds `flutter build web --release` (unless --no-build) and prints:
#   * main.dart.js raw and gzip-9 bytes (the code every visitor downloads),
#   * the pdf.js assets (raw and gzip-9) fetched only on the first PDF open,
#   * checks that the pdf.js files are shipped as assets and that
#     flutter_bootstrap.js does not preload them.
# Exit status: 0 ok, 1 a check failed, 3 build failed.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/example_app"
if [[ -f "$ROOT/.fvmrc" ]]; then
  VER="$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/.fvmrc" | head -n1)"
  [[ -n "$VER" && -d "$HOME/fvm/versions/$VER/bin" ]] && export PATH="$HOME/fvm/versions/$VER/bin:$PATH"
fi
bytes() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1"; }
gz() { gzip -9 -c "$1" | wc -c | tr -d ' '; }

LOG="$(mktemp "${TMPDIR:-/tmp}/office_viewer_web_build.XXXXXX")"
if [[ "${1:-}" != "--no-build" ]]; then
  (cd "$APP" && flutter pub get >/dev/null && flutter build web --release >"$LOG" 2>&1) || {
    tail -n 20 "$LOG"
    echo "FAILED: flutter build web" >&2
    exit 3
  }
fi

WEB="$APP/build/web"
PDFJS="$WEB/assets/packages/office_viewer/assets/web/pdfjs"
rc=0
echo "# web bundle (example_app, release)"
printf '%-34s %12s %12s\n' file raw gzip-9
for f in main.dart.js; do
  printf '%-34s %12d %12d\n' "$f" "$(bytes "$WEB/$f")" "$(gz "$WEB/$f")"
done
echo "# lazy: fetched on the first PDF open"
for f in pdf.min.mjs pdf.worker.min.mjs; do
  if [[ -f "$PDFJS/$f" ]]; then
    printf '%-34s %12d %12d\n' "$f" "$(bytes "$PDFJS/$f")" "$(gz "$PDFJS/$f")"
  else
    echo "FAILED: $f missing from the web build" >&2
    rc=1
  fi
done
if [[ -d "$PDFJS" ]]; then
  echo "pdf.js asset directory (all files): $(du -sk "$PDFJS" | cut -f1) KiB"
fi
if grep -q 'pdf.min.mjs' "$WEB/flutter_bootstrap.js" 2>/dev/null; then
  echo "FAILED: flutter_bootstrap.js preloads pdf.js" >&2
  rc=1
fi
exit $rc
