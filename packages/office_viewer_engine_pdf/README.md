# office_viewer_engine_pdf

> [!IMPORTANT]
> **Discontinued: this is the final release.** This package is merged into [`office_viewer`](https://pub.dev/packages/office_viewer) 0.1, which needs no engine packages and no registration. Use `office_viewer: ^0.1.0` instead; the [migration guide](https://github.com/juzuli/office_viewer/blob/main/docs/migration-0.1.md) shows the change.

PDFium-backed PDF engine for [`office_viewer`](https://pub.dev/packages/office_viewer)
via [pdfrx](https://pub.dev/packages/pdfrx).

## Install

```bash
flutter pub add office_viewer office_viewer_engine_pdf
```

```dart
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer_engine_pdf/office_viewer_engine_pdf.dart';

OfficeEngineRegistry.instance.register(PdfOfficeEngine());

final controller = OfficeDocumentController();
await controller.load(DocumentSource.bytes(bytes, fileName: 'a.pdf'));
OfficeDocumentView(controller: controller);
```

Register this engine **before** any Office engine so PDFs never hit the
OOXML stack.

Supports `OfficeFormat.pdf` on **Android and iOS** only.
