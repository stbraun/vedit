---
name: vedit-release
description: 'Versioning, app packaging, signing, installing and publishing VEdit on GitHub. Use when bumping the version, building or installing VEdit.app, changing Info.plist, the icon or signing, pushing a release tag, or publishing a GitHub release with the zipped app.
user-invocable: true
---

# VEdit Release

## Version
- Single source: `Config/Version.xcconfig` with `MARKETING_VERSION` (x.y.z,
  semver) and `CURRENT_PROJECT_VERSION` (build number).
- `make bump` (patch), `make bump PART=minor|major` or `make bump VERSION=x.y.z`
  runs `scripts/bump_version.sh`. It:
  - refuses a dirty tree or an existing tag;
  - sets the version and raises the build number;
  - commits "Bump version: a → b (build n)" and tags `vX.Y.Z`.
- Publish with `git push github main vX.Y.Z`. Don't use `--tags`.
- `make version` prints the version. The app reads it from Info.plist
  (`VEditVersion`); unbundled runs show "dev".

## Packaging
- `make app` runs `scripts/build_app.sh`:
  - release build of the `VEdit` product;
  - `dist/VEdit.app` with `Packaging/Info.plist`, where `$(MARKETING_VERSION)`
    and `$(CURRENT_PROJECT_VERSION)` are replaced, and the plist checked with `plutil`;
  - `resrc/AppIcon.icns` and PkgInfo;
  - `codesign --options runtime` with `VEDIT_SIGN_IDENTITY`, or ad hoc, then verify.
- Info.plist declares the document types: mov, mp4/m4v, images, and
  `.veditproj` (exported UTI `local.vedit.project`).
- `make install` copies the app to `~/Applications`; `make uninstall` removes it.
- Icon: `make icon` redraws it from `scripts/make-icon.swift` (Core Graphics,
  1024 px) through `sips` and `iconutil` into `resrc/AppIcon.icns` and `.png`.
- Distribution beyond this Mac needs a Developer ID and notarization (not set up).

## GitHub release
- Publish a release for the pushed tag `vX.Y.Z` in `stbraun/vedit` (remote
  `github`), titled `VEdit X.Y.Z`, with the zipped app attached.
- Release notes are for people browsing the repository. Base them on
  `git log --oneline v<previous>..vX.Y.Z`, with sections *New*, *Changed* and
  *Installing*. The Installing section names:
  - the requirement: macOS 26 or later;
  - the prebuilt zip and how to get past Gatekeeper. The app is signed ad hoc,
    not notarized: Control-click › Open on the first start, or allow it in
    System Settings › Privacy & Security;
  - the architecture: `lipo -archs dist/VEdit.app/Contents/MacOS/VEdit`.
    Builds on this Mac are Intel only; Apple silicon runs them under Rosetta;
  - `make install` for building from the sources.
- Keep the zip and notes out of the repository: write them to the session's
  scratchpad (or another temporary directory) and use absolute paths.
  Scratch files can disappear between commands, so create the zip right
  before uploading it.
- Zip the app with `ditto`, which keeps the signature intact (`zip` can
  break it), and check the unpacked copy:

  ```bash
  V=X.Y.Z; R=/path/to/tmp/release; mkdir -p "$R"
  plutil -extract CFBundleShortVersionString raw dist/VEdit.app/Contents/Info.plist  # must be $V
  ditto -c -k --sequesterRsrc --keepParent dist/VEdit.app "$R/VEdit-$V.zip"
  mkdir "$R/ziptest" && ditto -x -k "$R/VEdit-$V.zip" "$R/ziptest" \
      && codesign --verify --strict "$R/ziptest/VEdit.app"
  ```

- Create the release on the existing tag, attach the zip, then check that
  the downloaded asset has the same SHA-256 as the local zip:

  ```bash
  gh release create "v$V" --repo stbraun/vedit --verify-tag --latest \
      --title "VEdit $V" --notes-file "$R/notes.md"
  gh release upload "v$V" --repo stbraun/vedit \
      "$R/VEdit-$V.zip#VEdit.app for macOS 26+ (Intel, ad-hoc signed)"
  gh release download "v$V" --repo stbraun/vedit --pattern "VEdit-$V.zip" \
      --output "$R/downloaded.zip" && shasum -a 256 "$R/VEdit-$V.zip" "$R/downloaded.zip"
  ```

- Fix the notes later with `gh release edit "v$V" --repo stbraun/vedit --notes-file notes.md`.

## Checklist
1. `make test` passes and the build has no warnings.
2. Docs cover every change since the last release
   (`git log --oneline v<previous>..HEAD`): `README.md`, `CLAUDE.md`,
   `.claude/skills/*` and the Help text (`Sources/VEdit/Help/HelpContent.swift`).
   Commit them before bumping, so the tag includes them.
3. `make bump ...` (on `main`, clean tree).
4. `make install`; start it once and check the version in *About VEdit*.
5. `git push github main vX.Y.Z` (only the new tag, never `--tags`).
6. GitHub release with notes and `VEdit-X.Y.Z.zip` (see above).
