# End-to-end tests

This project is Flutter/mobile, not a web app — Playwright does not apply.

| Path | What |
| --- | --- |
| `test/controller/e2e_flows_test.dart` | Host flow specs (FakeOfficeEngine): controller load / part / zoom / error flows; the rest of `test/controller/` covers status, passwords, navigation, zoom, search, selection |
| `test/view/view_characterization_test.dart` | `CHAR-*` widget tests pinning the current `OfficeDocumentView` behaviour (the P2b checklist) |
| `test/view/view_goldens_test.dart` | Two goldens (paged, sheet) of the current view; `--tags golden`, macOS only |
| `example_app/integration_test/viewer_smoke_test.dart` | Device smoke (F01–F05) against the example app: Word / Excel / PDF / PowerPoint samples, part switch, zoom buttons |
| `example_app/test/fake_fallback_banner_test.dart` | F01-N1 example app chrome with `FakeOfficeEngine` |
| `test/engines/{office,pdf}/` | Office and PDF engine tests (moved from the former engine packages) |

There is no separate `e2e/` test file any more: the former
`e2e/f01_controller_flows_test.dart` was a duplicate of
`test/controller/e2e_flows_test.dart` and was removed.

The pub sample in `example/` has no tests; device smoke runs against `example_app/`.

```bash
# Host
flutter test test/
flutter test --tags golden        # goldens (macOS)

# Android or iOS device
cd example_app && flutter test integration_test/viewer_smoke_test.dart -d <device-id>
```
