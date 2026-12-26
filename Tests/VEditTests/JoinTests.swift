import AVFoundation
import Testing
@testable import VEdit

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct JoinTests {
    private func clips(_ urls: URL...) async throws -> [Clip] {
        var result: [Clip] = []
        for url in urls { result.append(try await Clip.load(from: url)) }
        return result
    }

    @Test func buildsSameFormatSequence() async throws {
        let sequence = try await SequenceBuilder.build(try await clips(Fixtures.sample, Fixtures.sampleB))
        #expect(abs(sequence.duration.seconds - 14) < 0.1)
        #expect(sequence.renderSize == CGSize(width: 1280, height: 720))
        #expect(sequence.isPassthroughCompatible)
        // Without transitions one track of each kind, so an exported movie has a single video track.
        #expect(sequence.composition.tracks(withMediaType: .video).count == 1)
        #expect(sequence.composition.tracks(withMediaType: .audio).count == 1)

        // A transition needs a second track for the overlap.
        var clips = try await clips(Fixtures.sample, Fixtures.sampleB)
        clips[0].transition = Transition()
        let overlapping = try await SequenceBuilder.build(clips)
        #expect(overlapping.composition.tracks(withMediaType: .video).count == 2)
        #expect(overlapping.composition.tracks(withMediaType: .audio).count == 2)
    }

    @Test func passthroughExportHasOneTrackOfEachKind() async throws {
        let url = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Exporter.export(clips: try await clips(Fixtures.sample, Fixtures.sampleB), preset: .passthrough, to: url)
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        #expect(video.count == 1)
        #expect(abs((try await video.first?.load(.timeRange).duration.seconds ?? 0) - 14) < 0.1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }

    @Test func mixedFormatsNeedReencoding() async throws {
        let sequence = try await SequenceBuilder.build(try await clips(Fixtures.sampleB, Fixtures.sampleSmall))
        #expect(abs(sequence.duration.seconds - 9) < 0.1)
        #expect(sequence.renderSize == CGSize(width: 1280, height: 720))
        #expect(!sequence.isPassthroughCompatible)
    }

    @Test func largestClipDefinesDefaultFormatRegardlessOfOrder() async throws {
        let sequence = try await SequenceBuilder.build(try await clips(Fixtures.sampleSmall, Fixtures.sampleB))
        #expect(sequence.renderSize == CGSize(width: 1280, height: 720))
        #expect(abs(sequence.frameRate - 30) < 0.01)
    }

    @Test func explicitFormatIsUsed() async throws {
        let format = OutputFormat(size: OutputSize(width: 1920, height: 1080), frameRate: 25)
        let sequence = try await SequenceBuilder.build(try await clips(Fixtures.sample, Fixtures.sampleB), format: format)
        #expect(sequence.renderSize == CGSize(width: 1920, height: 1080))
        #expect(sequence.videoComposition.frameDuration == CMTime(value: 1, timescale: 25))
        #expect(!sequence.isPassthroughCompatible, "matching clips can't pass through at a different size")
    }

    @Test func passthroughOnlyWhenFormatMatchesClips() async throws {
        let same = try await clips(Fixtures.sample, Fixtures.sampleB)
        let matching = OutputFormat(size: OutputSize(width: 1280, height: 720), frameRate: 30)
        #expect(SequenceBuilder.isPassthroughCompatible(same, format: matching))
        #expect(!SequenceBuilder.isPassthroughCompatible(same, format: OutputFormat(size: matching.size, frameRate: 60)))
        #expect(!SequenceBuilder.isPassthroughCompatible(
            same, format: OutputFormat(size: OutputSize(width: 1920, height: 1080), frameRate: 30)))
    }

    @Test func smallerClipIsScaledUpToFit() async throws {
        // 640×480 (4:3) into 1280×720: scaled by 1.5 to 960×720 with 160 pt bars left and right.
        let sequence = try await SequenceBuilder.build(try await clips(Fixtures.sampleSmall, Fixtures.sampleB))
        let generator = AVAssetImageGenerator(asset: sequence.composition)
        generator.videoComposition = sequence.videoComposition
        for await result in generator.images(for: [Timecode.time(seconds: 1)]) {
            let image = try result.image
            #expect(image.width == 1280 && image.height == 720)
        }
    }

    @Test func instructionsCoverTimelineWithoutGaps() async throws {
        let sequence = try await SequenceBuilder.build(
            try await clips(Fixtures.sample, Fixtures.sampleSmall, Fixtures.sampleB))
        let ranges = sequence.videoComposition.instructions.map(\.timeRange)
        #expect(ranges.count == 3)
        #expect(ranges.first?.start == .zero)
        for (a, b) in zip(ranges, ranges.dropFirst()) { #expect(a.end == b.start) }
        #expect(ranges.last?.end == sequence.duration)
    }

    @Test func letterboxesSmallerAspectRatio() async throws {
        // 640×480 (4:3) into 1280×720: scaled by 1.5 to 960×720, centered with 160 pt bars.
        let small = try await clips(Fixtures.sampleSmall)[0]
        let transform = FrameRenderer.placement(of: small.naturalSize, in: CGSize(width: 1280, height: 720), mode: .fit)
        let frame = CGRect(origin: .zero, size: small.naturalSize).applying(transform)
        #expect(frame == CGRect(x: 160, y: 0, width: 960, height: 720))
        let filled = CGRect(origin: .zero, size: small.naturalSize)
            .applying(FrameRenderer.placement(of: small.naturalSize, in: CGSize(width: 1280, height: 720), mode: .fill))
        #expect(filled == CGRect(x: 0, y: -120, width: 1280, height: 960), "fill crops top and bottom instead")
    }

    @Test func exportsPassthrough() async throws {
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }

        try await Exporter.export(clips: try await clips(Fixtures.sample, Fixtures.sampleB), preset: .passthrough, to: output)

        let result = try await Clip.load(from: output)
        #expect(abs(result.duration.seconds - 14) < 0.1)
        #expect(result.naturalSize == CGSize(width: 1280, height: 720))
        #expect(result.hasAudio)
    }

    @Test func exportsMixedFormatsReencoded() async throws {
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        var reported: [Double] = []

        try await Exporter.export(
            clips: try await clips(Fixtures.sampleSmall, Fixtures.sampleB), preset: .h264, to: output
        ) { reported.append($0) }

        let result = try await Clip.load(from: output)
        #expect(abs(result.duration.seconds - 9) < 0.1)
        #expect(result.naturalSize == CGSize(width: 1280, height: 720), "small first clip doesn't shrink the output")
        #expect(abs(result.frameRate - 30) < 0.5)
        #expect(reported.last == 1)
    }

    @Test func exportsAtChosenFormat() async throws {
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        let format = OutputFormat(size: OutputSize(width: 854, height: 480), frameRate: 25)

        try await Exporter.export(
            clips: try await clips(Fixtures.sampleB, Fixtures.sampleSmall), format: format, preset: .h264, to: output)

        let result = try await Clip.load(from: output)
        #expect(result.naturalSize == CGSize(width: 854, height: 480))
        #expect(abs(result.frameRate - 25) < 0.5)
        #expect(abs(result.duration.seconds - 9) < 0.1)
    }

    @Test func passthroughRefusedForMixedFormats() async throws {
        let output = Fixtures.temporaryURL("mov")
        await #expect(throws: ExportError.self) {
            try await Exporter.export(
                clips: try await clips(Fixtures.sampleB, Fixtures.sampleSmall), preset: .passthrough, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}
