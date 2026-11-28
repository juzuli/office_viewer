#!/usr/bin/env bash
# Publish core + engines to pub.dev (or dry-run with --dry-run).
#
# Order: office_viewer -> office_viewer_engine_pdf -> office_viewer_engine_dart
#        -> office_viewer_engine_convert
# (engines depend on the published core; convert depends on dart).
#
# Usage:
#   ./tool/publish.sh --dry-run   # validate every package
#   ./tool/publish.sh --force     # publish for real (maintainer only)
#
# Flutter discovery: $FLUTTER_PATH (a bin dir) if set, else the version pinned
# in .fvmrc under ~/fvm/versions/<ver>/bin, else `flutter` already on PATH.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -n "${FLUTTER_PATH:-}" ]]; then
  export PATH="$FLUTTER_PATH:$PATH"
elif [[ -f .fvmrc ]]; then
  FVM_VER="$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' .fvmrc | head -n1)"
  if [[ -n "$FVM_VER" && -d "$HOME/fvm/versions/$FVM_VER/bin" ]]; then
    export PATH="$HOME/fvm/versions/$FVM_VER/bin:$PATH"
  fi
fi
command -v flutter >/dev/null || {
  echo "flutter not found: set FLUTTER_PATH, install the .fvmrc version, or put flutter on PATH." >&2
  exit 1
}
echo "==> Using $(command -v flutter)"

echo "==> Publishing office_viewer from repo root"
flutter pub publish "$@"

# Root .pubignore lists "packages/", which also hides nested package files
# during `pub publish`. Move it aside for the nested publishes only.
IGNORE="$ROOT/.pubignore"
BACKUP="$ROOT/.pubignore.publish_bak"
if [[ -f "$BACKUP" ]]; then
  echo "Found leftover $BACKUP; restore or delete it first." >&2
  exit 1
fi
cleanup() {
  if [[ -f "$BACKUP" ]]; then
    mv "$BACKUP" "$IGNORE"
  fi
}
trap cleanup EXIT
[[ -f "$IGNORE" ]] && mv "$IGNORE" "$BACKUP"

for pkg in office_viewer_engine_pdf office_viewer_engine_dart office_viewer_engine_convert; do
  echo "==> Publishing $pkg (root .pubignore temporarily moved)"
  (cd "$ROOT/packages/$pkg" && flutter pub publish "$@")
done

echo "==> Done"
