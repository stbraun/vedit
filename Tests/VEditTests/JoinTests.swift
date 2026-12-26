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
        #expect(sequence.composition.tracks(withMediaType: .video).count == 1)
        #expect(sequence.composition.tracks(withMediaType: .audio).count == 1)
    }

    @Test func mixedFormatsNeedReencoding() async throws {
        let sequence = try await SequenceBuilder.build(try await clips(Fixtures.sampleB, Fixtures.sampleSmall))
        #expect(abs(sequence.duration.seconds - 9) < 0.1)
        #expect(sequence.renderSize == CGSize(width: 1280, height: 720))
        #expect(!sequence.isPassthroughCompatible)
    }

    @Test func largestClipDefinesOutputSizeRegardlessOfOrder() async throws {
        let sequence = try await SequenceBuilder.build(try await clips(Fixtures.sampleSmall, Fixtures.sampleB))
        #expect(sequence.renderSize == CGSize(width: 1280, height: 720))
        #expect(abs(sequence.frameRate - 25) < 0.01, "frame rate still comes from the first clip")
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
        let transform = SequenceBuilder.fitTransform(for: small, into: CGSize(width: 1280, height: 720))
        let frame = CGRect(origin: .zero, size: small.trackSize).applying(transform)
        #expect(frame == CGRect(x: 160, y: 0, width: 960, height: 720))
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
        #expect(abs(result.frameRate - 25) < 0.5)
        #expect(reported.last == 1)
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
