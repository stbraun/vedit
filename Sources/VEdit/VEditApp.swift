import AppKit
import SwiftUI

@main
struct VEditApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("VEdit", id: "main") {
            ContentView()
                .environment(appDelegate.project)
                .environment(appDelegate.player)
                .frame(minWidth: 800, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 760)
        .commands {
            FileCommands(project: appDelegate.project)
            EditCommands(project: appDelegate.project)
            ClipCommands(project: appDelegate.project, player: appDelegate.player)
            PlaybackCommands(player: appDelegate.player)
            AppInfoCommands()
        }

        Window("VEdit Help", id: HelpView.windowID) {
            HelpView()
        }
        .defaultSize(width: 900, height: 640)
        .commandsRemoved()
    }
}

/// VEdit > About VEdit and Help > VEdit Help (⌘?).
struct AppInfoCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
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
            Button("Add Clips…") { project.requestImport(.append) }
                .keyboardShortcut("i")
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
    }
}

struct ClipCommands: Commands {
    let project: EditorProject
    let player: PlayerController

    /// What Delete removes: the selected title, else the selected overlay, else the selected clip.
    private var removeTitle: String {
        if project.selectedTitleID != nil { return "Remove Title" }
        if project.selectedOverlayID != nil { return "Remove Overlay" }
        return "Remove from Timeline"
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
            Button("Move Left") { if let selected { project.move(selected, by: -1) } }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!project.canMove(selected, by: -1))
            Button("Move Right") { if let selected { project.move(selected, by: 1) } }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!project.canMove(selected, by: 1))
            Divider()
            Button("Add Title at Playhead") { project.addTitle(at: player.currentTime.seconds) }
                .keyboardShortcut("t")
                .disabled(project.isEmpty)
            Button("Add Overlay at Playhead…") { project.requestOverlayImport(at: player.currentTime.seconds) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(project.isEmpty)
            Divider()
            Button(removeTitle) {
                if let title = project.selectedTitleID {
                    project.removeTitle(title)
                } else if let overlay = project.selectedOverlayID {
                    project.removeOverlay(overlay)
                } else if let selected {
                    project.remove(selected)
                }
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(selected == nil && project.selectedTitleID == nil && project.selectedOverlayID == nil)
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()

        // `swift run VEdit a.mov b.mov` opens the files, joined in that order.
        let urls = Self.fileArguments(Array(CommandLine.arguments.dropFirst()))
        if let projectFile = urls.first(where: ProjectFile.isProjectFile) {
            Task { await project.openProject(at: projectFile) }
        } else if !urls.isEmpty {
            Task { await project.open(urls: urls) }
        }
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
        ProjectDocument.confirmDiscardingChanges(project) ? .terminateNow : .terminateCancel
    }
}
