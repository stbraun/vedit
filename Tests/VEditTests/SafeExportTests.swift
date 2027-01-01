import AVFoundation
import Foundation
import Testing
@testable import VEdit

/// An export touches an existing file only when it succeeds.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct SafeExportTests {
    private let old = Data("the file that was there before".utf8)

    /// A folder with `name` in it, holding `old`.
    private func existingFile(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try old.write(to: url)
        return url
    }

    /// The file is as before, and nothing else is in its folder.
    private func expectUntouched(_ url: URL, _ comment: Comment) throws {
        #expect(try Data(contentsOf: url) == old, comment)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
                == [url.lastPathComponent], comment)
    }

    private func project(_ urls: URL...) async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: urls)
        return project
    }

    /// Waits up to 30 s for `condition`.
    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func refusedExportKeepsTheExistingFile() async throws {
        let project = await project(Fixtures.sampleB, Fixtures.sampleSmall)
        let url = try existingFile("out.mov")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let exporter = Exporter()
        exporter.start(project.snapshot, analyses: project.analyses, format: project.outputFormat, preset: .passthrough, to: url)
        try await wait { !exporter.isExporting }
        guard case .failed = exporter.state else {
            Issue.record("expected a failure, got \(exporter.state)")
            return
        }
        try expectUntouched(url, "refused")
    }

    @Test func stoppedExportKeepsTheExistingFile() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleSmall, Fixtures.sample)
        let url = try existingFile("out.mov")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let exporter = Exporter()
        let format = OutputFormat(size: OutputSize(width: 3840, height: 2160), frameRate: 60)
        exporter.start(project.snapshot, analyses: project.analyses, format: format, preset: .hevc, to: url)
        // Stop while the movie is being written.
        try await wait {
            if case .exporting(let progress) = exporter.state { progress > 0 } else { true }
        }
        exporter.cancel()
        try await wait { !exporter.isExporting }
        #expect(exporter.state == .cancelled)
        try expectUntouched(url, "stopped")
    }

    @Test func stoppedGIFKeepsTheExistingFile() async throws {
        let project = await project(Fixtures.sample)
        let url = try existingFile("out.gif")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let exporter = GIFExporter()
        let options = GIFOptions(range: CMTimeRange(start: .zero, duration: project.totalDuration), width: 800, frameRate: 25)
        exporter.start(project.snapshot, format: project.outputFormat, options: options, to: url)
        try await wait {
            if case .exporting(let progress) = exporter.state { progress > 0 } else { true }
        }
        exporter.cancel()
        await exporter.waitUntilFinished()
        #expect(exporter.state == .cancelled)
        try expectUntouched(url, "stopped")
    }

    @Test func finishedExportReplacesTheExistingFile() async throws {
        let project = await project(Fixtures.sampleB)
        let url = try existingFile("out.mov")
        let directory = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        // With chapters, the file is rewritten once more before it takes its place.
        let extras = MovieExtras(chapters: [Chapter(title: "Start", time: 0)])
        try await Exporter.export(project.snapshot, preset: .passthrough, extras: extras, to: url)
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(duration - 4) < 0.1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["out.mov"])
    }

    @Test func neverOverwritesTheProjectsMedia() async throws {
        let source = try existingFile("Clip.mov")
        let directory = source.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.removeItem(at: source)
        try FileManager.default.copyItem(at: Fixtures.sampleB, to: source)
        let link = directory.appendingPathComponent("link.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let project = await project(source)

        for target in [source, link] {
            await #expect(throws: PendingFileError.self) {
                try await Exporter.export(project.snapshot, preset: .passthrough, to: target)
            }
        }
        #expect(FileManager.default.contentsEqual(atPath: source.path, andPath: Fixtures.sampleB.path))
    }
}
