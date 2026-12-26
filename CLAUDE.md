CLAUDE — Repository Context

Repository: VEdit

Purpose
- VEdit is a local-only macOS video editor: join, trim, split, colour, sound,
  titles, overlays, projects, export. No cloud services or network access,
  and no third-party dependencies.

Quick facts
- SwiftPM package: one executable target `VEdit` (`Sources/VEdit`) and a test
  target `VEditTests`. tools-version 6.2, macOS 26, Swift 6 strict concurrency.
- Entry point: `Sources/VEdit/VEditApp.swift` (scenes, menu commands, `AppDelegate`).
- Build tasks: `Makefile` (`make help`). Version: `Config/Version.xcconfig`.
- License: MIT (`LICENSE.txt`). Remote: `github` → github.com/stbraun/vedit.

Modules (Sources/VEdit/)
- `Model/`:
  - `EditorProject` (@MainActor @Observable): the clips, selection, undo,
    marks, titles, overlays, music, and project save/open. `AppDelegate` owns it
    together with `PlayerController`.
  - `Clip`, `StillImage` (pictures become cached ProRes 4444 movies).
  - `TimelineLayout`: segments with transition overlaps and speed.
  - `SequenceBuilder`: `AVMutableComposition`. Clips alternate on A/B tracks;
    each overlay gets its own video track, plus an audio track if it has sound.
  - `OutputFormat`, `Exporter` (presets and container), `ProjectFile` (Codable JSON).
- `Video/`:
  - `VideoCompositor` (a custom `AVVideoCompositing`) with `CompositionInstruction`.
  - `FrameRenderer` (Core Image). Draw order: main picture, then overlays
    (`processOverlay`), then titles.
  - `VideoSettings` (colour, looks, `ColorCube` LUTs, transitions, titles) and `Overlay`.
- `Audio/`:
  - `AudioMixBuilder`: explicit volume ramps for gain, fades, normalization,
    music and overlay sound.
  - `AudioAnalysis` and `AudioAnalysisStore`: loudness and waveform, run on an
    `OperationQueue` with at most 2 at a time.
- `Playback/PlayerController`: `AVPlayer` wrapper.
- `Timeline/`: `TimelineView` (lanes for clips, titles, overlays, music;
  generic `LaneItem`/`LaneDrag`), `ClipStripView`, `ThumbnailGenerator`,
  `TimeRulerView`, `TrimPreview`.
- `Views/`: `ContentView`, the inspectors (Video, Audio, Text, Overlays), `ExportSheet`,
  `ProjectDocument` (save, the prompt for unsaved changes, `WindowDocumentState.CloseGuard`).
- `Help/`: `HelpView`, `HelpContent` (topics and shortcut table) and `AboutPanel`.
  `Util/`: `Timecode` and `Version` (`VEditVersion`).

Rebuild keys (EditorProject)
- `sequenceKey` changes (clips, trims, speed, transitions, music, overlay
  timing): rebuild the player item.
- `audioKey` changes (volume, fades, normalization, overlay sound): swap the
  audio mix only.
- `videoKey` changes (picture settings, titles, overlay layout): swap the video
  composition only.
- A new setting must go into the right key, the undo snapshot (`ProjectSnapshot`),
  `ProjectFile`, and `hasAudioChanges`/`hasVideoChanges` (these block passthrough export).

Conventions
- Never block Swift's cooperative pool or park GCD threads (semaphores starved
  GCD before). Use an `OperationQueue` or async APIs for long work.
- Times: timeline durations use a 600000 timescale (`Timecode.time`). Never a
  1e9 timescale: it made export hang.
- Colour is Rec. 709 throughout the renderer. Crop rounds to whole pixels
  explicitly, not with `.integral`.
- Undo is snapshot-based. `recordUndo` before every user change. `changeCount`
  and `savedChangeCount` drive the unsaved-changes prompt.
- Menu shortcuts without ⌘/⌃ (Space, arrows, I, O, ⌫) are handed to a focused
  text field by `AppDelegate.routeToTextField`. Keep that working when adding
  such shortcuts.
- Unbundled launch (`swift run`): the activation policy is set in
  `applicationWillFinishLaunching`, and `NSTreatUnknownArgumentsAsOpen` is
  registered as "NO" (`registerLaunchDefaults`). Never *store* AppKit
  defaults with `set`: system view services read the app's stored defaults.
  A stored Bool crashed the one that draws the green button's window menu, so
  holding the button hung.
  Command-line files are opened in `applicationDidFinishLaunching`, Finder opens
  through `.onOpenURL`.
- When menus, shortcuts or features change, update `Help/HelpContent.swift` and
  the README shortcut table. `VersionTests` checks that shortcut keys are unique.
- Copyright: `VEditVersion.copyright` = `Packaging/Info.plist` =
  `LICENSE.txt` (tested).
- Never put personal email addresses in files, commits or requests.
- Keep `.vscode/` and `.claude/settings.local.json` out of git.

Testing
- `make test`. Swift Testing, about 150 tests, about 30 s in parallel. Fixtures
  are created by `scripts/make-sample.sh` (ffmpeg) in `Samples/` (git-ignored);
  see `Tests/VEditTests/Fixtures.swift`.
- After a `timeout` kill: `pkill -f swiftpm-testing-helper`. Output is buffered
  when a run hangs, so write probes to a file.
- `#expect(xs.allSatisfy(\.flag))` doesn't compile: use a closure.
  `AVAssetImageGenerator.images(for:)` avoids the Sendable error of `image(at:)`.
- UI checks: a temporary `DebugSelfTest.swift` (under `#if DEBUG`, triggered by
  an env var from `applicationDidFinishLaunching`) snapshots windows with
  `cacheDisplay`. Remove it before committing. Sidebar materials render white
  in such snapshots.

Release
- `make bump [PART=minor|major | VERSION=x.y.z]` commits and tags `vX.Y.Z`.
  Push with `git push github main vX.Y.Z`.
- `make app` builds `dist/VEdit.app`: Info.plist from the template, the
  icon from `resrc/AppIcon.icns`, and a hardened-runtime signature (ad hoc, or
  `VEDIT_SIGN_IDENTITY`). `make install` copies it to `~/Applications`.

Git workflow
- Work on a branch, merge to `main`, delete the branch. Commit only when asked.
