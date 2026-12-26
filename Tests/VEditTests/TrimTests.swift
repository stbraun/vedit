import AVFoundation
import Testing
@testable import VEdit

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct TrimTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func clip(_ url: URL = Fixtures.sample) async throws -> Clip {
        try await Clip.load(from: url)
    }

    // MARK: Range maths

    @Test func newStartSnapsToFrameAndKeepsEnd() async throws {
        let clip = try await clip()  // 30 fps, 10 s
        let range = clip.range(clip.fullRange, withStart: t(2.01))
        #expect(range.start == t(2))
        #expect(range.end == clip.duration)
    }

    @Test func trimsAreClampedToSourceAndOneFrame() async throws {
        let clip = try await clip()
        #expect(clip.range(clip.fullRange, withStart: t(-3)).start == .zero)
        #expect(clip.range(clip.fullRange, withEnd: t(99)).end == clip.duration)

        let narrow = CMTimeRange(start: t(4), end: t(6))
        let startPastEnd = clip.range(narrow, withStart: t(8))
        #expect(startPastEnd.end == t(6))
        #expect(Timecode.string(for: startPastEnd.duration, fps: 30) == "00:00:00:01", "at least one frame stays")
        let endBeforeStart = clip.range(narrow, withEnd: t(1))
        #expect(endBeforeStart.start == t(4))
        #expect(Timecode.string(for: endBeforeStart.duration, fps: 30) == "00:00:00:01")
    }

    // MARK: Project

    @Test func trimShortensTimelineAndShiftsFollowingClips() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        let first = project.clips[0]

        project.trim(first.id, to: CMTimeRange(start: t(2), end: t(8)), showing: .start)
        #expect(abs(project.totalDuration.seconds - 10) < 0.01, "6 s + 4 s")
        #expect(abs(project.segments[1].start.seconds - 6) < 0.01)
        #expect(project.clips[0].isTrimmed)
        #expect(project.pendingPlayhead == .zero, "playhead goes to the new first frame")
    }

    @Test func trimAtPlayheadKeepsTheVisibleFrame() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])

        // Playhead 12 s on the timeline = 2 s into sample-b.mov.
        project.trimStart(at: t(12))
        #expect(project.clips[1].sourceRange.start == t(2))
        #expect(project.selectedClip?.name == "sample-b.mov")
        #expect(project.pendingPlayhead == t(10))

        // Playhead 3 s = 3 s into sample.mov; that frame stays as the last one.
        project.trimEnd(at: t(3))
        let range = project.clips[0].sourceRange
        #expect(Timecode.string(for: range.end, fps: 30) == "00:00:03:01")
        #expect(Timecode.string(for: project.pendingPlayhead ?? .invalid, fps: 30) == "00:00:03:00")
        #expect(abs(project.totalDuration.seconds - (3 + 1.0 / 30 + 2)) < 0.01)
    }

    @Test func resetTrimRestoresFullClip() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let id = project.clips[0].id
        project.trim(id, to: CMTimeRange(start: t(1), end: t(5)))
        project.resetTrim(id)
        #expect(!project.clips[0].isTrimmed)
        #expect(abs(project.totalDuration.seconds - 10) < 0.01)
    }

    @Test func undoAndRedoEdits() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        let ids = project.clips.map(\.id)
        #expect(project.undoActionName == "Open")

        project.trim(ids[0], to: CMTimeRange(start: t(1), end: t(5)))
        project.move(ids[1], to: 0)
        project.remove(ids[0])
        #expect(project.clips.map(\.id) == [ids[1]])
        #expect(project.undoActionName == "Remove Clip")

        project.undo()
        #expect(project.clips.map(\.id) == [ids[1], ids[0]])
        project.undo()
        #expect(project.clips.map(\.id) == ids)
        #expect(project.clips[0].sourceRange == CMTimeRange(start: t(1), end: t(5)))
        project.undo()
        #expect(!project.clips[0].isTrimmed)
        #expect(project.redoActionName == "Trim")

        project.redo()
        #expect(project.clips[0].isTrimmed)
        project.resetTrim(ids[0])
        #expect(!project.canRedo, "a new edit clears redo")
    }

    @Test func noOpEditsAreNotUndoable() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let id = project.clips[0].id
        project.resetTrim(id)
        project.move(id, by: 1)
        #expect(project.undoActionName == "Open")
    }

    // MARK: Rendering and export

    @Test func joinedSequenceStartsAtTrimmedFrame() async throws {
        var trimmed = try await clip()
        trimmed.sourceRange = CMTimeRange(start: t(3), end: t(5))
        let sequence = try await SequenceBuilder.build([trimmed, try await clip(Fixtures.sampleB)])
        #expect(abs(sequence.duration.seconds - 6) < 0.01)

        let joined = try await frame(of: sequence.composition, videoComposition: sequence.videoComposition, at: t(0))
        let source = try await frame(of: trimmed.asset, at: t(3))
        let untrimmed = try await frame(of: trimmed.asset, at: t(0))
        #expect(difference(joined, source) < difference(joined, untrimmed) / 4,
                "the joined video's first frame is the source frame at 3 s, not at 0 s")
    }

    @Test func exportsTrimmedClips() async throws {
        var first = try await clip()
        first.sourceRange = CMTimeRange(start: t(2), end: t(7))
        var second = try await clip(Fixtures.sampleB)
        second.sourceRange = CMTimeRange(start: t(1), end: t(3))

        for preset in [ExportPreset.passthrough, .h264] {
            let output = Fixtures.temporaryURL("mov")
            defer { try? FileManager.default.removeItem(at: output) }
            try await Exporter.export(clips: [first, second], preset: preset, to: output)
            let result = try await Clip.load(from: output)
            #expect(abs(result.duration.seconds - 7) < 0.1, "\(preset): 5 s + 2 s")

            let exported = try await frame(of: result.asset, at: t(0.5))
            let expected = try await frame(of: first.asset, at: t(2.5))
            let wrong = try await frame(of: first.asset, at: t(0.5))
            #expect(difference(exported, expected) < difference(exported, wrong) / 4, "\(preset)")
        }
    }

    // MARK: Frame comparison helpers

    private func frame(of asset: AVAsset, videoComposition: AVVideoComposition? = nil, at time: CMTime) async throws -> [UInt8] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.videoComposition = videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for await result in generator.images(for: [time]) {
            return pixels(try result.image)
        }
        throw CancellationError()
    }

    /// RGBA pixels of `image` scaled to 64×36.
    private func pixels(_ image: CGImage) -> [UInt8] {
        let width = 64, height = 36
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return data
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }
}
