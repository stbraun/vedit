import Foundation
import Testing
@testable import VEdit

@MainActor
struct RecentProjectsTests {
    private func defaults() -> UserDefaults {
        let name = "VEditTests.recents.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func newestFirstWithoutDuplicates() {
        let defaults = defaults()
        let recents = RecentProjects(defaults: defaults, reportsToSystem: false)
        let a = URL(fileURLWithPath: "/tmp/a.veditproj"), b = URL(fileURLWithPath: "/tmp/b.veditproj")
        recents.note(a)
        recents.note(b)
        recents.note(a)
        #expect(recents.urls == [a, b])
        // Stored: a new instance reads the same list.
        #expect(RecentProjects(defaults: defaults, reportsToSystem: false).urls == [a, b])
        recents.clear()
        #expect(recents.urls.isEmpty)
        #expect(RecentProjects(defaults: defaults, reportsToSystem: false).urls.isEmpty)
    }

    @Test func keepsTheLimitAndListsOnlyExistingFiles() throws {
        let recents = RecentProjects(defaults: defaults(), reportsToSystem: false)
        for index in 0..<(RecentProjects.limit + 3) {
            recents.note(URL(fileURLWithPath: "/tmp/missing-\(index).veditproj"))
        }
        #expect(recents.urls.count == RecentProjects.limit)
        #expect(recents.urls.first?.lastPathComponent == "missing-\(RecentProjects.limit + 2).veditproj")
        #expect(recents.existing.isEmpty)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("recent-\(UUID().uuidString).veditproj")
        try Data("{}".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        recents.note(file)
        #expect(recents.existing == [file.standardizedFileURL])
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct AutosaverTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("VEditAutosave-\(UUID().uuidString)", isDirectory: true)
    }

    private func changedProject() async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        _ = project.freezeFrame(at: Timecode.time(seconds: 3))
        return project
    }

    /// Autosaves `project` in a session that then ends without cleaning up, as in a crash: the
    /// lock goes, the copy stays.
    private func crash(_ project: EditorProject, in directory: URL) {
        Autosaver(project: project, directory: directory).tick()
    }

    @Test func writesWhileUnsavedAndRecovers() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = EditorProject()
        let autosaver = Autosaver(project: next, directory: directory)
        crash(EditorProject(), in: directory)
        #expect(autosaver.pendingRecoveries().isEmpty, "nothing to save in an empty project")

        let project = await changedProject()
        #expect(project.hasUnsavedChanges)
        crash(project, in: directory)
        let recovery = try #require(autosaver.pendingRecoveries().first)
        #expect(recovery.originalURL == nil)

        #expect(await next.recoverProject(from: recovery.copyURL, originalURL: recovery.originalURL))
        #expect(next.clips.count == project.clips.count)
        #expect(next.clips.contains { $0.isFreezeFrame })
        #expect(next.hasUnsavedChanges, "a recovered project still needs saving")
        #expect(next.projectURL == nil)

        // The old copy goes once this session has its own.
        autosaver.takeOver(recovery)
        #expect(!FileManager.default.fileExists(atPath: recovery.copyURL.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
        autosaver.discard()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    /// Two copies of VEdit running at once.
    @Test func sessionsLeaveEachOtherAlone() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = await changedProject(), second = await changedProject()
        var running: Autosaver? = Autosaver(project: first, directory: directory)
        running?.tick()

        let other = Autosaver(project: second, directory: directory)
        #expect(other.pendingRecoveries().isEmpty, "the first session hasn't crashed")
        other.tick()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
        other.discard()

        // The first one's copy survived, and is offered once that session is gone.
        running = nil
        var offered = other.pendingRecoveries()
        #expect(offered.count == 1)
        // While one VEdit offers it, a third one doesn't.
        let third = Autosaver(project: EditorProject(), directory: directory)
        #expect(third.pendingRecoveries().isEmpty)
        offered = []
        #expect(third.pendingRecoveries().count == 1)
    }

    @Test func severalCrashesAreOfferedNewestFirst() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = await changedProject()
        crash(project, in: directory)
        try await Task.sleep(for: .milliseconds(20))
        crash(project, in: directory)
        let autosaver = Autosaver(project: EditorProject(), directory: directory)
        let recoveries = autosaver.pendingRecoveries()
        try #require(recoveries.count == 2)
        #expect(recoveries[0].date > recoveries[1].date)
        autosaver.discard(recoveries[0])
        #expect(FileManager.default.fileExists(atPath: recoveries[1].copyURL.path))
    }

    /// The single copy written by VEdit 0.6.0 and older, here one that can't be read.
    @Test func aCopyThatCannotBeRecoveredIsKept() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let project = EditorProject()
        let autosaver = Autosaver(project: project, directory: directory)
        let data = Data(#"{"format": "VEdit project", "version": 99}"#.utf8)
        try data.write(to: directory.appendingPathComponent("Autosave.veditproj"))
        // Discarding it must not touch the other sessions in the same folder.
        crash(await changedProject(), in: directory)

        let recovery = try #require(autosaver.pendingRecoveries().first { $0.copyURL.lastPathComponent == "Autosave.veditproj"
            && $0.copyURL.deletingLastPathComponent().path == directory.path })
        #expect(await project.recoverProject(from: recovery.copyURL, originalURL: nil) == false)
        let kept = try #require(autosaver.setAside(recovery))
        autosaver.tick()
        #expect(try Data(contentsOf: kept) == data)
        #expect(autosaver.pendingRecoveries().count == 1, "only the other session's copy is offered")
    }

    @Test func keepsTheProjectFileAndCleansUpAfterSaving() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectURL = directory.appendingPathComponent("Edit.veditproj")
        let autosaves = directory.appendingPathComponent("Autosave")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        try project.save(to: projectURL)
        _ = project.freezeFrame(at: Timecode.time(seconds: 2))
        crash(project, in: autosaves)
        let restored = EditorProject()
        let autosaver = Autosaver(project: restored, directory: autosaves)
        let recovery = try #require(autosaver.pendingRecoveries().first)
        #expect(recovery.originalURL?.standardizedFileURL == projectURL.standardizedFileURL)

        await restored.recoverProject(from: recovery.copyURL, originalURL: recovery.originalURL)
        #expect(restored.projectURL?.standardizedFileURL == projectURL.standardizedFileURL)
        #expect(restored.clips.count == project.clips.count)
        #expect(restored.hasUnsavedChanges)

        autosaver.takeOver(recovery)
        try restored.save(to: projectURL)
        autosaver.tick()
        #expect(try FileManager.default.contentsOfDirectory(atPath: autosaves.path).isEmpty, "saving removes the copy")
    }
}
