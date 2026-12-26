import CoreMedia
import Foundation
import Testing
@testable import VEdit

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct EditorProjectTests {
    @Test func loadsSampleMovie() async throws {
        let clip = try await Clip.load(from: Fixtures.sample)
        #expect(abs(clip.duration.seconds - 10) < 0.1)
        #expect(clip.naturalSize == CGSize(width: 1280, height: 720))
        #expect(abs(clip.frameRate - 30) < 0.01)
        #expect(clip.hasAudio)
        #expect(clip.sourceRange.duration == clip.duration)
        #expect(clip.videoCodec == kCMVideoCodecType_H264)
    }

    @Test func openReplacesAndAddAppends() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        #expect(project.clips.map(\.name) == ["sample.mov", "sample-b.mov"])
        #expect(project.selectedClipID == project.clips[0].id)

        await project.add(urls: [Fixtures.sampleSmall])
        #expect(project.clips.map(\.name) == ["sample.mov", "sample-b.mov", "sample-small.mov"])
        #expect(project.selectedClip?.name == "sample-small.mov")

        await project.open(urls: [Fixtures.sampleB])
        #expect(project.clips.map(\.name) == ["sample-b.mov"])
        #expect(project.errorMessage == nil)
    }

    @Test func receiveStartsOrExtendsProject() async {
        let project = EditorProject()
        await project.receive(urls: [Fixtures.sample])
        await project.receive(urls: [Fixtures.sampleB])
        #expect(project.clips.map(\.name) == ["sample.mov", "sample-b.mov"])
    }

    @Test func segmentsAreBackToBack() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB, Fixtures.sampleSmall])
        let starts = project.segments.map { ($0.start.seconds * 10).rounded() / 10 }
        #expect(starts == [0, 10, 14])
        #expect(abs(project.totalDuration.seconds - 19) < 0.1)
        #expect(project.segment(at: Timecode.time(seconds: 12))?.clip.name == "sample-b.mov")
        #expect(project.segment(at: project.totalDuration)?.clip.name == "sample-small.mov")
    }

    @Test func moveAndRemove() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB, Fixtures.sampleSmall])
        let ids = project.clips.map(\.id)

        project.move(ids[0], to: 2)
        #expect(project.clips.map(\.id) == [ids[1], ids[2], ids[0]])
        project.move(ids[0], by: -1)
        #expect(project.clips.map(\.id) == [ids[1], ids[0], ids[2]])
        #expect(!project.canMove(ids[1], by: -1))
        #expect(project.canMove(ids[1], by: 1))
        project.move(ids[2], to: 99)  // clamped
        #expect(project.clips.map(\.id) == [ids[1], ids[0], ids[2]])

        project.selectedClipID = ids[0]
        project.remove(ids[0])
        #expect(project.clips.map(\.id) == [ids[1], ids[2]])
        #expect(project.selectedClipID == ids[2], "selection moves to the clip that took its place")
        project.remove(ids[2])
        project.remove(ids[1])
        #expect(project.isEmpty)
        #expect(project.selectedClipID == nil)
    }

    @Test func partialFailureKeepsGoodFiles() async throws {
        let bad = Fixtures.temporaryURL("txt")
        try Data("not a movie".utf8).write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }

        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, bad])
        #expect(project.clips.count == 1)
        #expect(project.errorMessage?.contains(bad.lastPathComponent) == true)
    }
}

@MainActor
struct ClipLoadingErrorTests {
    @Test(arguments: ["txt", "avi"])
    func rejectsUnsupportedTypes(ext: String) async throws {
        let url = Fixtures.temporaryURL(ext)
        try Data("not a movie".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        await #expect(throws: ClipLoadError.unsupportedFormat(ext)) {
            try await Clip.load(from: url)
        }
        let project = EditorProject()
        await project.open(url: url)
        #expect(project.clips.isEmpty)
        #expect(project.errorMessage != nil)
    }

    @Test func reportsCorruptMP4AndImage() async throws {
        for ext in ["mp4", "png"] {
            let url = Fixtures.temporaryURL(ext)
            try Data("not a movie".utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            await #expect(throws: (any Error).self) { try await Clip.load(from: url) }
        }
    }

    @Test func reportsCorruptMov() async throws {
        let url = Fixtures.temporaryURL("mov")
        try Data("garbage".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let project = EditorProject()
        await project.open(url: url)
        #expect(project.clips.isEmpty)
        #expect(project.errorMessage != nil)
    }

    @Test func commandLineArgumentsSkipFlagPairs() {
        let urls = AppDelegate.fileArguments(["-NSDocumentRevisionsDebugMode", "YES", "/tmp/a.mov", "/tmp/b.mov"])
        #expect(urls.map(\.path) == ["/tmp/a.mov", "/tmp/b.mov"])
    }

    /// A stored Bool for this key made the green button's window menu hang (its view service
    /// reads the app's stored defaults and crashed on it).
    @Test @MainActor func launchDefaultsAreRegisteredNotStored() throws {
        let suite = "vedit.tests.launch-defaults.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: AppDelegate.treatArgumentsAsOpenKey)  // what 0.1.0 stored

        AppDelegate.registerLaunchDefaults(defaults)

        #expect(defaults.persistentDomain(forName: suite)?[AppDelegate.treatArgumentsAsOpenKey] == nil)
        #expect(defaults.object(forKey: AppDelegate.treatArgumentsAsOpenKey) as? String == "NO")
        #expect(defaults.bool(forKey: AppDelegate.treatArgumentsAsOpenKey) == false)
    }
}
