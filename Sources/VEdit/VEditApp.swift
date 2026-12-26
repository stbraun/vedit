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
            CommandGroup(replacing: .newItem) {
                Button("Open…") { appDelegate.project.isImporterPresented = true }
                    .keyboardShortcut("o")
            }
            PlaybackCommands(player: appDelegate.player)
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

        // `swift run VEdit path/to/movie.mov` opens the file directly.
        let fileArgs = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if let path = fileArgs.first {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            Task { await project.open(url: url) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
