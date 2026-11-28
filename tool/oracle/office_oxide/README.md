# office_oxide oracle (dev only)

A standalone Dart package that is **not** part of `office_viewer` and is never
published or shipped. It wraps the [Office Oxide](https://github.com/yfedoseev/office_oxide)
native library so the pure-Dart legacy readers (DOC/XLS/PPT, phase P5) can be
checked against a reference: convert the same legacy file with Office Oxide and
compare the resulting OOXML structure with what the Dart reader produces.

```bash
cd tool/oracle/office_oxide
dart pub get
dart run bin/convert.dart ../../../test/fixtures/legacy/sample.doc /tmp/sample.docx
dart test            # conversion tests run on macOS arm64, skip elsewhere
dart analyze
```

The native library is the committed macOS arm64 prebuild
(`native/macos/arm64/lib/liboffice_oxide.dylib`); set `OFFICE_OXIDE_LIB` to use
another build. Fixtures live in `test/fixtures/legacy/` at the repo root.
Licenses and provenance: [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
