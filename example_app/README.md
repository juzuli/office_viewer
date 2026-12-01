# office_viewer example app

Demo app for the [`office_viewer`](../) package: Word, Excel,
PowerPoint, PDF (including a password-protected one) and the legacy DOC / XLS /
PPT formats on Android and iOS. Suitable for pub.dev listing
screenshots.

Its only dependency on the library is `office_viewer`: there is **no engine
registration**. File-picker extensions come from
`OfficeEngineRegistry.instance.supportedExtensions`, the password prompt,
loading and error states are the built-in ones, and zoom and page controls use
the controller's listenables.

Every bundled sample opens from the segmented control, including the legacy
DOC / XLS / PPT files (pure-Dart readers) and **Locked PDF**, whose password is
`open-sesame` (shown under the title).

## Run

```bash
flutter pub get
flutter run -d <android-arm64>   # or an iPhone
# or:
./tool/ios_run_fast.sh [device-id]
```

Tap the segmented samples, or **Open** for a device file (the picker offers
whatever the registry can open).

Bundled samples: see [`assets/SAMPLES.md`](assets/SAMPLES.md).

## Device smoke

`integration_test/samples_smoke_test.dart` opens every sample through the real
`OfficeDocumentView`, waits for the tiles, checks that they are not blank,
scrolls, zooms, switches parts and fails on any exception:

```bash
flutter test integration_test/samples_smoke_test.dart -d <emulator-id|macos>
```

`assets/pdf_corpus` is a symlink to `../../test/fixtures/pdf/corpus` used by the
PDF backend integration tests; it only exists in this repository host app and
is never part of the published package.
