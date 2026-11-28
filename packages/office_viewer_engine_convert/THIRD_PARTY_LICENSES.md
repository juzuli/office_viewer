# Third-party notices — office_viewer_engine_convert

## Office Oxide

- Project: [office_oxide](https://github.com/yfedoseev/office_oxide) (upstream)
- License: MIT OR Apache-2.0
- Use: native FFI convert of DOC / XLS / PPT → DOCX / XLSX / PPTX

The three native builds do **not** share one source. Where each came from:

| Path | ABI | Origin | SHA-256 |
|------|-----|--------|---------|
| `android/src/main/jniLibs/arm64-v8a/liboffice_oxide.so` | Android arm64-v8a | Prebuilt binary from the [SuiltaPico/office_oxide](https://github.com/SuiltaPico/office_oxide) fork, release `v0.1.2` (as recorded when the package was created; the download URL and build flags were not kept) | `f4cd2143…da3697e6b` |
| `ios/Frameworks/OfficeOxide.xcframework` | iOS arm64 device + arm64 simulator (dynamic framework) | Built from upstream [yfedoseev/office_oxide](https://github.com/yfedoseev/office_oxide) tag `v0.1.2` by `tool/build_ios_oxide.sh` (see `ios/Frameworks/PROVENANCE.md`) | see `ios/Frameworks/PROVENANCE.md` |
| `native/macos/arm64/lib/liboffice_oxide.dylib` | macOS Apple Silicon | Prebuilt binary from the SuiltaPico fork, release `v0.1.2` (per `tool/legacy_convert_spike/README.md`). **Repository only**: used by host tests, excluded from the pub tarball by `.pubignore` | `2c947fba…0243296` |

Unverified: whether the SuiltaPico `v0.1.2` release is source-identical to
upstream `v0.1.2`. Both carry the same license, but until the fork's tag is
diffed against upstream, treat the Android and macOS binaries as fork builds
and the iOS framework as an upstream build. Rebuilding Android and macOS from
the upstream tag (like iOS) would remove the question.

Rebuild iOS with `tool/build_ios_oxide.sh` (Office Oxide tag `v0.1.2`).

## Apache POI test fixtures

See [test/fixtures/PROVENANCE.md](test/fixtures/PROVENANCE.md). Apache License 2.0.
