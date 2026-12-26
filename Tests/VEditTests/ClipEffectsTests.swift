import AVFoundation
import Testing
@testable import VEdit

/// Freeze frames and reversed clips on real movies.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct ClipEffectsTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func project(_ urls: URL...) async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: urls)
        return project
    }

    private func frame(_ sequence: JoinedSequence, at seconds: Double) async throws -> [UInt8] {
        try await frame(of: sequence.composition, videoComposition: sequence.videoComposition, at: t(seconds))
    }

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

    /// RGBA pixels scaled to 64×36.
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

    // MARK: Freeze frame

    @Test func freezeFrameSplitsTheClipAndHoldsTheFrame() async throws {
        let project = await project(Fixtures.sample)
        let original = project.clips[0]
        let id = try #require(project.freezeFrame(at: t(3), duration: 2))
        #expect(project.clips.count == 3)
        #expect(project.clips[1].id == id && project.clips[1].isFreezeFrame)
        #expect(abs(project.totalDuration.seconds - 12) < 0.01)
        #expect(abs(project.segments[1].start.seconds - 3) < 0.01)
        #expect(project.selectedClipID == id)

        let sequence = try await SequenceBuilder.build(project.snapshot)
        let early = try await frame(sequence, at: 3.2)
        let late = try await frame(sequence, at: 4.8)
        #expect(difference(early, late) < 1, "the picture holds still")
        let source = try await frame(of: original.asset, at: t(3))
        #expect(difference(early, source) < 6, "showing the frame under the playhead")
        let after = try await frame(sequence, at: 5.5)
        let sourceAfter = try await frame(of: original.asset, at: t(3.5))
        #expect(difference(after, sourceAfter) < 6, "the clip continues after the freeze")
        #expect(sequence.placements[1].audioTrackID == nil, "a freeze frame is silent")
        #expect(project.hasVideoChanges)

        project.undo()
        #expect(project.clips.count == 1)
    }

    @Test func freezeAtTheClipStartGoesBeforeIt() async throws {
        let project = await project(Fixtures.sampleB, Fixtures.sample)
        project.freezeFrame(at: t(4), duration: 1)
        #expect(project.clips.count == 3)
        #expect(project.clips[1].isFreezeFrame)
        #expect(project.clips[1].sourceRange.start == .zero)
        #expect(project.clips[2].url == Fixtures.sample)
    }

    @Test func freezeLengthIsAClipSetting() async throws {
        let project = await project(Fixtures.sample)
        let id = try #require(project.freezeFrame(at: t(3), duration: 2))
        project.updateClip(id, undoName: "Freeze Length") { $0.freezeDuration = 5 }
        #expect(abs(project.totalDuration.seconds - 15) < 0.01)
        project.updateClip(id, undoName: "Freeze Length") { $0.freezeDuration = 1000 }
        #expect(project.clips[1].freezeDuration == Clip.freezeRange.upperBound)
        // Speed and trimming don't apply.
        project.updateClip(id, undoName: "Speed") { $0.speed = 2 }
        #expect(project.clips[1].timelineDuration.seconds == Clip.freezeRange.upperBound)
        #expect(!project.split(at: t(4)))
    }

    @Test func rippleDeleteShortensAFreezeFrame() async throws {
        let project = await project(Fixtures.sample)
        project.freezeFrame(at: t(3), duration: 3)
        project.rippleDelete(CMTimeRange(start: t(4), end: t(5)))
        #expect(project.clips.count == 3)
        #expect(abs((project.clips[1].freezeDuration ?? 0) - 2) < 0.01)
        #expect(abs(project.totalDuration.seconds - 12) < 0.02)
    }

    // MARK: Reverse

    @Test func reversedClipPlaysBackwards() async throws {
        // The moving test pattern (sample-b is still colour bars).
        let project = await project(Fixtures.sample)
        let clip = project.clips[0]
        let id = clip.id
        // Use 0.5…2 s of the 10 s source.
        project.trim(id, to: CMTimeRange(start: t(0.5), end: t(2)))
        await project.setReversed(id, true)
        let reversed = project.clips[0]
        #expect(reversed.isReversed)
        #expect(reversed.sourceRange == CMTimeRange(start: t(8), end: t(9.5)), "the same part of the source, mirrored")
        #expect(abs(project.totalDuration.seconds - 1.5) < 0.01)

        let sequence = try await SequenceBuilder.build(project.snapshot)
        let frameDuration = clip.frameDuration.seconds
        // Timeline 0 shows the used part's last frame; timeline 1 shows source 2 - 1 - one frame.
        for (timeline, source) in [(0.0, 2 - frameDuration), (1.0, 1 - frameDuration)] {
            let shown = try await frame(sequence, at: timeline)
            let expected = try await frame(of: clip.sourceAsset, at: t(source))
            let other = try await frame(of: clip.sourceAsset, at: t(timeline + 0.5))
            #expect(difference(shown, expected) < 6, "timeline \(timeline) shows source \(source)")
            #expect(difference(shown, other) > difference(shown, expected), "and not the forward frame")
        }
        #expect(sequence.placements[0].audioTrackID == nil, "reversed clips are silent")
        #expect(project.hasVideoChanges && project.hasAudioChanges)

        await project.setReversed(id, false)
        #expect(!project.clips[0].isReversed)
        #expect(project.clips[0].sourceRange == CMTimeRange(start: t(0.5), end: t(2)))
        project.undo()
        #expect(project.clips[0].isReversed)
    }

    @Test func reversedCopyHasTheSourceDurationAndSize() async throws {
        let project = await project(Fixtures.samplePortrait)
        let clip = project.clips[0]
        let url = try await ReversedMovie.movie(for: clip.url, asset: clip.sourceAsset)
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        #expect(size == clip.trackSize)
        #expect(transform == clip.preferredTransform, "orientation kept")
        #expect(abs(try await asset.load(.duration).seconds - clip.duration.seconds) < 0.05)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        #expect(ReversedMovie.cachedMovie(for: clip.sourceAsset) == url)
    }

    // MARK: Project file

    @Test func freezeAndReverseAreSaved() async throws {
        let project = await project(Fixtures.sample, Fixtures.sampleB)
        let freeze = try #require(project.freezeFrame(at: t(2), duration: 1.5))
        let reversedID = project.clips[3].id
        project.trim(reversedID, to: CMTimeRange(start: t(1), end: t(3)))
        await project.setReversed(reversedID, true)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("effects.veditproj")
        try project.save(to: url)

        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.errorMessage == nil)
        #expect(reopened.clips.count == 4)
        #expect(reopened.clips.map(\.freezeDuration) == project.clips.map(\.freezeDuration))
        #expect(reopened.clips[1].sourceRange == project.clips.first { $0.id == freeze }?.sourceRange)
        #expect(reopened.clips[3].isReversed)
        #expect(reopened.clips[3].sourceRange == CMTimeRange(start: t(1), end: t(3)))
        #expect(abs(reopened.totalDuration.seconds - project.totalDuration.seconds) < 0.001)
    }
}
