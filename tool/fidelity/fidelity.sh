#!/bin/sh
# Fidelity scoreboard CLI (see docs/fidelity.md).
#
#   tool/fidelity/fidelity.sh check   [filter]   score the corpus, print the scoreboard
#   tool/fidelity/fidelity.sh update  [filter]   ... and rewrite baseline.json + docs/fidelity.md
#   tool/fidelity/fidelity.sh refresh [filter]   re-create frozen reference images
#
# `filter` is a substring of the corpus entry name (e.g. `docx`, `tabs`).
# Run from the repository root with Flutter on PATH.
set -eu
cd "$(dirname "$0")/../.."
mode="${1:-check}"
filter="${2:-}"
FIDELITY_MODE="$mode" FIDELITY_FILTER="$filter" \
  flutter test tool/fidelity/run_test.dart --reporter expanded
