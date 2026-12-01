# office_viewer_engine_dart

> [!IMPORTANT]
> **Discontinued: this is the final release.** This package is merged into [`office_viewer`](https://pub.dev/packages/office_viewer) 0.1, which needs no engine packages and no registration. Use `office_viewer: ^0.1.0` instead; the [migration guide](https://github.com/juzuli/office_viewer/blob/main/docs/migration-0.1.md) shows the change.

Pure Dart OOXML engine for [`office_viewer`](https://pub.dev/packages/office_viewer):
**DOCX / XLSX / PPTX** on Android and iOS without native binaries.

MIT-licensed. Register after PDF.

## Register

```dart
OfficeEngineRegistry.instance
  ..clear()
  ..register(PdfOfficeEngine())
  ..register(DartOfficeEngine());
```

## Fidelity tiers (honest)

- **PPTX:** typical decks (shapes, text, images, basic fills). No animations /
  transitions / SmartArt / advanced effects.
- **XLSX:** data grids with cached formula values; limited conditional formatting;
  charts from cached values (basic).
- **DOCX:** linear documents; complex floats / multi-column / heavy tables may
  paginate differently from Word.

## Limitations

- Viewing only — no edit / search / print / macros / external resources.
- Password-protected OOXML → `PasswordRequiredError` (no decrypt in v1).
- Legacy `.doc` / `.xls` / `.ppt` → `UnsupportedFormatError`.
- Web/desktop not promised (code is mostly platform-neutral).

## License

MIT. Fonts: Liberation (OFL), Carlito (OFL), Caladea (OFL) — see
`THIRD_PARTY_LICENSES.md`.
