#!/usr/bin/env bash
# Runs the pure-Dart subset of the suite as JavaScript in Chrome. These tests
# prove that the zip/CFB/PDF parsers, the inflate and CRC-32 code, the Office open pipeline, the number
# format engine and the EMF/WMF readers and DIB decoder compile and behave
# under dart2js, which the web build needs (it parses inline, without
# isolates).
#
#   tool/test_web.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec flutter test --platform chrome \
  test/platform/web_safe_int_test.dart \
  test/support/inflate_test.dart \
  test/support/ui_scheduler_test.dart \
  test/platform/web_runtime_test.dart \
  test/platform/web_backend_test.dart \
  test/engines/office/number_format_test.dart \
  test/engines/office/units_test.dart \
  test/engines/office/color_test.dart \
  test/engines/office/metafile/metafile_reader_test.dart \
  test/engines/pdf/dartpdf/syntax_test.dart \
  test/engines/pdf/dartpdf/filters_test.dart \
  test/engines/pdf/dartpdf/text_units_test.dart
