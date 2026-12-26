---
name: vedit-release
description: 'Versioning, app packaging, signing, installing and publishing VEdit on GitHub. Use when bumping the version, building or installing VEdit.app, changing Info.plist, the icon or signing, or pushing a release tag.'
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

## Checklist
1. `make test` passes and the build has no warnings.
2. Help text and README describe new features.
3. `make bump ...`, then `make app` and try `dist/VEdit.app`.
4. `git push github main vX.Y.Z`. Optionally create a GitHub release:
   `gh release create vX.Y.Z --generate-notes`.
