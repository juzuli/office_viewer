# Contributing

Thanks for helping with `office_viewer`. It is **one pub package**
([`office_viewer`](https://pub.dev/packages/office_viewer)): PDF, Office
formats, the controller and the view all live in `lib/`. The old
`office_viewer_engine_*` packages were merged into it in 0.1 (see
[`docs/migration-0.1.md`](docs/migration-0.1.md)); the roadmap is
[`docs/roadmap-0.1.md`](docs/roadmap-0.1.md).

```
lib/office_viewer.dart          public API
lib/engine_support.dart         helpers for custom-engine authors
lib/testing.dart                FakeOfficeEngine for host tests
lib/src/api/                    engine/handle base classes, tiles, parts, text, links, errors
lib/src/controller/             OfficeDocumentController, search, selection, zoom, status
lib/src/engines/defaults.dart   the built-in engines, registered on first use
lib/src/engines/pdf/            PdfEngine: backend/ (OS renderers over a Pigeon channel), dartpdf/ (parser, security, text, writer)
lib/src/engines/office/         OfficeSuiteEngine: container/, ooxml/, legacy/ (xls, doc, ppt, odraw), model/, paint/, fonts/, pipeline/
lib/src/view/                   the custom viewport, tile pipeline, overlays, semantics
android/  darwin/               plugin glue: Kotlin PdfRenderer backend, Swift CoreGraphics backend (iOS + macOS)
tool/oracle/office_oxide/       dev-only reference converter for parity tests, NOT part of the package or any app
```

```bash
flutter pub get && flutter analyze && flutter test
```

The toolchain is pinned in [`.fvmrc`](.fvmrc) (Flutter 3.47.3 / Dart 3.13). CI
([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) runs for the root and
the examples: `dart format --output=none --set-exit-if-changed lib test tool/check_docs.dart`,
`flutter analyze`, `dart run tool/check_docs.dart`, `flutter test`; plus the
`example_app` host tests, and on macOS the golden tests and the Office Oxide
oracle's tests. Run the same locally before opening a PR.

pub.dev scores with the newest stable Flutter rather than the pinned one, so the
**Pub score** workflow ([`.github/workflows/pub-score.yml`](.github/workflows/pub-score.yml))
runs `flutter analyze --fatal-infos lib` and pana on the latest stable on every
PR, on `main` and weekly, and fails when any pub point is lost (a deprecation in
a new Flutter release, a dependency constraint that excludes a new major
version). To reproduce it locally, see "Pub score" in
[`docs/releasing-0.1.0.md`](docs/releasing-0.1.0.md).

Tests live in `test/`: `api/` (public types, registry, detection),
`controller/`, `view/`, `support/` (engine-support helpers), and
`engines/office/` (incl. `legacy/`) and `engines/pdf/`. Wall-clock perf tests carry the `perf` tag and are skipped by default (`flutter test --tags perf --run-skipped`).
Fixtures are in `test/fixtures/{office,pdf,legacy}/`, each with a
`PROVENANCE.md`.

Golden images live in `test/view/goldens/` and only run under the `golden` tag
(`flutter test --tags golden`; skipped by default on non-macOS). Regenerate with
`flutter test --tags golden --update-goldens test/view/view_goldens_test.dart`.

Other tooling: `dart run tool/check_docs.dart` (README / engine-matrix drift
check) and `tool/size/measure.sh` (the size gate: exits non-zero when the added
download exceeds 3 MB on Android or 4 MB on the iOS proxy; see
[`docs/size.md`](docs/size.md)). The size-budget workflow runs it on PRs.

## Example hosts

Full example app:

```bash
cd example_app
flutter pub get
flutter run -d <android-or-ios-device>
```

Neither example registers engines: they depend only on `office_viewer`.
Bundled samples: [`example_app/README.md`](example_app/README.md). Pub sample:
[`example/`](example/).

Device smoke (opens every bundled sample through the real UI, scrolls, zooms,
switches parts, checks the tiles are not blank):

```bash
cd example_app
flutter test integration_test/samples_smoke_test.dart -d <emulator-id|macos>
```

## Writing an engine

Extend `OfficeEngine` / `OfficeDocumentHandle` (not `implements`: later 0.1.x
releases add members with defaults) and use `package:office_viewer/engine_support.dart`
for I/O, isolates, caching and search. The contract is in
[`docs/engine-contract.md`](docs/engine-contract.md). Register custom engines
with `OfficeEngineRegistry.instance.register(...)`; they take precedence over
the built-ins.

## Legacy-format oracle (dev only)

[`tool/oracle/office_oxide/`](tool/oracle/office_oxide/) is a standalone Dart
package that wraps the Office Oxide native library to convert DOC / XLS / PPT to
OOXML. The pure-Dart legacy readers are compared against it in the oracle
parity tests. It is never published, no app ships it, and `office_viewer` does
not depend on it:

```bash
cd tool/oracle/office_oxide
dart pub get
dart run bin/convert.dart ../../../test/fixtures/legacy/sample.doc /tmp/out.docx
dart test        # conversion tests need the macOS arm64 prebuild
```

## After merging to `main` (maintainers)

Run this checklist whenever user-facing or publishable code lands on `main`.
Skip items that truly do not apply; do not skip the **Docs sync** or **Pub
example** rows if install instructions changed. Publishing (pub.dev, GitHub
releases) needs the maintainer's explicit go-ahead.

In Cursor, run the custom command **`/post-merge-main`**
([`.cursor/commands/post-merge-main.md`](.cursor/commands/post-merge-main.md))
to have the agent walk this list.

### 1. Quality gate
- [ ] On `main`: `flutter pub get && flutter analyze && flutter test`
- [ ] Smoke [`example/`](example/) and/or [`example_app/`](example_app/) on a device if viewers/engines changed

### 2. Version & changelog
- [ ] Bump the version (`pubspec.yaml`, `android/build.gradle.kts`, `darwin/office_viewer.podspec`)
- [ ] Update `CHANGELOG.md`
- [ ] `pubspec.yaml` **description** is **60-180** characters (pub points; `tool/check_docs.dart` checks it)

### 3. Docs sync (easy to miss)
- [ ] [`README.md`](README.md): Install, Support matrix, Engines, Limitations
- [ ] [`docs/migration-0.1.md`](docs/migration-0.1.md) and [`docs/engine-contract.md`](docs/engine-contract.md) if the public API changed
- [ ] **Pub example** [`example/`](example/) matches what README tells users to install. `example_app/` alone is **not** enough: it is not on pub.dev
- [ ] Remove stale wording

### 4. Publish to pub.dev

```bash
# dry-run first
./tool/publish.sh --dry-run

# or publish for real
./tool/publish.sh --force
```

The script finds Flutter via `$FLUTTER_PATH` (a `bin` dir) if set, else the
version pinned in [`.fvmrc`](.fvmrc) under `~/fvm/versions/<ver>/bin`, else
`flutter` on `PATH`, runs the docs check, then publishes the single package.
The manual **Release dry-run** GitHub workflow runs the same dry-run in CI.

- [ ] Confirm the new version on pub.dev
- [ ] Wait for scores / "Package validation": description length, LICENSE, README, CHANGELOG

### 5. GitHub Release
- [ ] Tag matches the version, e.g. `v0.1.0`
- [ ] If `gh release create` fails with **workflow** scope: `gh auth refresh -h github.com -s workflow`

### 6. Downstream hosts (when relevant)
- [ ] YChat / other apps: bump to the new `^` pin, delete their engine registration code
- [ ] Delete merged feature branches if still remote

The old `office_viewer_engine_pdf` / `_dart` / `_convert` packages get a final
release pointing here and are then marked discontinued on pub.dev (maintainer
action). The exact release steps for 0.1.0 are in
[`docs/releasing-0.1.0.md`](docs/releasing-0.1.0.md).

## Known gaps (contributor)

User-facing limits live in the README **Support** / **Limitations** sections.
Internal notes:

- Memory: viewport-culled sheet tiles; clamp sheet extent
- Tech debt: PPT body placeholders carry an 18.02 pt / `#000001` nudge to defeat IR inheritance (replace with an explicit "resolved" flag, P9); see [`docs/deviations.md`](docs/deviations.md)
- Still open: ODF / CSV / TXT, OOXML and legacy password decryption, text/search/link UI, PPT hyperlinks in the IR, iOS packaging on the maintainer's host (Xcode 16.2 on macOS 27)
