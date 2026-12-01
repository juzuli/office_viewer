# Releasing office_viewer 0.1.0

Exact steps for the maintainer. **None of this has been run**: publishing to
pub.dev, creating GitHub releases and discontinuing packages are irreversible
and need your explicit go-ahead. Run the steps in order, from a clean checkout
of `main` after the release-prep PR is merged.

State when this was written (2026-12-01): `main` has version `0.1.0` (bumped by
the release-prep PR, together with the CHANGELOG `0.1.0` section). Published on
pub.dev: `office_viewer` 0.0.11, `office_viewer_engine_pdf` 0.0.3,
`office_viewer_engine_dart` 0.1.1, `office_viewer_engine_convert` 0.1.0. Tag
`r1-base` (commit `d9e7640`) is the 0.0.x line with the P1 correctness fixes;
it exists only in the maintainer's local clone, so run `git push origin r1-base`
first if you release from anywhere else.

## 0. Gate (before anything else)

CI on `main` must be green, including the macOS jobs (goldens, build + smoke)
and the size budget. GitHub sometimes cancels macOS jobs for lack of runners
("The job was not acquired by Runner of type hosted"); re-run those, they did
not test anything.

Locally, with the pinned toolchain:

```bash
export PATH="$HOME/fvm/versions/3.47.3/bin:$PATH"     # or `fvm use`
flutter pub get
dart format --output=none --set-exit-if-changed lib test tool/check_docs.dart tool/fidelity
flutter analyze                       # root, example/, example_app/, tool/oracle/office_oxide
flutter test                          # root suite
flutter test --tags golden            # macOS only
dart run tool/check_docs.dart
tool/size/measure.sh                  # Android arm64 <= 3 MB, iOS <= 4 MB; exits 1 when over
```

**Pub score.** pub.dev scores with the newest stable Flutter, not the pinned
one, so a clean `flutter analyze` here can still lose points there. The **Pub
score** workflow runs pana on the latest stable for every PR, on `main` and
weekly; it must be green. To reproduce it locally (expect 160/160):

```bash
fvm install <latest stable>           # 3.50.1 on 2026-12-01
brew install webp                     # pana converts the screenshots with it
export PATH="$HOME/fvm/versions/<latest stable>/bin:$PATH"
export FLUTTER_ROOT="$HOME/fvm/versions/<latest stable>"
dart pub global activate pana
# On a copy, so pana's pub get does not touch your lock files:
mkdir -p /tmp/ov-pana && git archive HEAD | tar x -C /tmp/ov-pana && cd /tmp/ov-pana
dart pub global run pana --flutter-sdk "$FLUTTER_ROOT" --no-warning .
```

Without the WebP tools or Flutter on `PATH`, pana wrongly reports 0/10 for
screenshots and for SDK support.

Device smoke (emulators: `OV_API_24`, `Medium_Phone_API_37.0`; and macOS):

```bash
cd example_app
flutter test integration_test/samples_smoke_test.dart -d <emulator-id>
flutter test integration_test/samples_smoke_test.dart -d macos
```

iOS needs Xcode 27 or newer on macOS 27 (Xcode 16.2 cannot package iOS apps
there). Run the smoke on an iPhone (unlocked, with Auto-Lock off while the tests
run):

```bash
cd example_app
flutter test integration_test/samples_smoke_test.dart -d <iphone-udid>
```

Windows and Linux are built by CI but have not been run on hardware. If you have
a Windows PC, run the same smoke there (`-d windows`) before publishing.

Also do the manual new-project check: a brand-new Flutter app with only
`flutter pub add office_viewer` opens a PDF (and a password PDF), DOCX, XLSX,
PPTX, DOC, XLS and PPT on Android API 24 and a recent API.

## 1. Version (done in the release-prep PR)

Check that nothing still says the prerelease:

```bash
grep -n '0.1.0' pubspec.yaml android/build.gradle.kts darwin/office_viewer.podspec
git grep -n '0.1.0-dev' -- pubspec.yaml android darwin README.md CHANGELOG.md   # nothing
```

## 2. Dry-run

```bash
./tool/publish.sh --dry-run          # runs tool/check_docs.dart, then `flutter pub publish --dry-run`
```

Expect `Package has 0 warnings` and an archive of about 6 MB (519 files:
`lib/`, `assets/fonts/`, the web-only `assets/web/pdfjs/`, `android/`,
`darwin/`, `windows/`, `pigeons/`, `example/`, `screenshots/` and the metadata;
nothing from `test/`, `tool/`, `example_app/`, `docs/`, `e2e/` or `website/`).
A warning about modified files means the tree is not committed. The manual
**Release dry-run** workflow runs the same thing in CI.

## 3. Publish office_viewer 0.1.0

```bash
git switch main && git pull
git tag -a v0.1.0 -m "office_viewer 0.1.0"
./tool/publish.sh --force            # asks pub.dev to publish; needs the publisher account logged in (`dart pub login` / `flutter pub login`)
git push origin v0.1.0
```

Confirm on <https://pub.dev/packages/office_viewer>: version 0.1.0, platforms
Android, iOS, Linux, macOS, web and Windows (pana tags all six; on Linux only
PDF is unavailable), and 160/160 pub points once the analysis finishes (it can
take an hour). Publishing cannot be undone: a
version can only be retracted for 7 days, never deleted.

## 4. GitHub release v0.1.0

```bash
gh release create v0.1.0 \
  --title "office_viewer 0.1.0: one package, no setup" \
  --notes "One package, no setup: PDF, Word, Excel, PowerPoint (including DOC / XLS / PPT), OpenDocument, CSV and text on Android, iOS, macOS, Windows and the web. Breaking: see the migration guide, https://github.com/juzuli/office_viewer/blob/v0.1.0/docs/migration-0.1.md, and the changelog, https://github.com/juzuli/office_viewer/blob/v0.1.0/CHANGELOG.md." \
  --verify-tag
```

Use absolute links: the docs link to each other with relative paths, which do
not resolve in release notes. If `gh release create` fails with a **workflow**
scope error: `gh auth refresh -h github.com -s workflow`.

## 5. Final 0.0.x releases of the old packages (from tag `r1-base`)

The old four-package stack gets one last non-breaking release so that existing
users see the move. Work on a throwaway branch from the tag; none of this
touches `main`:

```bash
git switch -c release/r1-final r1-base
```

`r1-base` is at `office_viewer` 0.0.11 in `pubspec.yaml`, but its engine
packages already require `office_viewer: ^0.0.12`, so release the core first.

1. **`office_viewer` 0.0.12** (root `pubspec.yaml`): bump `version`, add a
   `## 0.0.12` CHANGELOG entry (the P1 correctness fixes, "no API changes"), and
   a README banner:

   > `office_viewer` 0.1 merges the engine packages into one and drops pdfrx /
   > PDFium. New projects should use `office_viewer: ^0.1.0` (see the migration
   > guide). 0.0.x keeps working.

   `flutter pub publish --dry-run`, then `flutter pub publish`. Pub shows the
   highest version as the latest, so 0.0.12 published after 0.1.0 does not
   replace 0.1.0 on the package page.
2. **`office_viewer_engine_pdf` 0.0.4**, **`office_viewer_engine_dart` 0.1.2**,
   **`office_viewer_engine_convert` 0.1.1** (each in `packages/<name>/`): bump
   the patch version, add a CHANGELOG entry ("Final release. This package is
   merged into `office_viewer` 0.1; it is discontinued and will not be
   updated"), and put the same banner at the top of the README with a link to
   <https://github.com/juzuli/office_viewer/blob/main/docs/migration-0.1.md>.
   Keep the `office_viewer:` dependency on a published 0.0.x (`^0.0.12`) and
   change nothing else. For each: `cd packages/<name> && flutter pub publish --dry-run`,
   then `flutter pub publish`.
3. Tag the branch for the record: `git tag r1-final && git push origin r1-base r1-final`
   (do not merge it into `main`).

Versions above follow the published history; adjust them if pub.dev has moved
since.

## 6. Mark the three engine packages discontinued

Do this **after** `office_viewer` 0.1.0 and the final releases above are live.
Discontinuing is reversible on pub.dev but is public; it needs a publisher /
uploader account.

For each of `office_viewer_engine_pdf`, `office_viewer_engine_dart` and
`office_viewer_engine_convert`:

1. Open `https://pub.dev/packages/<name>/admin`.
2. Under **Discontinue**, tick **Mark "<name>" as discontinued**.
3. In **Suggested replacement** enter `office_viewer`.
4. Save. Check the package page shows "DISCONTINUED, replaced by office_viewer".

(Equivalent API call, if you prefer it: `PUT https://pub.dev/api/packages/<name>/options`
with `{"isDiscontinued": true, "replacedBy": "office_viewer"}` and a pub.dev
OAuth bearer token.) Do **not** discontinue `office_viewer` itself.

## 7. After release

- Move your apps to `office_viewer: ^0.1.0`: remove the three engine
  dependencies and the registration code (see `docs/migration-0.1.md`).
- Watch the pub points (expect 160/160) and the issue tracker for the first
  week.
- The Android size budget has about 8 KB of headroom (`docs/size.md`): measure
  before adding features.
