## 0.0.4

Final release. This package is merged into [`office_viewer`](https://pub.dev/packages/office_viewer) 0.1; it is discontinued and will not be updated. Use `office_viewer: ^0.1.0` ([migration guide](https://github.com/juzuli/office_viewer/blob/main/docs/migration-0.1.md)).

* A missing and a rejected password both surface as `PasswordRequiredError`; the message says the password was incorrect when one was supplied (pdfrx's `PdfPasswordException` is caught by type).
* A tile requested after the document is closed (a late request from a disposed view) returns a 1x1 transparent tile instead of an error.
* pdfrx is initialised (`pdfrxFlutterInitialize`) on first use.
* Depend on `office_viewer: ^0.0.12`.

## 0.0.3

* Shorten/expand `pubspec` description into the 60–180 character pub.dev band.
* Depend on `office_viewer: ^0.0.8` (current public API floor).

## 0.0.2

* Require Flutter `>=3.47.0` and Dart `>=3.12.0`.
* Depend on `pdfrx: ^2.5.0` (BGRA pixel buffers).

## 0.0.1

* Initial release: PDFium-backed PDF engine via pdfrx for office_viewer.
