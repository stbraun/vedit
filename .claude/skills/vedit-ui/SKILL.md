---
name: vedit-ui
description: 'VEdit user interface conventions: SwiftUI scenes, menu commands and shortcuts, inspectors, timeline lanes, help window, About panel and the unsaved-changes guard. Use when adding a menu item, shortcut, inspector control, timeline interaction, help topic, or changing windows and launch behaviour.'
user-invocable: true
---

# VEdit UI

## Structure
- `VEditApp`:
  - scenes: `Window("VEdit", id: "main")` and `Window("VEdit Help", id: "help")` (`.commandsRemoved()`);
  - commands: `FileCommands`, `EditCommands`, `ClipCommands`, `PlaybackCommands`, `AppInfoCommands` (About, ⌘? Help).
- `ContentView`:
  - layout: `MediaBinView` on the left (⌥⌘B, `showMediaBin`), preview with
    `ScopesView` beside it (⌥⌘S, `showScopes`), `TransportBar`, `TimelineView`
    below, inspector on the right (⌥⌘I);
  - file import (`importTypes` per `ImportMode`), drops, and the alert "Something went wrong".
- Inspectors: `VideoInspector`, `AudioInspector` (with `VoiceOverSections`),
  `TextInspector`, `OverlayInspector`, `SubtitleInspector`, chosen by
  `EditorProject.inspectorTab`. Sliders use `InspectorSlider`, whose
  value (`NumericValue`) can be clicked to type a number and double-clicked to
  reset. `onChange` gets an undo name for typed and reset values: pass it on.
- `TimelineView` lanes are generic (`LaneItem`, `LaneDrag` with move/start/end
  modes, `laneBlock`, `applyLaneDrag`). Titles, overlays, voice-overs and
  subtitles share them. Chapters are flags on the ruler (`chapterMarker`),
  markers are pins (`markerFlag`, note popover `MarkerEditor`). Beats are
  ticks in the music row (`beatTicks`, View › Show Beats, `BeatDisplay`).
  Clips have trim handles (`ClipStripView`) with `TrimPreview`.
- Trim tools (`TrimTool`, header picker and View › Trim Tool, stored under
  `timelineTrimTool`): ripple trims and reorders; roll uses the handles;
  slip and slide use the clip body drag. All four keep the project unchanged
  until the drag ends (`TrimDrag.edit` holds a `TrimProposal`: ranges and
  shifts for drawing); `TrimPreview.showPair` shows two frames side by side.
- Split edits: a yellow J/L badge at the cut (`splitEditMarker`); the clip
  menu has "Split Edit to Next Clip" and "Detach Audio".
- `ClipStripView` draws the volume keyframe line (drag points, undo on the
  first change) and picture keyframe diamonds.
- Following a subject: `project.followRequest` shows `SubjectPickerView`
  over the preview; dragging a box calls `project.follow`.
- Snapping (`Timeline/Snapping.swift`, View › Snapping, N): drags and scrubbing
  snap to `project.snapTargets(playhead:excluding:)`; a new lane item must be
  added there and get a `SnapExclusion` case. `snapGuide` draws the line.
- Selection: title, overlay, subtitle and voice-over selections exclude each
  other. Delete removes the selected one of these, else the selected clips.
  Clips: `selectClip(_:toggling:extending:)` (⌘-click, ⇧-click) fills
  `selectedClipIDs`; setting `selectedClipID` to a clip outside it starts a
  new selection. Dragging a selected clip moves the group (`ClipDrag.group`).
- Several clips selected: the Video and Audio inspectors show `selectedClip` and
  change all selected clips with `project.updateClips(ids,…)`. Capture `ids` when
  the control is drawn (a typed number must reach the clips it was begun for),
  change only the touched field, and show "Mixed" in pickers (`commonValue`).
  Settings tied to one clip's media (keyframes, stabilization, blur regions,
  split edits) use `updateClip`.
- Media bin: `project.mediaBin` (imported plus used media). Drops from the bin
  or Finder onto the clip track go through `MediaDropDelegate` (insert at the
  nearest boundary, blue line); drops on the bin only import.
- Shuttle: `PlayerController.shuttle(forward:)` / `stopShuttling()` for J/L/K;
  `shuttleRate` shows in the transport bar.
- `AppDelegate` owns `RecentProjects` (File › Open Recent, own defaults key),
  `Autosaver` (copy in Application Support/VEdit/Autosave, in a locked folder
  per running VEdit, every 20 s while
  unsaved, recovery alert at launch, removed on quit) and `VoiceOverRecorder`
  (in the environment; `VoiceOverRecording` starts and stops it).
- Files from Finder arrive in `AppDelegate.application(_:open:)`, not
  `.onOpenURL` (see CLAUDE.md); never let a scene handle external events.
- Longer background work shows `project.activity` as a progress overlay.

## Rules
- Every user change calls `project.recordUndo(name)` first; the undo name shows in
  the Edit menu.
- Shortcuts without ⌘/⌃ must keep working in text fields:
  `AppDelegate.routeToTextField` hands such keys to a focused `NSTextView`.
- New menu items or shortcuts: update `Help/HelpContent.swift` (topic text and
  `HelpContent.shortcuts`) and the README table. `VersionTests` rejects
  duplicate keys.
- Closing, quitting and opening ask about unsaved changes:
  `ProjectDocument.confirmDiscardingChanges`, `WindowDocumentState.CloseGuard`
  (proxies the window delegate), `applicationShouldTerminate`.
- About: `AboutPanel.show()`. The copyright is in `VEditVersion.copyright`
  (repeated in `Packaging/Info.plist` and `LICENSE.txt`).
- The window title is `project.displayName`.

## Checking UI
Build a temporary `Sources/VEdit/DebugSelfTest.swift` under `#if DEBUG`,
started from `applicationDidFinishLaunching` when an env var is set:
- Snapshot windows with `bitmapImageRepForCachingDisplay` and `cacheDisplay`
  (run with the sandbox disabled).
- Standalone `NSHostingView` windows need `isReleasedWhenClosed = false`.
- Snapshot sheets through `NSApp.windows.first { $0.isSheet }`.
- Sidebar materials render white in snapshots.
- Remove the file and the hook before committing.
