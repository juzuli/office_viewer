#!/bin/sh
# Regenerates the oracle JSON the XLS parity test compares against
# (test/fixtures/legacy/expected/*.xls.json) from the legacy XLS fixtures.
# Run from tool/oracle/office_oxide on a host with the Office Oxide native
# library (committed macOS arm64 prebuild, or OFFICE_OXIDE_LIB).
set -e
fixtures=../../../test/fixtures/legacy
out=$fixtures/expected
mkdir -p "$out"
dart run bin/dump_xls.dart "$fixtures/sample.xls" "$out/sample.xls.json"
for name in basic formats_and_formulas large_sst; do
  dart run bin/dump_xls.dart "$fixtures/synthetic/$name.xls" \
    "$out/synthetic_$name.xls.json"
done
