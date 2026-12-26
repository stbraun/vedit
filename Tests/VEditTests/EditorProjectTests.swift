import Foundation
import Testing
@testable import VEdit

/// Requires `scripts/make-sample.sh` to have generated Samples/sample.mov.
private let sampleURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Samples/sample.mov")

@MainActor
struct EditorProjectTests {
    @Test(.enabled(if: FileManager.default.fileExists(atPath: sampleURL.path), "run scripts/make-sample.sh"))
    func loadsSampleMovie() async throws {
        let clip = try await Clip.load(from: sampleURL)
        #expect(abs(clip.duration.seconds - 10) < 0.1)
        #expect(clip.naturalSize == CGSize(width: 1280, height: 720))
        #expect(abs(clip.frameRate - 30) < 0.01)
        #expect(clip.hasAudio)
        #expect(clip.sourceRange.duration == clip.duration)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: sampleURL.path), "run scripts/make-sample.sh"))
    func openReplacesCurrentClip() async {
        let project = EditorProject()
        await project.open(url: sampleURL)
        let first = project.selectedClip?.id
        #expect(project.clips.count == 1)
        #expect(project.errorMessage == nil)

        await project.open(url: sampleURL)
        #expect(project.clips.count == 1)
        #expect(project.selectedClip?.id != first)
    }

    @Test(arguments: ["mp4", "txt"])
    func rejectsNonMov(ext: String) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vedit-test-\(UUID()).\(ext)")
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

    @Test func reportsCorruptMov() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vedit-test-\(UUID()).mov")
        try Data("garbage".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let project = EditorProject()
        await project.open(url: url)
        #expect(project.clips.isEmpty)
        #expect(project.errorMessage != nil)
    }
}
