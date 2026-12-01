#!/bin/sh
# Regenerates the oracle JSON the PPT parity test compares against
# (test/fixtures/legacy/expected/*.ppt.json) from the legacy PPT fixtures.
# Run from tool/oracle/office_oxide on a host with the Office Oxide native
# library (committed macOS arm64 prebuild, or OFFICE_OXIDE_LIB).
set -e
fixtures=../../../test/fixtures/legacy
out=$fixtures/expected
mkdir -p "$out"
dart run bin/dump_ppt.dart "$fixtures/sample.ppt" "$out/sample.ppt.json"
for name in text_deck shapes_deck; do
  dart run bin/dump_ppt.dart "$fixtures/synthetic/$name.ppt" \
    "$out/synthetic_$name.ppt.json"
done
