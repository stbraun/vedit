// VEdit > About VEdit: the standard About panel with version, build, copyright and
// credits. Set explicitly, so unbundled runs (`make run`) show the same as VEdit.app.

import AppKit

@MainActor
enum AboutPanel {
    static func show() {
        NSApplication.shared.orderFrontStandardAboutPanel(options: options)
        NSApplication.shared.activate()
    }

    static var options: [NSApplication.AboutPanelOptionKey: Any] {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: "VEdit",
            // "Version 0.1.0 (1)" as in other apps; the panel adds the parentheses
            // around .version unless it is empty.
            .applicationVersion: VEditVersion.build == nil
                ? "Development version (not packaged)" : "Version \(VEditVersion.current)",
            .version: VEditVersion.build ?? "",
            .credits: credits,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): VEditVersion.copyright,
        ]
        if let icon = NSApplication.shared.applicationIconImage {
            options[.applicationIcon] = icon
        }
        return options
    }

    /// Centered small text with the repository as a link.
    static var credits: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 6
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let text = NSMutableAttributedString()
        func add(_ string: String, _ extra: [NSAttributedString.Key: Any] = [:]) {
            text.append(NSAttributedString(string: string, attributes: base.merging(extra) { $1 }))
        }
        add("A video editor that runs entirely on your Mac: join, trim and split clips, "
            + "correct colour and sound, add titles and overlays.\n")
        add("Built with Swift, SwiftUI, AVFoundation and Core Image.\n")
        add("MIT License · ")
        add(VEditVersion.repository.absoluteString, [.link: VEditVersion.repository])
        return text
    }
}
