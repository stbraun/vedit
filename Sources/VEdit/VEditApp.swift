import AppKit
import SwiftUI

@main
struct VEditApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("VEdit", id: MainWindow.id) {
            ContentView()
                .environment(appDelegate.project)
                .environment(appDelegate.player)
                .environment(appDelegate.recorder)
                .frame(minWidth: 800, minHeight: 520)
                .onAppear { MainWindow.isOpen = true }
                .onDisappear { MainWindow.isOpen = false }
        }
        .defaultSize(width: 1100, height: 760)
        // Opened files go to `AppDelegate.application(_:open:)`. Left to SwiftUI, they made it
        // replace the window, which quit the app (asking about unsaved changes first).
        .handlesExternalEvents(matching: [])
        .commands {
            FileCommands(project: appDelegate.project, player: appDelegate.player, recents: appDelegate.recents)
            EditCommands(project: appDelegate.project)
            ClipCommands(project: appDelegate.project, player: appDelegate.player, recorder: appDelegate.recorder)
            PlaybackCommands(player: appDelegate.player)
            ViewCommands()
            AppInfoCommands()
        }

        Window("VEdit Help", id: HelpView.windowID) {
            HelpView()
        }
        .defaultSize(width: 900, height: 640)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
    }
}

/// View menu: timeline options.
struct ViewCommands: Commands {
    @AppStorage(Snapping.defaultsKey) private var snapping = true
    @AppStorage(ScopesView.visibleKey) private var showScopes = false
    @AppStorage(MediaBinView.visibleKey) private var showMediaBin = false
    @AppStorage(BeatDisplay.defaultsKey) private var showBeats = true
    @AppStorage(TrimTool.defaultsKey) private var trimTool: TrimTool = .ripple

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Toggle("Snapping", isOn: $snapping)
                .keyboardShortcut("n", modifiers: [])
            Toggle("Show Beats", isOn: $showBeats)
            Picker("Trim Tool", selection: $trimTool) {
                ForEach(TrimTool.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Show Scopes", isOn: $showScopes)
                .keyboardShortcut("s", modifiers: [.command, .option])
            Toggle("Show Media Bin", isOn: $showMediaBin)
                .keyboardShortcut("b", modifiers: [.command, .option])
            Divider()
        }
    }
}

/// The main window, opened by the app when files arrive without it: SwiftUI doesn't create it
/// for a launch with files, as no scene handles them.
@MainActor
enum MainWindow {
    static let id = "main"
    static var isOpen = false
    private static var openWindow: OpenWindowAction?

    static func store(_ action: OpenWindowAction) {
        openWindow = action
    }

    static func open() {
        if !isOpen { openWindow?(id: id) }
    }
}

/// VEdit > About VEdit and Help > VEdit Help (⌘?).
struct AppInfoCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Lets the app delegate open the main window (see `MainWindow`).
        let _ = MainWindow.store(openWindow)
        CommandGroup(replacing: .appInfo) {
            Button("About VEdit") { AboutPanel.show() }
        }
        CommandGroup(replacing: .help) {
            Button("VEdit Help") { openWindow(id: HelpView.windowID) }
                .keyboardShortcut("?", modifiers: .command)
        }
    }
}

struct FileCommands: Commands {
    let project: EditorProject
    let player: PlayerController
    let recents: RecentProjects

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project") {
                if ProjectDocument.confirmDiscardingChanges(project) { project.newProject() }
            }
            .keyboardShortcut("n")
            Button("Open…") {
                if ProjectDocument.confirmDiscardingChanges(project) { project.requestImport(.replace) }
            }
            .keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(recents.existing, id: \.self) { url in
                    Button(url.deletingPathExtension().lastPathComponent) {
                        if ProjectDocument.confirmDiscardingChanges(project) {
                            Task { await project.openProject(at: url) }
                        }
                    }
                }
                if !recents.urls.isEmpty { Divider() }
                Button("Clear Menu") { recents.clear() }
                    .disabled(recents.urls.isEmpty)
            }
            Button("Add Clips…") { project.requestImport(.append) }
                .keyboardShortcut("i")
            Button("Import Media to Bin…") {
                UserDefaults.standard.set(true, forKey: MediaBinView.visibleKey)
                project.requestImport(.bin)
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(project.isEmpty)
            Button(project.music == nil ? "Add Music…" : "Replace Music…") { project.requestImport(.music) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(project.isEmpty)
            Divider()
            Button("Save Project") { ProjectDocument.save(project) }
                .keyboardShortcut("s")
                .disabled(project.isEmpty && project.projectURL == nil)
            Button("Save Project As…") { ProjectDocument.save(project, as: true) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(project.isEmpty && project.projectURL == nil)
            Divider()
            Button("Export…") { project.isExportPresented = true }
                .keyboardShortcut("e")
                .disabled(project.isEmpty)
            Button("Export Current Frame…") { CurrentFrameExport.run(project: project, time: player.currentTime) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(project.isEmpty)
            Button("Export Animated GIF…") { project.isGIFExportPresented = true }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(project.isEmpty)
        }
    }
}

struct EditCommands: Commands {
    let project: EditorProject

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(project.undoActionName.map { "Undo \($0)" } ?? "Undo") { project.undo() }
                .keyboardShortcut("z")
                .disabled(!project.canUndo)
            Button(project.redoActionName.map { "Redo \($0)" } ?? "Redo") { project.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!project.canRedo)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Select All Clips") { project.selectAllClips() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(project.isEmpty)
            Button("Copy Clip Settings") { project.copyClipSettings() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(project.selectedClip == nil)
            Button(pasteTitle) { project.pasteClipSettings() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(!project.canPasteClipSettings)
            Menu("Paste Some Clip Settings") {
                ForEach(EditorProject.PastedSettings.allCases.filter { $0 != .all }) { part in
                    Button(part.title) { project.pasteClipSettings(part) }
                }
            }
            .disabled(!project.canPasteClipSettings)
        }
    }

    private var pasteTitle: String {
        let count = project.selectedClipIDs.count
        return count > 1 ? "Paste Clip Settings to \(count) Clips" : "Paste Clip Settings"
    }
}

struct ClipCommands: Commands {
    let project: EditorProject
    let player: PlayerController
    let recorder: VoiceOverRecorder

    /// What Delete removes: the selected title, else the selected overlay, else the selected clip.
    private var removeTitle: String {
        if project.selectedTitleID != nil { return "Remove Title" }
        if project.selectedOverlayID != nil { return "Remove Overlay" }
        if project.selectedSubtitleID != nil { return "Remove Subtitle" }
        if project.selectedVoiceOverID != nil { return "Remove Voice-over" }
        let count = project.selectedClipIDs.count
        return count > 1 ? "Remove \(count) Clips from Timeline" : "Remove from Timeline"
    }

    private var canDetectScenes: Bool {
        guard let clip = project.selectedClip, project.activity == nil else { return false }
        return !clip.isStill && !clip.isFreezeFrame
    }

    private var canReverseSelection: Bool {
        guard let clip = project.selectedClip, project.activity == nil else { return false }
        return !clip.isStill && !clip.isFreezeFrame
    }

    var body: some Commands {
        CommandMenu("Clip") {
            let selected = project.selectedClipID
            Button("Trim Start to Playhead") { project.trimStart(at: player.currentTime) }
                .keyboardShortcut("i", modifiers: .option)
                .disabled(project.isEmpty)
            Button("Trim End to Playhead") { project.trimEnd(at: player.currentTime) }
                .keyboardShortcut("o", modifiers: .option)
                .disabled(project.isEmpty)
            Button("Reset Trim") { if let selected { project.resetTrim(selected) } }
                .disabled(!(project.selectedClip?.isTrimmed ?? false))
            Divider()
            Button("Split at Playhead") { project.split(at: player.currentTime) }
                .keyboardShortcut("b")
                .disabled(project.isEmpty)
            Button("Duplicate") { if let selected { project.duplicate(selected) } }
                .keyboardShortcut("d")
                .disabled(selected == nil)
            Button("Freeze Frame") { project.freezeFrame(at: player.currentTime) }
                .keyboardShortcut("f", modifiers: .option)
                .disabled(project.isEmpty)
            Button("Split at Scene Cuts") {
                if let selected { Task { await project.splitAtSceneCuts(selected) } }
            }
            .disabled(!canDetectScenes)
            Button("Detach Audio") {
                if let selected { Task { await project.detachAudio(selected) } }
            }
            .disabled(selected.map { project.detachProblem($0) != nil } ?? true)
            Button(project.selectedClip?.isReversed == true ? "Play Forwards" : "Play Backwards") {
                if let clip = project.selectedClip { Task { await project.setReversed(clip.id, !clip.isReversed) } }
            }
            .disabled(!canReverseSelection)
            Divider()
            Button("Mark In") { project.setMarkIn(player.currentTime) }
                .keyboardShortcut("i", modifiers: [])
                .disabled(project.isEmpty)
            Button("Mark Out") { project.setMarkOut(player.currentTime) }
                .keyboardShortcut("o", modifiers: [])
                .disabled(project.isEmpty)
            Button("Clear Marks") { project.clearMarks() }
                .keyboardShortcut("x", modifiers: .option)
                .disabled(project.markIn == nil && project.markOut == nil)
            Button("Ripple Delete Marked Range") { project.rippleDelete() }
                .keyboardShortcut(.delete, modifiers: .shift)
                .disabled(project.markedRange == nil)
            Divider()
            Button("Add Marker") { project.addMarker(at: player.currentTime.seconds) }
                .keyboardShortcut("m", modifiers: [])
                .disabled(project.isEmpty)
            Button("Go to Previous Marker") {
                if let marker = project.marker(before: player.currentTime.seconds) { player.seek(toSeconds: marker.time) }
            }
            .keyboardShortcut(.leftArrow, modifiers: .option)
            .disabled(project.markers.isEmpty)
            Button("Go to Next Marker") {
                if let marker = project.marker(after: player.currentTime.seconds) { player.seek(toSeconds: marker.time) }
            }
            .keyboardShortcut(.rightArrow, modifiers: .option)
            .disabled(project.markers.isEmpty)
            BeatSplitMenu()
                .environment(project)
            Divider()
            Button("Move Left") { project.moveSelection(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!project.canMoveSelection(by: -1))
            Button("Move Right") { project.moveSelection(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!project.canMoveSelection(by: 1))
            Divider()
            Button("Add Title at Playhead") { project.addTitle(at: player.currentTime.seconds) }
                .keyboardShortcut("t")
                .disabled(project.isEmpty)
            Menu("Add Shape at Playhead") {
                ForEach(ShapeGraphic.Kind.allCases) { kind in
                    Button(kind.title) {
                        project.addShape(at: player.currentTime.seconds, kind: kind)
                        project.inspectorTab = .text
                    }
                }
            }
            .disabled(project.isEmpty)
            Button("Add Overlay at Playhead…") { project.requestOverlayImport(at: player.currentTime.seconds) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(project.isEmpty)
            Button("Add Subtitle at Playhead") {
                project.addSubtitle(at: player.currentTime.seconds)
                project.inspectorTab = .subtitles
            }
            .keyboardShortcut("t", modifiers: .option)
            .disabled(project.isEmpty)
            Button("Add Chapter Marker") { project.addChapter(at: player.currentTime.seconds) }
                .keyboardShortcut("m", modifiers: .option)
                .disabled(project.isEmpty)
            Button(recorder.isRecording ? "Stop Recording Voice-over" : "Record Voice-over at Playhead") {
                VoiceOverRecording.toggle(project: project, player: player, recorder: recorder)
            }
            .keyboardShortcut("r", modifiers: .option)
            .disabled(project.isEmpty)
            Divider()
            Button(removeTitle) {
                if let title = project.selectedTitleID {
                    project.removeTitle(title)
                } else if let overlay = project.selectedOverlayID {
                    project.removeOverlay(overlay)
                } else if let subtitle = project.selectedSubtitleID {
                    project.removeSubtitle(subtitle)
                } else if let voiceOver = project.selectedVoiceOverID {
                    project.removeVoiceOver(voiceOver)
                } else if selected != nil {
                    project.removeSelectedClips()
                }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(selected == nil && project.selectedTitleID == nil && project.selectedOverlayID == nil
                      && project.selectedSubtitleID == nil && project.selectedVoiceOverID == nil)
        }
    }
}

struct PlaybackCommands: Commands {
    let player: PlayerController

    var body: some Commands {
        CommandMenu("Playback") {
            Group {
                Button(player.isPlaying ? "Pause" : "Play") { player.togglePlayback() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("Play Backwards / Faster") { player.shuttle(forward: false) }
                    .keyboardShortcut("j", modifiers: [])
                Button("Stop") { player.stopShuttling() }
                    .keyboardShortcut("k", modifiers: [])
                Button("Play Forwards / Faster") { player.shuttle(forward: true) }
                    .keyboardShortcut("l", modifiers: [])
                Divider()
                Button("Previous Frame") { player.step(frames: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next Frame") { player.step(frames: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button("Back 1 Second") { player.jump(seconds: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: .shift)
                Button("Forward 1 Second") { player.jump(seconds: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: .shift)
                Divider()
                Button("Go to Start") { player.goToStart() }
                    .keyboardShortcut(.home, modifiers: [])
                Button("Go to End") { player.goToEnd() }
                    .keyboardShortcut(.end, modifiers: [])
            }
            .disabled(!player.hasItem)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let project = EditorProject()
    let player = PlayerController()
    let recents = RecentProjects()
    let recorder = VoiceOverRecorder()
    private(set) lazy var autosaver = Autosaver(project: project)

    private var keyMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            Self.routeToTextField(event) ? nil : event
        }
        Self.registerLaunchDefaults()
        // Needed when launched as a bare executable (`swift run`) rather than from an .app bundle.
        // Must happen before launch completes, or SwiftUI doesn't create the initial window.
        NSApp.setActivationPolicy(.regular)
    }

    /// Files opened from Finder (Open With, double-click, dropping on the Dock icon). Handled here
    /// rather than with SwiftUI's `onOpenURL`: for the single `Window` scene, SwiftUI didn't
    /// deliver files to the open window, but tried to replace it, which asked about unsaved
    /// changes and then quit.
    func application(_ application: NSApplication, open urls: [URL]) {
        NSApp.activate()
        // After launch has finished creating scenes.
        DispatchQueue.main.async { MainWindow.open() }
        Task { await ProjectDocument.receive(urls, into: project) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        project.onProjectFileUsed = { [recents] url in recents.note(url) }

        // `swift run VEdit a.mov b.mov` opens the files, joined in that order.
        let urls = Self.fileArguments(Array(CommandLine.arguments.dropFirst()))
        if urls.isEmpty {
            // Newest first, until one is recovered; the others are offered at the next launch.
            for recovery in autosaver.pendingRecoveries() where offerRecovery(recovery) { break }
        } else if let projectFile = urls.first(where: ProjectFile.isProjectFile) {
            Task { await project.openProject(at: projectFile) }
        } else if !urls.isEmpty {
            Task { await project.open(urls: urls) }
        }
        autosaver.start()
    }

    /// A copy left by autosave means a session ended without saving or discarding its changes (a
    /// crash, say): offer to bring them back. Returns whether the user wants to.
    private func offerRecovery(_ recovery: Autosaver.Recovery) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Recover unsaved changes?"
        let name = recovery.originalURL?.deletingPathExtension().lastPathComponent ?? "an untitled project"
        let date = recovery.date.formatted(date: .abbreviated, time: .shortened)
        alert.informativeText = "VEdit didn't quit normally. Changes to \(name) were autosaved on \(date)."
        alert.addButton(withTitle: "Recover")
        alert.addButton(withTitle: "Discard")
        guard alert.runModal() == .alertFirstButtonReturn else {
            autosaver.discard(recovery)
            return false
        }
        Task {
            if await project.recoverProject(from: recovery.copyURL, originalURL: recovery.originalURL) {
                autosaver.takeOver(recovery)
            } else if let kept = autosaver.setAside(recovery) {
                project.errorMessage = [project.errorMessage, "The autosaved copy was kept: \(kept.path)"]
                    .compactMap { $0 }.joined(separator: "\n\n")
            }
        }
        return true
    }

    static let treatArgumentsAsOpenKey = "NSTreatUnknownArgumentsAsOpen"

    /// Don't let AppKit treat command-line arguments as "open document" requests: SwiftUI then
    /// skips creating the main window. Arguments are handled in `applicationDidFinishLaunching`.
    ///
    /// Registered in memory, as the string AppKit expects, never stored: system view services
    /// working for the app (the green button's window menu) read the app's stored defaults, and
    /// a stored Bool made them crash, so the menu hung and never appeared. Versions up to 0.1.0
    /// stored it; that copy is removed here.
    static func registerLaunchDefaults(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: treatArgumentsAsOpenKey)
        defaults.register(defaults: [treatArgumentsAsOpenKey: "NO"])
    }

    /// Several menu shortcuts have no ⌘ or ⌃ (Space, arrows, Home/End, Delete, I/O, ⌥-letters).
    /// Menu shortcuts win over the focused view, so while a text field is being edited such keys
    /// are handed to it directly instead. Returns true when the event was delivered that way.
    static func routeToTextField(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control]).isEmpty,
              let window = event.window, window.firstResponder is NSTextView
        else { return false }
        window.sendEvent(event)
        return true
    }

    /// File paths from the command line, skipping `-Flag value` pairs that macOS or Xcode may add.
    nonisolated static func fileArguments(_ arguments: [String]) -> [URL] {
        var urls: [URL] = []
        var skipNext = false
        for argument in arguments {
            if skipNext { skipNext = false; continue }
            if argument.hasPrefix("-") { skipNext = true; continue }
            urls.append(URL(fileURLWithPath: argument).standardizedFileURL)
        }
        return urls
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ProjectDocument.confirmDiscardingChanges(project) else { return .terminateCancel }
        // A recording still running is kept in the voice-over folder.
        _ = recorder.stop()
        autosaver.stop()
        autosaver.discard()
        return .terminateNow
    }
}
