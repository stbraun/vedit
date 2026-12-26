import AppKit
import SwiftUI

/// Saving and opening project files, and the "save changes?" question, with AppKit panels.
@MainActor
enum ProjectDocument {
    /// Saves to the project's file, asking where first for a new project or Save As.
    /// Returns false when cancelled or when saving failed (the error is shown).
    @discardableResult
    static func save(_ project: EditorProject, as saveAs: Bool = false) -> Bool {
        var destination = project.projectURL
        if saveAs || destination == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [ProjectFile.contentType]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = project.displayName + "." + ProjectFile.fileExtension
            panel.directoryURL = project.projectURL?.deletingLastPathComponent()
                ?? project.clips.first?.url.deletingLastPathComponent()
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            destination = url
        }
        guard let destination else { return false }
        do {
            try project.save(to: destination)
            return true
        } catch {
            project.errorMessage = "The project could not be saved: \(error.localizedDescription)"
            return false
        }
    }

    /// With unsaved changes, asks whether to save them first. Returns false to cancel what was
    /// about to replace the project.
    static func confirmDiscardingChanges(_ project: EditorProject) -> Bool {
        guard project.hasUnsavedChanges, !project.isEmpty || project.projectURL != nil else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to “\(project.displayName)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(project)
        case .alertSecondButtonReturn: return false
        default: return true
        }
    }

    /// Files from Finder, drag and drop or the command line: a project file replaces the project
    /// (after asking about unsaved changes); media starts a project or is appended.
    static func receive(_ urls: [URL], into project: EditorProject) async {
        if let projectURL = urls.first(where: ProjectFile.isProjectFile) {
            guard confirmDiscardingChanges(project) else { return }
            await project.openProject(at: projectURL)
        } else {
            await project.receive(urls: urls)
        }
    }
}

/// Shows the project file in the window's title bar (proxy icon), marks unsaved changes, and asks
/// about them before the window closes (closing the window quits the app).
struct WindowDocumentState: NSViewRepresentable {
    let project: EditorProject
    /// Passed in (not read from `project` here) so that SwiftUI updates the view when they change.
    let url: URL?
    let isEdited: Bool

    func makeCoordinator() -> CloseGuard { CloseGuard(project: project) }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let (url, isEdited) = (url, isEdited)
        let closeGuard = context.coordinator
        // The view joins its window after the first update.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.representedURL = url
            window.isDocumentEdited = isEdited
            closeGuard.install(on: window)
        }
    }

    /// Sits in front of SwiftUI's window delegate: answers `windowShouldClose` and passes
    /// everything else on.
    @MainActor
    final class CloseGuard: NSObject, NSWindowDelegate {
        private let project: EditorProject
        /// Read by the nonisolated NSObject forwarding overrides; AppKit only uses window delegates
        /// on the main thread.
        nonisolated(unsafe) private weak var original: (any NSWindowDelegate)?

        init(project: EditorProject) {
            self.project = project
        }

        func install(on window: NSWindow) {
            guard window.delegate !== self else { return }
            original = window.delegate
            window.delegate = self
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard ProjectDocument.confirmDiscardingChanges(project) else { return false }
            // Answered: quitting (which follows) doesn't ask again.
            project.markChangesHandled()
            return original?.windowShouldClose?(sender) ?? true
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original?.responds(to: selector) ?? false)
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
    }
}
