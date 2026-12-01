# Third-party notices: office_oxide oracle

## Office Oxide

- Project: [office_oxide](https://github.com/yfedoseev/office_oxide) (upstream)
- License: MIT OR Apache-2.0
- Use: native FFI conversion of DOC / XLS / PPT to DOCX / XLSX / PPTX, as a
  dev-time reference for legacy-reader parity tests. Not shipped.

| Path | Platform | Origin | SHA-256 |
|------|----------|--------|---------|
| `native/macos/arm64/lib/liboffice_oxide.dylib` | macOS Apple Silicon | Prebuilt binary from the [SuiltaPico/office_oxide](https://github.com/SuiltaPico/office_oxide) fork, release `v0.1.2` (per `tool/legacy_convert_spike/README.md`) | `2c947fba...0243296` |

Unverified: whether the SuiltaPico `v0.1.2` release is source-identical to
upstream `v0.1.2`. Both carry the same license; treat the binary as a fork
build. Rebuilding it from the upstream tag would remove the question.

The Android `.so` and the iOS `OfficeOxide.xcframework` that the former
`office_viewer_engine_convert` package shipped are gone: legacy formats are
read in pure Dart from `office_viewer` 0.1 on (see `docs/roadmap-0.1.md`).
They remain available in git history (tag `r1-base`).

## Apache POI test fixtures

See [../../../test/fixtures/legacy/PROVENANCE.md](../../../test/fixtures/legacy/PROVENANCE.md).
Apache License 2.0.
