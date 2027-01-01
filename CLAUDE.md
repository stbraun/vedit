CLAUDE — Repository Context

Repository: VEdit

Purpose
- VEdit is a local-only macOS video editor: join, trim, split, colour, sound,
  titles, overlays, projects, export. No cloud services and no network access
  (except a macOS speech model download the user starts), and no third-party
  dependencies.

Quick facts
- SwiftPM package: one executable target `VEdit` (`Sources/VEdit`) and a test
  target `VEditTests`. tools-version 6.2, macOS 26, Swift 6 strict concurrency.
- Entry point: `Sources/VEdit/VEditApp.swift` (scenes, menu commands, `AppDelegate`).
- Build tasks: `Makefile` (`make help`). Version: `Config/Version.xcconfig`.
- License: MIT (`LICENSE.txt`). Remote: `github` → github.com/stbraun/vedit.

Modules (Sources/VEdit/)
- `Model/`:
  - `EditorProject` (@MainActor @Observable): the clips, selection, undo,
    marks, titles, overlays, music, captions (subtitles, chapters), voice-overs
    and ducking, the media bin (`binURLs`, `mediaBin`), multi-selection
    (`selectedClipIDs`; `selectedClipID` is the inspector's clip and always
    part of it; inspector changes go to all selected clips with
    `updateClips`, each clip's own settings), copy/paste of `ClipSettings`, and project save/open. `AppDelegate` owns it together with
    `PlayerController`, `RecentProjects`, `Autosaver` and `VoiceOverRecorder`.
  - `Clip` (`speedRamp`: `SpeedRamp` maps source ↔ timeline time exactly;
    `SequenceBuilder` inserts a ramp as short scaled pieces; `SourceClock`
    maps timeline to media time; `audioCutOffset` for J/L-cuts), `StillImage`
    (pictures become cached ProRes 4444 movies),
    `ReversedMovie` (clips played backwards use a cached reversed copy).
  - `Subtitles` (`Subtitle`, `Chapter`, `Captions`, SRT), `MovieTextTracks`
    (adds subtitle and chapter tracks after export), `AutoSubtitles`
    (`SpeechAnalyzer`/`SpeechTranscriber`; never downloads a model unless the
    user clicks Download in `AutoSubtitlesSheet`), `FrameExporter`
    (frames, GIF), `ProjectHistory` (Open Recent, autosave).
  - `TimelineLayout`: segments with transition overlaps, speed and the
    sound range of split edits (`audioRange`).
  - `Keyframes` (picture and volume keyframes, in media time), `Markers`
    (timeline markers, music beats), `ProTrim` (roll/slip/slide proposals),
    `EditorProject+Motion` (stabilize, tracking, follow, detach audio).
  - `SequenceBuilder`: `AVMutableComposition`. Clips alternate on A/B tracks;
    each overlay gets its own video track, plus an audio track if it has sound;
    each voice-over gets an audio track.
  - `OutputFormat`, `Exporter` (presets and container), `ProjectFile` (Codable JSON).
- `Video/`:
  - `VideoCompositor` (a custom `AVVideoCompositing`) with `CompositionInstruction`.
  - `FrameRenderer` (Core Image). Draw order: main picture, then overlays
    (`processOverlay`), then titles.
  - `VideoSettings` (colour, looks, `ColorCube` LUTs, transitions, titles with
    styles, animations and shapes, Ken Burns `Motion`, `ChromaKey`,
    `ColorGrade` wheels and curves, `PrivacyBlur`, `removesBackground`,
    `stabilization`, `animation`, `finish`) and `Overlay` (layout with
    keyframes and `follow`).
  - `MotionPaths` (sampled paths, `Stabilization`, `TrackPath`) and
    `MotionAnalysis` (Vision registration and object tracking on an `OperationQueue`).
  - `SceneDetector` (cuts from histogram and pixel differences, on an
    `OperationQueue`), `Scopes` (`ScopeMonitor` taps the player item).
- `Audio/`:
  - `AudioMixBuilder`: explicit volume ramps for gain, fades, normalization,
    music, overlay sound, voice-overs and ducking; `AudioCleanup` (EQ, noise
    reduction, compression) runs in an `MTAudioProcessingTap` per track, looked
    up by composition time.
  - `VoiceOver` (`VoiceOver`, `Ducking`, `VoiceOverRecorder`).
  - `AudioAnalysis` and `AudioAnalysisStore`: loudness, waveform and onsets
    (`Beats`: `BeatDetector`), run on an `OperationQueue` with at most 2 at a time.
- `Playback/PlayerController`: `AVPlayer` wrapper, J/K/L shuttle (steps
  frames back when the item can't play in reverse).
- `Timeline/`: `TimelineView` (lanes for clips, titles, overlays, voice-overs,
  subtitles, music, chapter flags; generic `LaneItem`/`LaneDrag`), `Snapping`,
  `ClipStripView`, `ThumbnailGenerator`, `TimeRulerView`, `TrimPreview`.
- `Views/`: `ContentView`, `MediaBinView`, `ScopesView`, the inspectors (Video,
  Audio, Text, Overlays, Subtitles; `GradingViews`, `SmartVideoViews`,
  `SpeedRampViews`), `ExportSheet`, `FrameExportViews` (current frame, GIF),
  `ProjectDocument` (save, the prompt for unsaved changes, `WindowDocumentState.CloseGuard`).
- `Help/`: `HelpView`, `HelpContent` (topics and shortcut table) and `AboutPanel`.
  `Util/`: `Timecode`, `PendingFile` and `Version` (`VEditVersion`).

Rebuild keys (EditorProject)
- `sequenceKey` changes (clips, trims, speed, transitions, music, overlay and
  voice-over timing, reversed media, freeze lengths): rebuild the player item.
- `audioKey` changes (volume, fades, normalization, overlay and voice-over
  sound, ducking): swap the audio mix only.
- `videoKey` changes (picture settings, titles, burnt-in subtitles, overlay
  layout): swap the video composition only.
- A new setting must go into the right key, the undo snapshot (`Snapshot` in
  `EditorProject`), `ProjectSnapshot`, `ProjectFile` (as an Optional, so older
  files still open), and `hasAudioChanges`/`hasVideoChanges` (these block
  passthrough export). Soft subtitles and chapters don't block it.

Conventions
- Never block Swift's cooperative pool or park GCD threads (semaphores starved
  GCD before). Use an `OperationQueue` or async APIs for long work.
- Exports write through `PendingFile` (temporary file, swapped in on success,
  refuses the project's own media). Never write to or delete the target directly.
- Any change to what `ProjectFile` stores (also an optional field or enum case)
  raises `ProjectFile.currentVersion`, once per release; `ProjectFormatTests`
  holds the format's fingerprint.
- Markers and the trim tool are editor-only: undo snapshot and `ProjectFile`,
  but no rebuild key and no effect on export.
- Times: timeline durations use a 600000 timescale (`Timecode.time`). Never a
  1e9 timescale: it made export hang.
- Colour is Rec. 709 throughout the renderer. Crop rounds to whole pixels
  explicitly, not with `.integral`.
- Undo is snapshot-based. `recordUndo` before every user change. `changeCount`
  and `savedChangeCount` drive the unsaved-changes prompt.
- Menu shortcuts without ⌘/⌃ (Space, arrows, I, O, J, K, L, N, ⌫) are handed to a focused
  text field by `AppDelegate.routeToTextField`. Keep that working when adding
  such shortcuts.
- Unbundled launch (`swift run`): the activation policy is set in
  `applicationWillFinishLaunching`, and `NSTreatUnknownArgumentsAsOpen` is
  registered as "NO" (`registerLaunchDefaults`). Never *store* AppKit
  defaults with `set`: system view services read the app's stored defaults.
  A stored Bool crashed the one that draws the green button's window menu, so
  holding the button hung.
  Command-line files are opened in `applicationDidFinishLaunching`, Finder opens
  through `AppDelegate.application(_:open:)`. Both scenes have
  `.handlesExternalEvents(matching: [])`: left to SwiftUI, an opened file made it
  replace the main window, which quit the app. `MainWindow.open()` opens the
  window when a launch with files didn't create it. Own keys (`recentProjects`, `timelineSnapping`, export
  and GIF choices) may be stored.
- Microphone: `NSMicrophoneUsageDescription` in `Packaging/Info.plist` and
  `Packaging/VEdit.entitlements` (audio input under the hardened runtime,
  used by `scripts/build_app.sh`).
- When menus, shortcuts or features change, update `Help/HelpContent.swift` and
  the README shortcut table. `VersionTests` checks that shortcut keys are unique.
- Copyright: `VEditVersion.copyright` = `Packaging/Info.plist` =
  `LICENSE.txt` (tested).
- Never put personal email addresses in files, commits or requests.
- Keep `.vscode/` and `.claude/settings.local.json` out of git.

Testing
- `make test`. Swift Testing, about 270 tests, about 55 s in parallel. Fixtures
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
