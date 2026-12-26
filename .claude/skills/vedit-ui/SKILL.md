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
  - layout: preview with `TransportBar`, `TimelineView` below, inspector on the right (⌥⌘I);
  - file import (`importTypes` per `ImportMode`), drops, `.onOpenURL`, and the alert "Something went wrong".
- Inspectors: `VideoInspector`, `AudioInspector`, `TextInspector`,
  `OverlayInspector`, chosen by `EditorProject.inspectorTab`. Sliders use
  `InspectorSlider` (value label, double-click reset).
- `TimelineView` lanes are generic (`LaneItem`, `LaneDrag` with move/start/end
  modes, `laneBlock`, `applyLaneDrag`). Titles and overlays share them. Clips have
  trim handles (`ClipStripView`) with `TrimPreview`.
- Selection: `selectedTitleID` and `selectedOverlayID` exclude each other.
  Delete removes the title, else the overlay, else the clip.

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
