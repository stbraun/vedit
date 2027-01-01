# VEdit Architecture and Design

This document describes how VEdit is built and why. It is for developers who
want to change or maintain the code. What the app does for its users is in the
[user manual](MANUAL.md); building and installing are in the
[README](../README.md).

State: version 0.6.0 (January 2027).

## Contents

1. [Goals and constraints](#1-goals-and-constraints)
2. [System context](#2-system-context)
3. [Structure](#3-structure)
4. [Core model](#4-core-model)
5. [From edit to picture and sound](#5-from-edit-to-picture-and-sound)
6. [Export](#6-export)
7. [Persistence and files](#7-persistence-and-files)
8. [Concurrency](#8-concurrency)
9. [External interfaces](#9-external-interfaces)
10. [Design decisions](#10-design-decisions)
11. [Testing](#11-testing)
12. [Build and release](#12-build-and-release)
13. [Known limitations and risks](#13-known-limitations-and-risks)
14. [How to add a setting](#14-how-to-add-a-setting)

## 1. Goals and constraints

| Goal | What it means for the design |
| --- | --- |
| Private and local | No cloud service, no account, no upload. The only download is a macOS speech model, and only when the user asks for it. |
| No third-party dependencies | Only Apple frameworks and the Swift standard library. |
| The preview is the result | Preview and export use the same rendering and mixing code. |
| Non-destructive | Source media is never changed. A project stores decisions, not media. |
| Responsive editing | Changing a level or a colour must not rebuild the timeline or interrupt playback. |

Fixed constraints: macOS 26 or later, Swift 6 with strict concurrency, one
project open at a time in one main window.

## 2. System context

```mermaid
flowchart LR
    user([User]) --> app[VEdit]
    media[(Movies, pictures,<br/>music, LUTs, SRT)] -->|read| app
    app <-->|JSON| project[(.veditproj)]
    app -->|write| out[(.mov, .mp4, GIF,<br/>frames, SRT)]
    mic([Microphone]) --> app
    app <--> caches[(Caches, autosave,<br/>recordings)]
    app --> apple[Apple frameworks:<br/>AVFoundation, Core Image,<br/>Vision, Speech]
    apple -.->|speech model,<br/>on request| servers([Apple servers])
```

The app starts **no other programs**. Everything it needs from outside goes
through macOS frameworks. Command-line tools are used only for development,
building and releasing. [Chapter 9](#9-external-interfaces) lists both.

## 3. Structure

VEdit is a Swift package with one executable target and one test target. The
folders under [Sources/VEdit/](../Sources/VEdit/) are layers by convention: the
compiler doesn't enforce them, as they are one module.

| Folder | Responsibility | Main types |
| --- | --- | --- |
| (root) | Scenes, menu commands, app lifecycle | `VEditApp`, `AppDelegate` |
| `Model/` | The edit, undo, timeline maths, composition, export, project files | `EditorProject`, `Clip`, `TimelineLayout`, `SequenceBuilder`, `Exporter`, `ProjectFile` |
| `Video/` | Rendering frames, picture settings, motion and scene analysis, scopes | `VideoCompositor`, `FrameRenderer`, `VideoSettings`, `MotionAnalysis`, `SceneDetector` |
| `Audio/` | Mixing, sound cleanup, loudness and beat analysis, recording | `AudioMixBuilder`, `AudioCleanup`, `AudioAnalysisStore`, `VoiceOverRecorder` |
| `Playback/` | The player | `PlayerController` |
| `Timeline/` | Timeline view, snapping, thumbnails, trim preview | `TimelineView`, `ClipStripView`, `Snapping` |
| `Views/` | Main window, inspectors, sheets, document prompts | `ContentView`, `VideoInspector`, `ExportSheet`, `ProjectDocument` |
| `Help/`, `Util/` | Help and About; timecode, version, safe file replacement | `HelpContent`, `Timecode`, `PendingFile` |

```mermaid
flowchart TD
    UI[Views, Timeline, menu commands] -->|user changes| EP[EditorProject]
    EP -->|observed state| UI
    UI -->|play, seek| PC[PlayerController]
    EP -->|ProjectSnapshot| SB[SequenceBuilder]
    EP -->|ProjectSnapshot| AMB[AudioMixBuilder]
    AAS[AudioAnalysisStore] -->|loudness| AMB
    SB -->|composition and<br/>video composition| PC
    AMB -->|audio mix| PC
    SB --> EX[Exporter]
    AMB --> EX
    PC --> VC[VideoCompositor and<br/>FrameRenderer]
    EX --> VC
    EP <--> PF[ProjectFile]
```

### Ownership and lifecycle

`AppDelegate` owns the long-lived objects: `EditorProject`,
`PlayerController`, `RecentProjects`, `Autosaver` and `VoiceOverRecorder`. The
views receive the project, player and recorder through the SwiftUI environment.
`ContentView` connects project and player: it watches the project's rebuild
keys ([chapter 5](#rebuild-keys)) and updates the player.

## 4. Core model

`EditorProject` is the single source of truth. It is `@MainActor` and
`@Observable`, holds the whole edit, and offers the operations that change it.

| Element | Meaning |
| --- | --- |
| `Clip` | A used range (`sourceRange`) of one source file with `VideoSettings`, `AudioSettings`, speed or speed ramp, and the transition to the next clip. A value type. |
| `Overlay` | A clip on top of the main picture, with a start time and layout. |
| `TitleOverlay` | A title or shape with timing and style. |
| `MusicTrack`, `VoiceOver` | Background music; recorded or imported sound at a timeline position. A clip's detached sound is a `VoiceOver` too. |
| `Captions` | Subtitles, chapters and the style for burning subtitles in. |
| `Marker` | An editing aid. It never affects the result. |
| `ProjectSnapshot` | An immutable copy of everything that defines the result. Rendering, mixing and export work from it. |

**Timeline.** Clips have no stored position. `TimelineLayout` computes the
segments from the clips' order, lengths and transitions. A transition overlaps
two neighbours, limited to half of the shorter one.

**Three kinds of time.** Confusing them is an easy mistake:

- *Timeline time* is the position in the finished video.
- *Source time* is the position in the file being played. For a clip playing
  backwards, that is the reversed copy.
- *Media time* is the position in the original file. Keyframes, stabilization
  paths and tracked blur regions use it, so they stay with the picture when a
  clip is trimmed or split. `SourceClock` converts timeline time to it.

**Items above the clips.** Titles, overlays, subtitles, markers and voice-overs
store timeline times. When an edit moves the clips, `remapTitles(from:)` moves
these items along with the picture they were over.

**Undo.** `recordUndo` stores the whole edit before each change, up to 100
steps. A slider drag records one step, when it starts.

**Selection.** `selectedClipIDs` holds all selected clips, `selectedClipID` the
one the inspector shows. Inspector changes go through `updateClips` to all
selected clips, each starting from its own settings.

## 5. From edit to picture and sound

1. `SequenceBuilder` turns a snapshot into an `AVMutableComposition`:
   - Clips share one video and one audio track. A second pair (A/B) is added
     only when a transition overlaps.
   - Each overlay has its own video track, plus an audio track if it has sound.
     Music and each voice-over have an audio track of their own.
   - Speed changes scale time ranges. A ramp becomes many short pieces of
     constant speed.
2. It also creates the video composition: `CompositionInstruction`s that say,
   for each time slice, which clips, overlays and titles are visible.
3. `VideoCompositor` renders each frame with the Core Image functions in
   `FrameRenderer`.
4. `AudioMixBuilder` creates the audio mix: explicit volume ramps for gain,
   fades, normalization, crossfades, volume keyframes and ducking. Sound cleanup
   runs in an audio processing tap per track.

**Drawing order.** The main picture comes first, blended during a transition,
then the overlays from bottom to top, then titles and burnt-in subtitles.

**Steps for one clip.** Orientation, stabilization, tracked blur, crop, rotate
and flip, fixed blur regions and faces, noise reduction, colour correction,
grading, look or LUT, sharpening and vignette, placement with pan and zoom, and
fade.

<a id="rebuild-keys"></a>
**Rebuild keys.** `EditorProject` derives three values from its state. When one
changes, `ContentView` does only the work that is needed:

| Key | Changes with | Work |
| --- | --- | --- |
| `sequenceKey` | clips, trims, speed, transitions, timing | builds a new player item |
| `audioKey` | volume, fades, normalization, cleanup, ducking, finished analyses | swaps the audio mix; playback goes on |
| `videoKey` | picture settings, titles, overlay layout | swaps the video composition |

**Derived media.** Two kinds of clip play a generated movie instead of the file
the user chose:

- *Still pictures* become ProRes 4444 movies of 600 seconds that store only two
  frames. Transparency is kept.
- *Reversed clips* become ProRes 422 LT copies without sound.

**Analysis.** Each audio file is decoded once for waveform, loudness and
onsets, in small blocks, so any trimmed range can be evaluated without decoding
again. Camera shake, tracking and scene cuts are measured on request.

## 6. Export

`Exporter` builds the same composition, video composition and audio mix from a
snapshot and runs an `AVAssetExportSession`.

| Encoding | Container |
| --- | --- |
| Original quality (passthrough) | .mov, .mp4 |
| H.264, HEVC | .mov, .mp4 |
| Apple ProRes 422 | .mov only |

AVFoundation also checks each combination before the export starts.

- **Passthrough** copies the compressed media. It is allowed only if all clips
  match each other and the output format, and neither picture nor sound was
  changed (`hasVideoChanges`, `hasAudioChanges`).
- **Normalization** makes the export wait for the loudness analysis.
- **Subtitle and chapter tracks** are added in a second pass. `MovieTextTracks`
  rewrites the file, copying the existing tracks without re-encoding.
- **Writing** goes to a temporary file on the target's volume (`PendingFile`). It
  takes the target's place only when the export has succeeded.
- **Frames and GIFs** use the same video composition, through
  `AVAssetImageGenerator` and ImageIO.

## 7. Persistence and files

| What | Where | Notes |
| --- | --- | --- |
| Project | `.veditproj`, chosen by the user | JSON, format version 1, written atomically |
| Autosave | `~/Library/Application Support/VEdit/Autosave/` | every 20 s while there are unsaved changes; offered for recovery after a crash. Each running VEdit has its own locked folder |
| Still pictures | `~/Library/Caches/VEdit/Stills/` | keyed by path, size and modification date |
| Reversed clips | `~/Library/Caches/VEdit/Reversed/` | keyed the same way |
| Voice-overs | `~/Movies/VEdit/Voice-overs/` | AAC, 48 kHz, mono; the user's media, not a cache |
| Speech audio | temporary folder | mixed sound for speech recognition |
| Preferences | the app's `UserDefaults` | panel visibility, trim tool, snapping, export and GIF choices, recent projects |

The caches can be deleted while VEdit isn't running. They are created again
when needed.

**Project file.** `ProjectFile` is separate from the model types, and
`EditorProject` converts between them.

- Trim ranges are exact `CMTime` values (value and timescale).
- Each media reference has an absolute path and one relative to the project. On
  opening, VEdit tries the absolute path, the relative path, then the file name
  next to the project. Missing files are left out and reported.
- LUTs are stored inside the project.
- Fields added after the first version are optional, so older projects still
  open.
- The format version is checked before anything else. A project in a newer format
  is refused.

## 8. Concurrency

- **Main actor:** the model, the player and all UI.
- **Operation queues:** work that blocks a thread while it decodes or encodes.

  | Queue | Jobs at a time |
  | --- | --- |
  | Audio analysis | 2 |
  | Still pictures | 2 |
  | Reversed movies | 1 |
  | Motion analysis | 1 |
  | Scene detection | 1 |
  | Scopes | 1 |

- **Dispatch queues:** each compositor renders on a serial queue. The pumps that
  copy tracks when subtitles are added have their own queues and never wait on a
  thread.
- **Async AVFoundation calls:** loading and export.

Values cross these boundaries as `Sendable` types such as `ProjectSnapshot`'s
render data. Where an AVFoundation object must cross, a small `@unchecked
Sendable` wrapper limits it to one queue. Simultaneous requests for the same
still or reversed movie share one job.

## 9. External interfaces

### Apple frameworks, at run time

| Framework | Used for |
| --- | --- |
| SwiftUI, AppKit, AVKit | windows, menus, panels, event handling, player view |
| AVFoundation, Core Media | loading, composition, playback, export, reading and writing movies, recording |
| MediaToolbox | `MTAudioProcessingTap` for sound cleanup |
| Core Image, Core Graphics, Core Text | rendering frames, titles and shapes |
| ImageIO | reading pictures; writing frames and GIFs |
| Vision | camera shake (`VNTranslationalImageRegistrationRequest`), tracking (`VNTrackObjectRequest`), faces (`VNDetectFaceRectanglesRequest`), people (`VNGeneratePersonSegmentationRequest`) |
| Speech | subtitles from speech (`SpeechAnalyzer`, `SpeechTranscriber`) |
| CryptoKit | SHA-256 names for cached movies |

### Other programs and services, at run time

| Target | When | How |
| --- | --- | --- |
| Finder | **Show in Finder** | `NSWorkspace.activateFileViewerSelecting` |
| Web browser | the user clicks the repository link in the About panel | standard link handling |
| Apple's servers | the user clicks **Download** for a speech language that isn't installed | macOS downloads the model through `AssetInventory` |
| Microphone | recording a voice-over | `AVAudioRecorder`, after macOS asks for permission |

The source code has no `Process` and no `URLSession` calls.

### How VEdit is called

- **Finder:** opens projects, movies and pictures through
  `AppDelegate.application(_:open:)`. VEdit owns the type `local.vedit.project`
  (`.veditproj`) and is an alternate viewer for movies and pictures.
- **Command line:** `swift run VEdit a.mov b.mp4` joins files, and
  `swift run VEdit project.veditproj` opens a project.
- **Drag and drop:** onto the window, the timeline and the media bin.

### Tools for development, build and release

None of these are needed to run the app.

| Tool | Called by | Purpose |
| --- | --- | --- |
| `swift` | `Makefile`, `build_app.sh`, `make-icon.sh` | build, test, run, draw the icon |
| `ffmpeg` | `make-sample.sh` | create test media |
| `codesign`, `plutil` | `build_app.sh` | sign and verify the app, check Info.plist |
| `sips`, `iconutil` | `make-icon.sh` | icon sizes and `.icns` |
| `git` | `bump_version.sh` | commit and tag a version |
| `gh`, `ditto`, `lipo`, `shasum` | by hand, in the release procedure | publish and check a GitHub release |

### Permissions and security

- The app uses the hardened runtime with one entitlement: audio input.
- It doesn't use the App Sandbox, so it can read media at the paths stored in a
  project.
- Info.plist explains the use of the microphone and of speech recognition.
- Releases are signed ad hoc and not notarized.

## 10. Design decisions

Reasons come from the commit history, code comments and project notes. Those
marked *(inferred)* aren't recorded anywhere: they are read from the design and
should be corrected if they are wrong.

### Platform and packaging

**D1. Apple frameworks only.**
No third-party packages.
*Why:* it follows from the local-only goal. There is nothing to update, audit or
license, and hardware decoding comes with AVFoundation *(inferred)*.
*Consequence:* formats are limited to what macOS reads, and features such as the
beat detector, sound cleanup and subtitle track writer are our own code.

**D2. Swift package instead of an Xcode project.**
Scripts assemble the app bundle.
*Why:* everything is readable text that builds from the command line
*(inferred)*.
*Consequence:* Info.plist, icon and signing are our own work. Unbundled runs
(`swift run`) need special handling of activation and launch arguments.

**D3. One module.**
*Why:* simple for a codebase of this size, with no public interfaces to maintain
*(inferred)*.
*Consequence:* layering depends on discipline, and any change rebuilds the same
module.

### Model

**D4. One observable project on the main actor.**
*Why:* views, menus and timeline always agree, and no locks are needed
*(inferred)*.
*Consequence:* `EditorProject.swift` is by far the largest file. Long work must
leave the main actor explicitly.

**D5. Undo by snapshot.**
The whole edit is stored instead of reversible commands.
*Why:* new settings are covered without writing an inverse for each operation.
Clips are value types, so copies are cheap *(inferred)*.
*Consequence:* every user change must call `recordUndo` first, and new project
state must be added to `Snapshot`.

**D6. Analysis results and keyframes are in media time.**
*Why:* trimming, splitting and changing speed leave them on the right picture.

**D7. Timeline times use a timescale of 600 000.**
*Why:* with the timescale of 1 000 000 000 that `CMTimeMultiplyByFloat64`
produces, exporting two clips after a sped-up one never finished.
*Consequence:* create times with `Timecode.time`.

**D8. Settings changed with several clips selected apply to all of them.**
Only the setting that was touched is applied.
*Why:* slideshows need the same transition, movement and length on many photos.
Pasting all settings overwrote what was different on purpose.
*Consequence:* controls capture the selected clips when they are drawn, so a
number being typed can't reach clips selected later. What belongs to one clip's
media (keyframes, stabilization, blur) still changes one clip.

**D9. Photo length is applied when the drag ends.**
*Why:* items over the photos are remapped with every change. Passing through
very short lengths would shorten titles and voice-overs for good.

### Rendering and sound

**D10. A custom compositor for everything.**
Preview, export and frame export share `VideoCompositor` and `FrameRenderer`.
*Why:* what you see is what you export.
*Consequence:* each effect is written once and can be tested by rendering frames.

**D11. Rec. 709 throughout, and declared on every frame.**
*Why:* untagged frames were read as sRGB, a visible colour shift.
*Consequence:* there is no HDR workflow.

**D12. Three rebuild keys.**
*Why:* level and colour changes take effect without interrupting playback.
*Consequence:* a setting in the wrong key shows no effect, or rebuilds too much.

**D13. Still pictures and reversed clips become cached movies.**
*Why:* they can then be trimmed, split, mixed and exported like any other clip.
*Consequence:* the first use takes time and disk space. Large pictures are
scaled down to 4096 pixels.

**D14. A second track pair only when a transition needs it.**
*Why:* passthrough exports with A/B tracks had two video tracks, and players
showed only the first part.

**D15. Explicit volume ramps.**
*Why:* AVFoundation interpolates between single volume points instead of holding
each value.

**D16. Sound cleanup in an audio processing tap.**
*Why:* it runs live in the preview and identically in the export, without
intermediate files.

### Files and export

**D17. Projects are JSON that refers to media.**
*Why:* readable, comparable with `diff`, and small. Two paths per file keep a
project working when it is moved together with its media.
*Consequence:* deleting or renaming media breaks the reference.

**D18. Passthrough is refused, not silently replaced.**
*Why:* the user chose lossless output. VEdit says why it isn't possible instead
of re-encoding unasked.

**D19. Subtitles and chapters are added after the export.**
*Why:* they are written without re-encoding, so they also work with a
passthrough export.

**D20. The user must ask for a speech model download.**
*Why:* VEdit promises not to use the network on its own.

**D25. Exports are written beside the target and swapped in at the end.**
Files the project uses are refused as a target.
*Why:* a failed, refused or cancelled export used to delete the file it was
meant to replace. Overwriting a source would break the promise that media is
never changed.
*Consequence:* replacing a file needs disk space for both versions.

**D26. Every change to the project format raises its version.**
This includes optional fields that an older version could ignore.
*Why:* an older VEdit would open such a file, and saving it would silently drop
the settings it doesn't know.
*Consequence:* an older VEdit can't open projects saved by a newer one whose
format changed. `ProjectFormatTests` fails if the format changes and the version
doesn't.

**D27. Each running VEdit autosaves into its own locked folder.**
*Why:* two running copies shared one file. The second took the first one's copy
for the remains of a crash, and could delete or overwrite it. The system
releases a file lock when a process ends in any way, so a folder that can be
locked was really left behind. A stored process ID could be in use again.
*Consequence:* several crashed sessions can be waiting. They are offered newest
first.

### Concurrency and system integration

**D21. Operation queues for blocking work.**
*Why:* blocking reads on Swift's cooperative pool starved the AVFoundation work
they were waiting for. Parking GCD threads on semaphores failed in the same way.
Jobs waiting in an `OperationQueue` hold no thread.

**D22. The app delegate opens files, not SwiftUI.**
*Why:* when Finder opened a file, SwiftUI tried to replace the single main
window, which quit the app. Both scenes now refuse external events.

**D23. AppKit's launch default is registered, never stored.**
*Why:* a stored Boolean for `NSTreatUnknownArgumentsAsOpen` crashed the system
service that draws the green button's window menu, and the menu hung.

**D24. Shortcuts without ⌘ or ⌃ go to a focused text field.**
*Why:* menu shortcuts win over the focused view, so typing a space or an "i" in
a title would otherwise start playback or set a mark.

## 11. Testing

About 285 tests use Swift Testing. They prefer real round trips over mocks:
build a composition, render frames and compare colours; export a file and read
it back; measure the loudness of an export.

- `ffmpeg` creates the sample media in `Samples/`, which isn't in git.
- Other tests write synthetic movies and click tracks with known motion or tempo.
- `VersionTests` checks that version, copyright, About panel and shortcut table
  agree.
- Speech tests are skipped if the model isn't installed. They never download one.
- There are no automated UI tests. Layout is checked with temporary snapshots.

Run them with `make test`.

## 12. Build and release

- **Version:** `Config/Version.xcconfig` is the only source. `make bump` raises
  it, commits and tags.
- **App:** `make app` builds the release binary, fills in Info.plist, adds the
  icon, signs and verifies `dist/VEdit.app`.
- **Distribution:** a zipped app attached to a GitHub release. A build has the
  architecture of the Mac it was made on.

The full procedure is in the
[vedit-release skill](../.claude/skills/vedit-release/SKILL.md).

## 13. Known limitations and risks

| Topic | Effect |
| --- | --- |
| Not notarized | Gatekeeper warns on first start. Needs a Developer ID. |
| Newer project files in VEdit 0.5.0 and older | These versions check the version number only if decoding fails. They can open a newer file without a warning and drop unknown settings on saving. Later versions refuse it. |
| Caches are never cleaned up | Reversed clips in particular can take much disk space until the user or macOS deletes them. |
| Long undo history | Each step holds the whole edit, including measured paths. Very large projects haven't been measured. |
| Size of `EditorProject` | About 2000 lines. Motion features are already in an extension; other areas could follow. |
| Rec. 709 and 8-bit rendering | HDR sources lose their extra range. |
| Face blur | A face the detector misses for a moment is visible. Check the result before publishing. |

## 14. How to add a setting

1. Add a field with a neutral default to the settings type. Make it optional if
   it is saved, so older projects still open.
2. Add it to the right rebuild key. `VideoSettings` and `AudioSettings` are
   already part of theirs.
3. For new project state, extend `Snapshot`, `ProjectSnapshot` and
   `ProjectFile`. Raise `ProjectFile.currentVersion` for any stored change, once
   per release, and update `ProjectFormatTests`.
4. If it changes the result, count it in `hasVideoChanges` or `hasAudioChanges`.
   Otherwise a passthrough export would ignore it.
5. Render it in `FrameRenderer` or mix it in `AudioMixBuilder`.
6. Add the inspector control, using `updateClips` if it makes sense for several
   clips.
7. Update the help, the manual and, for shortcuts, the README table.
8. Add a test that renders frames or reads the mix back.
