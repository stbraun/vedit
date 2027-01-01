import AVFoundation
import Testing
@testable import VEdit

/// Saving and opening projects.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct ProjectFileTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vedit-project-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A project using every kind of setting.
    private func richProject() async throws -> EditorProject {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB, Fixtures.photo])
        let (a, b, photo) = (project.clips[0].id, project.clips[1].id, project.clips[2].id)
        project.trim(a, to: CMTimeRange(start: CMTime(value: 1001, timescale: 1000), end: t(8)))
        project.updateClip(a, undoName: nil) {
            $0.speed = 1.5
            $0.transition = Transition(kind: .dipToBlack, duration: 0.8)
            $0.audio = AudioSettings(gainDB: -3, isMuted: false, fadeIn: 0.5, fadeOut: 1)
            $0.video.color.exposure = 0.4
            $0.video.look = .sepia
            $0.video.lookIntensity = 0.6
            $0.video.crop = CropInsets(left: 0.1, right: 0, top: 0.05, bottom: 0)
            $0.video.rotation = .clockwise90
            $0.video.fit = .fill
            $0.video.lut = try? ColorCube.parse("LUT_3D_SIZE 2\n" + String(repeating: "0 0.5 1\n", count: 8), name: "flat")
        }
        project.updateVideo(of: b, undoName: nil) { $0.flipHorizontal = true }
        project.trim(photo, to: CMTimeRange(start: .zero, end: t(7)))
        await project.setMusic(url: Fixtures.music)
        project.updateMusic(undoName: nil) {
            $0.loops = true
            $0.audio.gainDB = -9
        }
        project.setNormalization(Normalization(isEnabled: true, targetLUFS: -23))
        let title = try #require(project.addTitle(at: 2, text: "Saved title"))
        project.updateTitle(title, undoName: nil) {
            $0.position = .lowerThird
            $0.red = 0.2
        }
        await project.addOverlay(url: Fixtures.logo, at: 1)
        await project.addOverlay(url: Fixtures.sampleSmall, at: 4)
        let pip = try #require(project.overlays.last?.id)
        project.updateOverlay(pip, undoName: nil) {
            $0.layout.opacity = 0.7
            $0.clip.audio.isMuted = false
            $0.clip.sourceRange = CMTimeRange(start: self.t(1), duration: self.t(2))
        }
        project.outputSize = OutputSize(width: 1920, height: 1080)
        project.outputFrameRate = 25
        return project
    }

    // MARK: Round trip

    @Test func everythingSurvivesSavingAndOpening() async throws {
        let original = try await richProject()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Test.veditproj")
        try original.save(to: url)
        #expect(original.projectURL == url && !original.hasUnsavedChanges)
        #expect(original.displayName == "Test")

        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.errorMessage == nil, "\(reopened.errorMessage ?? "")")
        #expect(reopened.projectURL == url && !reopened.hasUnsavedChanges && !reopened.canUndo)

        #expect(reopened.clips.map(\.url) == original.clips.map(\.url))
        for (a, b) in zip(original.clips, reopened.clips) {
            #expect(a.sourceRange == b.sourceRange, "\(a.name)")
            #expect(a.audio == b.audio && a.speed == b.speed && a.transition == b.transition)
            #expect(a.video.lut?.data == b.video.lut?.data && a.video.lut?.name == b.video.lut?.name)
            var (av, bv) = (a.video, b.video)
            (av.lut, bv.lut) = (nil, nil)
            #expect(av == bv, "\(a.name)")
            #expect(a.isStill == b.isStill)
        }
        #expect(reopened.music?.url == Fixtures.music && reopened.music?.loops == true && reopened.music?.audio.gainDB == -9)
        #expect(reopened.normalization == original.normalization)
        #expect(reopened.titles == original.titles)
        #expect(reopened.overlays.map(\.id) == original.overlays.map(\.id))
        for (a, b) in zip(original.overlays, reopened.overlays) {
            #expect(a.start == b.start && a.layout == b.layout && a.clip.sourceRange == b.clip.sourceRange)
            #expect(a.clip.audio == b.clip.audio && a.clip.url == b.clip.url)
        }
        #expect(reopened.outputSize == OutputSize(width: 1920, height: 1080) && reopened.outputFrameRate == 25)
        #expect(reopened.totalDuration == original.totalDuration)
        #expect(reopened.sequenceKey.ranges == original.sequenceKey.ranges)
    }

    @Test func fileIsReadableJSONWithRelativePaths() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let url = Fixtures.samplesDirectory.appendingPathComponent("vedit-test-\(UUID()).veditproj")
        defer { try? FileManager.default.removeItem(at: url) }
        try project.save(to: url)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(json["format"] as? String == "VEdit project" && json["version"] as? Int == 1)
        let clip = try #require((json["clips"] as? [[String: Any]])?.first)
        let media = try #require(clip["media"] as? [String: Any])
        #expect(media["relativePath"] as? String == "sample.mov")
        #expect(media["path"] as? String == Fixtures.sample.path)
    }

    // MARK: Moved and missing media

    @Test func projectMovedTogetherWithItsMediaStillOpens() async throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        let folder = parent.appendingPathComponent("Original", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("media"), withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("media/clip.mov")
        try FileManager.default.copyItem(at: Fixtures.sampleB, to: copy)

        let project = EditorProject()
        await project.open(urls: [copy])
        try project.save(to: folder.appendingPathComponent("Moved.veditproj"))

        let moved = parent.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        let reopened = EditorProject()
        await reopened.openProject(at: moved.appendingPathComponent("Moved.veditproj"))
        #expect(reopened.errorMessage == nil)
        #expect(reopened.clips.first?.url.standardizedFileURL == moved.appendingPathComponent("media/clip.mov").standardizedFileURL)
    }

    @Test func mediaNextToTheProjectIsFound() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = ProjectFile(
            clips: [.init(try await Clip.load(from: Fixtures.sampleB), projectDirectory: nil)],
            normalization: Normalization(), titles: [], overlays: [])
        var edited = file
        edited.clips[0].media.path = "/nowhere/sample-b.mov"
        edited.clips[0].media.relativePath = nil
        try JSONEncoder().encode(edited).write(to: directory.appendingPathComponent("p.veditproj"))
        try FileManager.default.copyItem(at: Fixtures.sampleB, to: directory.appendingPathComponent("sample-b.mov"))

        let project = EditorProject()
        await project.openProject(at: directory.appendingPathComponent("p.veditproj"))
        #expect(project.clips.count == 1 && project.errorMessage == nil)
    }

    @Test func missingMediaIsLeftOutAndReported() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let doomed = directory.appendingPathComponent("doomed.mov")
        try FileManager.default.copyItem(at: Fixtures.sampleB, to: doomed)
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, doomed])
        _ = project.addTitle(at: 12)
        let url = directory.appendingPathComponent("m.veditproj")
        try project.save(to: url)
        try FileManager.default.removeItem(at: doomed)

        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.clips.map(\.url) == [Fixtures.sample])
        #expect(reopened.errorMessage?.contains("doomed.mov") == true)
        #expect(reopened.hasUnsavedChanges, "the project differs from its file")
        #expect(reopened.titles.allSatisfy { $0.end <= 10.0001 }, "titles kept inside the shorter video")
    }

    @Test func badFilesAreRejected() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let garbage = directory.appendingPathComponent("garbage.veditproj")
        try Data("{ nope".utf8).write(to: garbage)
        let newer = directory.appendingPathComponent("newer.veditproj")
        try Data(#"{"format": "VEdit project", "version": 99, "clips": []}"#.utf8).write(to: newer)

        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        await project.openProject(at: garbage)
        #expect(project.errorMessage?.contains("not a VEdit project") == true)
        #expect(project.clips.count == 1, "the open project stays")
        await project.openProject(at: newer)
        #expect(project.errorMessage?.contains("newer version") == true)
    }

    /// A newer file may look complete to this version; saving it would drop what it doesn't know.
    @Test func newerFormatIsRefusedEvenIfItCouldBeRead() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("newer.veditproj")
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        try project.save(to: url)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["version"] = ProjectFile.currentVersion + 1
        json["somethingNew"] = ["a": 1]
        let data = try JSONSerialization.data(withJSONObject: json)
        try data.write(to: url)

        let other = EditorProject()
        await other.open(urls: [Fixtures.sample])
        await other.openProject(at: url)
        #expect(other.errorMessage?.contains("newer version") == true)
        #expect(other.clips.count == 1 && other.projectURL == nil, "the open project stays")
        #expect(try Data(contentsOf: url) == data)
    }

    // MARK: Unsaved changes

    @Test func unsavedChangesFollowEditsUndoAndSaving() async throws {
        let project = EditorProject()
        #expect(!project.hasUnsavedChanges)
        await project.open(urls: [Fixtures.sample])
        #expect(project.hasUnsavedChanges)

        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try project.save(to: directory.appendingPathComponent("u.veditproj"))
        #expect(!project.hasUnsavedChanges)

        project.split(at: t(5))
        #expect(project.hasUnsavedChanges)
        project.undo()
        #expect(!project.hasUnsavedChanges, "back at the saved state")
        project.redo()
        #expect(project.hasUnsavedChanges)

        // Undo past the save, then edit: the saved state is gone for good.
        project.undo()
        project.undo()
        project.addTitle(at: 1)
        project.undo()
        #expect(project.hasUnsavedChanges)

        project.markChangesHandled()
        #expect(!project.hasUnsavedChanges)
        project.outputFrameRate = 25
        #expect(project.hasUnsavedChanges, "format choices count too")
    }

    @Test func openingMediaStartsAnUntitledProject() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try project.save(to: directory.appendingPathComponent("x.veditproj"))
        await project.open(urls: [Fixtures.sampleB])
        #expect(project.projectURL == nil && project.displayName == "Untitled")

        project.requestImport(.replace)
        await project.importPicked(urls: [directory.appendingPathComponent("x.veditproj")])
        #expect(project.clips.map(\.url) == [Fixtures.sample], "Open… opens project files too")
    }

    @Test func newProjectClearsEverything() async throws {
        let project = try await richProject()
        project.newProject()
        #expect(project.isEmpty && project.titles.isEmpty && project.overlays.isEmpty && project.music == nil)
        #expect(!project.canUndo && !project.hasUnsavedChanges && project.projectURL == nil)
        #expect(project.outputSize == nil && !project.normalization.isEnabled)
    }
}
