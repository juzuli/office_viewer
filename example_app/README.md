# Leafpane example

Demo host for Leafpane’s [`office_viewer`](../) package: Word, Excel,
PowerPoint and PDF on Android and iOS. Suitable for pub.dev listing
screenshots.

Its only dependency on the library is `office_viewer`: there is **no engine
registration**. File-picker extensions come from
`OfficeEngineRegistry.instance.supportedExtensions`, the password prompt,
loading and error states are the built-in ones, and zoom and page controls use
the controller's listenables.

Legacy DOC / XLS / PPT samples are kept in the segmented control. Until the
pure-Dart legacy readers land (a later 0.1 prerelease) they show a "Not
available yet" card instead of a document.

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
