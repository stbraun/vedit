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

    @Test func writesWhileUnsavedAndRecovers() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = EditorProject()
        let autosaver = Autosaver(project: project, directory: directory)

        autosaver.tick()
        #expect(autosaver.pendingRecovery() == nil, "nothing to save in an empty project")

        await project.open(urls: [Fixtures.sample])
        _ = project.freezeFrame(at: Timecode.time(seconds: 3))
        #expect(project.hasUnsavedChanges)
        autosaver.tick()
        let recovery = try #require(autosaver.pendingRecovery())
        #expect(recovery.originalURL == nil)

        let restored = EditorProject()
        await restored.recoverProject(from: recovery.copyURL, originalURL: recovery.originalURL)
        #expect(restored.clips.count == project.clips.count)
        #expect(restored.clips.contains { $0.isFreezeFrame })
        #expect(restored.hasUnsavedChanges, "a recovered project still needs saving")
        #expect(restored.projectURL == nil)

        autosaver.discard()
        #expect(autosaver.pendingRecovery() == nil)
    }

    @Test func aCopyThatCannotBeRecoveredIsKept() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let project = EditorProject()
        let autosaver = Autosaver(project: project, directory: directory)
        let data = Data(#"{"format": "VEdit project", "version": 99}"#.utf8)
        try data.write(to: autosaver.copyURL)

        let recovery = try #require(autosaver.pendingRecovery())
        #expect(await project.recoverProject(from: recovery.copyURL, originalURL: nil) == false)
        let kept = try #require(autosaver.setAside())
        autosaver.tick()
        #expect(autosaver.pendingRecovery() == nil, "it isn't offered again")
        #expect(try Data(contentsOf: kept) == data)
    }

    @Test func keepsTheProjectFileAndCleansUpAfterSaving() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectURL = directory.appendingPathComponent("Edit.veditproj")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let project = EditorProject()
        let autosaver = Autosaver(project: project, directory: directory.appendingPathComponent("Autosave"))
        await project.open(urls: [Fixtures.sample])
        try project.save(to: projectURL)
        _ = project.freezeFrame(at: Timecode.time(seconds: 2))
        autosaver.tick()
        let recovery = try #require(autosaver.pendingRecovery())
        #expect(recovery.originalURL?.standardizedFileURL == projectURL.standardizedFileURL)

        let restored = EditorProject()
        await restored.recoverProject(from: recovery.copyURL, originalURL: recovery.originalURL)
        #expect(restored.projectURL?.standardizedFileURL == projectURL.standardizedFileURL)
        #expect(restored.clips.count == project.clips.count)
        #expect(restored.hasUnsavedChanges)

        try project.save(to: projectURL)
        autosaver.tick()
        #expect(autosaver.pendingRecovery() == nil, "saving removes the copy")
    }
}
