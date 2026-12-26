---
name: vedit-testing
description: 'Running and writing VEdit tests: Swift Testing suites, ffmpeg-generated sample media, rendering and audio checks, and how to deal with hangs. Use when adding tests, when tests fail or hang, or when new fixtures are needed.'
user-invocable: true
---

# VEdit Testing

## Running
- `make test` creates `Samples/` with `scripts/make-sample.sh` (ffmpeg) if needed,
  then runs `swift test`. About 150 tests, about 30 s, in parallel.
- One suite: `swift test --filter OverlayTests`.
- Wrap long runs in `timeout 300`. After a timeout kill:
  `pkill -f swiftpm-testing-helper`.
- A hanging run buffers Swift Testing output; write probes to a file to see
  how far it got.

## Fixtures (`Tests/VEditTests/Fixtures.swift`)
- `sample.mov`: 10 s, 1280×720, 30 fps, with tone.
- `sample-b.mov`: 4 s, same format.
- `sample-small.mov`: 5 s, 640×480, 25 fps.
- `sample-portrait.mov`: rotated 90°.
- `sample.mp4`: about 3.1 s; use tolerances.
- `photo.jpg` and `logo.png` (with alpha).
- New fixtures: add them to `make-sample.sh` and `Fixtures`; `Samples/` stays out of git.

## Writing tests
- Prefer real AVFoundation round trips:
  - build the composition and render frames with `AVAssetImageGenerator.images(for:)`
    (`image(at:)` gives a Sendable error);
  - export to a temp file and read it back;
  - read the audio mix back.
- Compare colours in linear light where blending happens (dissolve).
- `#expect(xs.allSatisfy(\.flag))` doesn't compile: write
  `xs.allSatisfy { $0.flag }`.
- `@MainActor` on tests that touch `EditorProject` or AppKit.
- Speech recognition tests return early when the locale's model isn't
  installed (`SpeechTranscriber.installedLocales`); never download in a test.
- Bound loops that wait for analysis or export, so a bug fails instead of hanging.
- Synthetic media: `SyntheticMovie` (MotionTests) writes a movie from a frame
  closure (shaky textures, a moving square); `ClickTrack` (BeatMarkerTests)
  writes a WAV with clicks at a tempo. `CIRandomGenerator` repeats every
  256 px: enlarge its noise, or registration finds the period instead of the motion.
- `VersionTests` keeps the version file, Info.plist, LICENSE, About panel and
  help shortcut table consistent.
