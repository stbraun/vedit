import AppKit
import Observation

/// File > Open Recent: the project files opened or saved last, newest first. Kept in VEdit's
/// own defaults key (and reported to the system for the Dock menu).
@MainActor
@Observable
final class RecentProjects {
    static let limit = 10
    static let defaultsKey = "recentProjects"

    private(set) var urls: [URL] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let reportsToSystem: Bool

    init(defaults: UserDefaults = .standard, reportsToSystem: Bool = true) {
        self.defaults = defaults
        self.reportsToSystem = reportsToSystem
        urls = (defaults.stringArray(forKey: Self.defaultsKey) ?? []).map { URL(fileURLWithPath: $0) }
    }

    /// The listed projects that still exist.
    var existing: [URL] { urls.filter { FileManager.default.fileExists(atPath: $0.path) } }

    func note(_ url: URL) {
        let url = url.standardizedFileURL
        urls.removeAll { $0.standardizedFileURL == url }
        urls.insert(url, at: 0)
        if urls.count > Self.limit { urls.removeLast(urls.count - Self.limit) }
        store()
        if reportsToSystem { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
    }

    func clear() {
        urls = []
        store()
        if reportsToSystem { NSDocumentController.shared.clearRecentDocuments(nil) }
    }

    private func store() {
        defaults.set(urls.map(\.path), forKey: Self.defaultsKey)
    }
}

/// Writes a copy of the project while it has unsaved changes, so they survive a crash. The copy
/// is removed when the changes are saved or discarded; one left behind at launch means VEdit
/// didn't quit normally, and is offered for recovery.
@MainActor
final class Autosaver {
    struct Info: Codable {
        /// The project file the copy belongs to; nil for an untitled project.
        var projectPath: String?
        var date: Date
    }

    /// A copy found at launch.
    struct Recovery {
        let copyURL: URL
        let originalURL: URL?
        let date: Date
    }

    static let interval: Duration = .seconds(20)

    let directory: URL
    private let project: EditorProject
    private var savedRevision: Int?
    private var loop: Task<Void, Never>?

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VEdit/Autosave", isDirectory: true)
    }

    var copyURL: URL { directory.appendingPathComponent("Autosave.veditproj") }
    private var infoURL: URL { directory.appendingPathComponent("Autosave.json") }

    init(project: EditorProject, directory: URL = Autosaver.defaultDirectory) {
        self.project = project
        self.directory = directory
    }

    /// The copy left by a session that didn't end normally, if any.
    func pendingRecovery() -> Recovery? {
        guard FileManager.default.fileExists(atPath: copyURL.path) else { return nil }
        let info = (try? Data(contentsOf: infoURL)).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
        return Recovery(copyURL: copyURL, originalURL: info?.projectPath.map { URL(fileURLWithPath: $0) },
                        date: info?.date ?? Date())
    }

    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                self?.tick()
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Writes the copy if there are unsaved changes it doesn't have yet; removes it when there
    /// are none.
    func tick() {
        guard project.hasUnsavedChanges, !project.isEmpty else {
            discard()
            return
        }
        guard project.revision != savedRevision else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try project.autosaveData().write(to: copyURL, options: .atomic)
            let info = Info(projectPath: project.projectURL?.path, date: Date())
            try JSONEncoder().encode(info).write(to: infoURL, options: .atomic)
            savedRevision = project.revision
        } catch {
            // Autosave is a safety net; a failure here must not interrupt editing.
        }
    }

    /// Moves a copy that couldn't be recovered out of the way of the next autosave, and returns
    /// where it is now: another version of VEdit may still open it.
    func setAside() -> URL? {
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)
            .time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let kept = directory.appendingPathComponent("Not recovered \(stamp).veditproj")
        guard (try? FileManager.default.moveItem(at: copyURL, to: kept)) != nil else { return nil }
        discard()
        return kept
    }

    /// Removes the copy (changes saved, discarded, or recovered and now autosaved afresh).
    func discard() {
        try? FileManager.default.removeItem(at: copyURL)
        try? FileManager.default.removeItem(at: infoURL)
        savedRevision = nil
    }
}
