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
        }
    }
}

struct FileCommands: Commands {
    let project: EditorProject

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { project.requestImport(.replace) }
                .keyboardShortcut("o")
            Button("Add Clips…") { project.requestImport(.append) }
                .keyboardShortcut("i")
            Button(project.music == nil ? "Add Music…" : "Replace Music…") { project.requestImport(.music) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(project.isEmpty)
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
            Button("Move Left") { if let selected { project.move(selected, by: -1) } }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!project.canMove(selected, by: -1))
            Button("Move Right") { if let selected { project.move(selected, by: 1) } }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!project.canMove(selected, by: 1))
            Divider()
            Button("Remove from Timeline") { if let selected { project.remove(selected) } }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(selected == nil)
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

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Don't let AppKit treat command-line arguments as "open document" requests: SwiftUI then
        // skips creating the main window. Arguments are handled below instead.
        UserDefaults.standard.set(false, forKey: "NSTreatUnknownArgumentsAsOpen")
        // Needed when launched as a bare executable (`swift run`) rather than from an .app bundle.
        // Must happen before launch completes, or SwiftUI doesn't create the initial window.
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()

        // `swift run VEdit a.mov b.mov` opens the files, joined in that order.
        let urls = Self.fileArguments(Array(CommandLine.arguments.dropFirst()))
        if !urls.isEmpty {
            Task { await project.open(urls: urls) }
        }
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
}
