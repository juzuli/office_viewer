#!/usr/bin/env bash
# Publish office_viewer to pub.dev (or dry-run with --dry-run).
#
# office_viewer is one package: the former engine packages
# (office_viewer_engine_pdf / _dart / _convert) were merged into it in 0.1.
#
# Usage:
#   ./tool/publish.sh --dry-run   # validate the package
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

echo "==> Checking docs"
dart run tool/check_docs.dart

echo "==> Publishing office_viewer from repo root"
flutter pub publish "$@"

echo "==> Done"
