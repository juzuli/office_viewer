# Releasing office_viewer 0.1.0

Exact steps for the maintainer. **None of this has been run**: publishing to
pub.dev, creating GitHub releases and discontinuing packages are irreversible
and need your explicit go-ahead. Run the steps in order, from a clean checkout
of the merge commit.

State when this was written (2026-11-29): branch `feat/one-package`, package
version `0.1.0-dev.1`, published on pub.dev: `office_viewer` 0.0.11,
`office_viewer_engine_pdf` 0.0.3, `office_viewer_engine_dart` 0.1.1,
`office_viewer_engine_convert` 0.1.0. Tag `r1-base` (commit `d9e7640`) is the
0.0.x line with the P1 correctness fixes.

## 0. Gate (before anything else)

```bash
export PATH="$HOME/fvm/versions/3.47.3/bin:$PATH"     # or `fvm use`
flutter pub get
dart format --output=none --set-exit-if-changed lib test tool/check_docs.dart
flutter analyze                       # root, example/, example_app/, tool/oracle/office_oxide
flutter test                          # root suite
dart run tool/check_docs.dart
tool/size/measure.sh                  # Android arm64 <= 3 MB, iOS proxy <= 4 MB; exits 1 when over
```

Device smoke (emulators: `OV_API_24`, `Medium_Phone_API_37.0`; and macOS):

```bash
cd example_app
flutter test integration_test/samples_smoke_test.dart -d <emulator-id>
flutter test integration_test/samples_smoke_test.dart -d macos
```

**iOS was not run on the host that prepared 0.1.0** (Xcode 16.2 on macOS 27
cannot package an iOS app, see `docs/deviations.md`). On an iOS-capable host or
in CI also run, on a simulator and ideally a device:

```bash
cd example_app
flutter test integration_test/samples_smoke_test.dart -d <ios-simulator-id>
cd .. && tool/size/measure.sh        # on iOS-capable hosts, read the Runner.app numbers
```

and add a note to `docs/size.md` / the README if the iOS figure differs from
the macOS proxy. Also do the manual new-project check: a brand-new Flutter app
with only `flutter pub add office_viewer` opens a PDF (and a password PDF),
DOCX, XLSX, PPTX, DOC, XLS and PPT on Android API 24 and a recent API.

## 1. Version bump to 0.1.0

The version appears in three places; the changelog already has a `0.1.0`
section.

```bash
sed -i '' 's/^version: 0.1.0-dev.1$/version: 0.1.0/' pubspec.yaml            # macOS sed; on Linux drop the ''
sed -i '' 's/^version = "0.1.0-dev.1"$/version = "0.1.0"/' android/build.gradle.kts
sed -i '' "s/s.version          = '0.1.0-dev.1'/s.version          = '0.1.0'/" darwin/office_viewer.podspec
grep -rn "0.1.0-dev" pubspec.yaml android/build.gradle.kts darwin/office_viewer.podspec docs README.md CHANGELOG.md   # nothing left that should change
git diff --stat
```

Commit (`chore: release 0.1.0`) on the release branch and merge it to `main`.

## 2. Dry-run

```bash
./tool/publish.sh --dry-run          # runs tool/check_docs.dart, then `flutter pub publish --dry-run`
```

Expect `Package has 0 warnings` and an archive of about 3.7 MB (325 files: `lib/`,
`assets/fonts/`, `android/`, `darwin/`, `pigeons/`, `example/`, `screenshots/` and
the metadata; nothing from `test/`, `tool/`, `example_app/`, `docs/` or
`website/`). Warnings about modified files mean the tree is not committed;
a warning that CHANGELOG does not mention the version means step 1 was missed.
The manual **Release dry-run** workflow runs the same thing in CI.

## 3. Publish office_viewer 0.1.0

```bash
git switch main && git pull
git tag -a v0.1.0 -m "office_viewer 0.1.0"
./tool/publish.sh --force            # asks pub.dev to publish; needs the publisher account logged in (`dart pub login` / `flutter pub login`)
git push origin main v0.1.0
```

Confirm on <https://pub.dev/packages/office_viewer> (version 0.1.0, platforms
Android / iOS / macOS, no warnings under "Pub points"). Publishing cannot be
undone (a version can only be retracted for 7 days, never deleted).

## 4. GitHub release v0.1.0

```bash
gh release create v0.1.0 \
  --title "office_viewer 0.1.0: one package, no setup" \
  --notes-file docs/migration-0.1.md \
  --verify-tag
```

Edit the notes first if you prefer a shorter body: the CHANGELOG `0.1.0`
section plus a link to `docs/migration-0.1.md`. If `gh release create` fails
with a **workflow** scope error: `gh auth refresh -h github.com -s workflow`.

## 5. R1 patch releases (non-breaking, from tag `r1-base`)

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

   `flutter pub publish --dry-run`, then `flutter pub publish`.
2. **`office_viewer_engine_pdf` 0.0.4**, **`office_viewer_engine_dart` 0.1.2**,
   **`office_viewer_engine_convert` 0.1.1** (each in `packages/<name>/`): bump
   the patch version, add a CHANGELOG entry ("Final release. This package is
   merged into `office_viewer` 0.1; it is discontinued and will not be
   updated"), and put the same banner at the top of the README with a link to
   <https://github.com/juzuli/office_viewer/blob/main/docs/migration-0.1.md>.
   Keep the `office_viewer:` dependency on a published 0.0.x (`^0.0.12`) and
   change nothing else. For each: `cd packages/<name> && flutter pub publish --dry-run`,
   then `flutter pub publish`.
3. Tag the branch for the record: `git tag r1-final && git push origin r1-final`
   (do not merge it into `main`).

Versions above are suggestions that follow the published history; adjust them if
pub.dev has moved since.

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

- Delete the `packages/` mentions you still find: `git grep packages/` on `main` should only hit this file and `docs/migration-0.1.md`.
- Bump YChat and other hosts: replace the four dependencies with `office_viewer: ^0.1.0` and delete the registration code (see `docs/migration-0.1.md`).
- Open the P6 branch; the size gate has about 0.3 MB of Android headroom (`docs/size.md`).
- Watch pub.dev "Pub points" and the issue tracker for the first week.
