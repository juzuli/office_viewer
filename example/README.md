# office_viewer example

The smallest host for [`office_viewer`](https://pub.dev/packages/office_viewer):
one dependency, **no engine registration**.

```bash
cd example
flutter pub get
flutter run
```

Use the app-bar menu to switch bundled samples (PDF, DOCX, XLSX, PPTX and the
legacy DOC / XLS / PPT files). Legacy files show an "unsupported" message until
the pure-Dart readers land in a later 0.1 prerelease.

For the fuller Leafpane host (file picker, zoom and page controls, password
flow), see [`../example_app/`](../example_app/).
