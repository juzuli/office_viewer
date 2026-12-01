## 0.1.1

Final release. This package is merged into [`office_viewer`](https://pub.dev/packages/office_viewer) 0.1; it is discontinued and will not be updated. Use `office_viewer: ^0.1.0` ([migration guide](https://github.com/juzuli/office_viewer/blob/main/docs/migration-0.1.md)).

* Conversion runs in a background isolate (`Isolate.run`), so large files no longer freeze the UI while they convert.
* The published package leaves out tests and tooling (`.pubignore`); the native prebuilds' provenance records their SHA-256 hashes.
* Depend on `office_viewer: ^0.0.12` and `office_viewer_engine_dart: ^0.1.2`.

## 0.1.0

* Initial release: `ConvertOfficeEngine` converts DOC / XLS / PPT to OOXML via
  Office Oxide FFI, then opens with `DartOfficeEngine` (`^0.1.1` for convert
  list/sheet layout fixes).
* Android arm64 + macOS arm64 + iOS XCFramework (device/sim dynamic prebuilds).
* iOS: `tool/build_ios_oxide.sh` builds a dynamic `OfficeOxide.xcframework`;
  Dart opens `OfficeOxide.framework/OfficeOxide`.
* View-only: temp convert path never overwrites the source file.
