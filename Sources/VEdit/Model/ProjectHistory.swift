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

/// A lock on a file, held until this object goes away. The system also releases it when the process
/// ends in any way, so a lock that can be taken belongs to nobody who is still running.
private final class FileLock {
    private let descriptor: Int32

    /// Nil when someone else holds the lock. Where locking doesn't work at all (some network
    /// volumes), nobody can hold one, and it counts as taken.
    init?(_ url: URL) {
        descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            close(descriptor)
            return nil
        }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }
}

/// Writes a copy of the project while it has unsaved changes, so they survive a crash. The copy
/// is removed when the changes are saved or discarded; one left behind at launch means VEdit
/// didn't quit normally, and is offered for recovery.
///
/// Several running copies of VEdit don't get in each other's way: each has a folder of its own in
/// `directory` and keeps it locked. Only folders nobody holds a lock on are offered.
@MainActor
final class Autosaver {
    struct Info: Codable {
        /// The project file the copy belongs to; nil for an untitled project.
        var projectPath: String?
        var date: Date
    }

    /// A copy found at launch. It stays locked while this value exists, so that no other VEdit
    /// offers it too.
    struct Recovery {
        let copyURL: URL
        let originalURL: URL?
        let date: Date
        /// The folder of the session that left it.
        fileprivate let folder: URL
        fileprivate let lock: FileLock?
    }

    static let interval: Duration = .seconds(20)
    private static let copyName = "Autosave.veditproj"
    private static let infoName = "Autosave.json"
    private static let lockName = "lock"

    let directory: URL
    /// This session's folder; it exists while there is a copy.
    private let folder: URL
    private var lock: FileLock?
    private let project: EditorProject
    private var savedRevision: Int?
    private var loop: Task<Void, Never>?

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VEdit/Autosave", isDirectory: true)
    }

    init(project: EditorProject, directory: URL = Autosaver.defaultDirectory) {
        self.project = project
        self.directory = directory
        folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// The copies left by sessions that didn't end normally, newest first.
    func pendingRecoveries() -> [Recovery] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        // Versions up to 0.6.0 wrote a single copy, not locked, into `directory` itself.
        return ([directory] + folders).compactMap { folder in
            let copy = folder.appendingPathComponent(Self.copyName)
            guard FileManager.default.fileExists(atPath: copy.path) else { return nil }
            var lock: FileLock?
            if folder != directory {
                lock = FileLock(folder.appendingPathComponent(Self.lockName))
                // Nil: that VEdit is still running. The copy may also have gone just now.
                guard lock != nil, FileManager.default.fileExists(atPath: copy.path) else { return nil }
            }
            let info = (try? Data(contentsOf: folder.appendingPathComponent(Self.infoName)))
                .flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
            return Recovery(copyURL: copy, originalURL: info?.projectPath.map { URL(fileURLWithPath: $0) },
                            date: info?.date ?? Date(), folder: folder, lock: lock)
        }
        .sorted { $0.date > $1.date }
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
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if lock == nil { lock = FileLock(folder.appendingPathComponent(Self.lockName)) }
            try project.autosaveData().write(to: folder.appendingPathComponent(Self.copyName), options: .atomic)
            let info = Info(projectPath: project.projectURL?.path, date: Date())
            try JSONEncoder().encode(info).write(to: folder.appendingPathComponent(Self.infoName), options: .atomic)
            savedRevision = project.revision
        } catch {
            // Autosave is a safety net; a failure here must not interrupt editing.
        }
    }

    /// Call when `recovery` has been loaded into the project: saves it as this session's copy and
    /// removes the old one, unless that didn't work (it is offered again then).
    func takeOver(_ recovery: Recovery) {
        tick()
        if savedRevision == project.revision { discard(recovery) }
    }

    /// Keeps a copy that couldn't be recovered without offering it again, and returns where it is
    /// now: another version of VEdit may still open it.
    func setAside(_ recovery: Recovery) -> URL? {
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)
            .time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let kept = directory.appendingPathComponent("Not recovered \(stamp).veditproj")
        guard (try? FileManager.default.moveItem(at: recovery.copyURL, to: kept)) != nil else { return nil }
        discard(recovery)
        return kept
    }

    /// Removes a copy found at launch.
    func discard(_ recovery: Recovery) {
        remove(recovery.folder)
    }

    /// Removes this session's copy (changes saved or discarded).
    func discard() {
        if lock != nil || savedRevision != nil { remove(folder) }
        lock = nil
        savedRevision = nil
    }

    private func remove(_ folder: URL) {
        // `directory` itself (see `pendingRecoveries`) also holds the other sessions.
        for name in [Self.copyName, Self.infoName] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        if folder != directory { try? FileManager.default.removeItem(at: folder) }
    }
}
