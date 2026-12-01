#!/bin/sh
# Regenerates the oracle JSON the DOC parity test compares against
# (test/fixtures/legacy/expected/*.doc.json) from the legacy DOC fixtures.
# Run from tool/oracle/office_oxide on a host with the Office Oxide native
# library (committed macOS arm64 prebuild, or OFFICE_OXIDE_LIB).
set -e
fixtures=../../../test/fixtures/legacy
out=$fixtures/expected
mkdir -p "$out"
dart run bin/dump_doc.dart "$fixtures/sample.doc" "$out/sample.doc.json"
for name in rich_textutil doc_features doc_fastsaved doc_sections; do
  dart run bin/dump_doc.dart "$fixtures/synthetic/$name.doc" \
    "$out/synthetic_$name.doc.json"
done
