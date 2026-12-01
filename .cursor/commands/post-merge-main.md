---
description: After merging to main — quality, docs, pub example, publish, GitHub release
---

You are running the **post-merge to `main`** maintainer workflow for `office_viewer`.

Follow **CONTRIBUTING.md → “After merging to `main`”** as the source of truth. Work the checklist in order; skip only what clearly does not apply. Ask before publishing to pub.dev or creating a GitHub Release if the user has not already approved those writes.

## Do this

1. **Confirm branch** — `git checkout main && git pull`. Summarize what landed since the last pub/release tag.
2. **Quality gate** — `flutter pub get && flutter analyze && flutter test`. Fix failures before continuing.
3. **Version** — `office_viewer` is one package now. Bump it (prereleases are `0.1.0-dev.N`) and update `CHANGELOG.md`. Keep the pubspec `description` between **60–180** characters.
4. **Docs sync** — Update README Install / Support / Engines if the built-in engines changed. **Must** update pub [`example/`](example/) when install instructions change (`example_app/` is not published). Strip stale “not on pub yet” / LOK / path-only wording.
5. **Dependency floors** — `example/pubspec.yaml` resolves against the version you will publish.
6. **Publish** (only with user OK, or if they already asked to publish):
   - Dry-run: `./tool/publish.sh --dry-run`
   - Real: `./tool/publish.sh --force`
   - `publish.sh` runs the docs check and publishes the single package.
7. **GitHub Release** — Tag `vX.Y.Z` matching core; notes summarise the changes. If `gh` needs workflow scope, tell the user to run `gh auth refresh -h github.com -s workflow`.
8. **Downstream** — If relevant, bump YChat / other hosts to the new `^` pin and delete their engine registration code.

## Report back

End with a short status table: what was checked, what was published, what was skipped, and any remaining manual steps.
