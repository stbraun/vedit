import AVFoundation
import Testing
@testable import VEdit

/// MPEG-4 import, still images, and export to other containers and ProRes.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct FileFormatTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    // MARK: Import

    @Test func loadsMP4() async throws {
        let clip = try await Clip.load(from: Fixtures.sampleMP4)
        #expect(abs(clip.duration.seconds - 3) < 0.15, "stream copy ends on a packet boundary")
        #expect(clip.naturalSize == CGSize(width: 1280, height: 720))
        #expect(clip.hasAudio && !clip.isStill)
        let mov = try await Clip.load(from: Fixtures.sampleB)
        #expect(SequenceBuilder.isPassthroughCompatible([mov, clip], format: OutputFormat.automatic(for: [mov, clip])),
                "same codec and format: joined without re-encoding")
    }

    @Test func loadsPhotoAsStill() async throws {
        let clip = try await Clip.load(from: Fixtures.photo)
        #expect(clip.isStill && !clip.hasAudio)
        #expect(clip.name == "photo.jpg")
        #expect(clip.naturalSize == CGSize(width: 1600, height: 1200))
        #expect(clip.duration == StillImage.movieDuration)
        #expect(clip.sourceRange == CMTimeRange(start: .zero, duration: StillImage.defaultDuration))
        #expect(!clip.isTrimmed)
        #expect(clip.frameRate == 30)

        // The movie is cached: loading again reuses it.
        let again = try await Clip.load(from: Fixtures.photo)
        #expect(again.asset.url == clip.asset.url)
        #expect(clip.asset.url.path.hasPrefix(StillImage.cacheDirectory.path))
    }

    @Test func stillShowsTheImageForItsWholeLength() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.photo])
        let id = project.clips[0].id
        project.trim(id, to: CMTimeRange(start: .zero, end: t(20)))
        #expect(abs(project.totalDuration.seconds - 20) < 0.05, "an image can be made longer than 5 s")

        let sequence = try await SequenceBuilder.build(project.snapshot)
        #expect(sequence.renderSize == CGSize(width: 1920, height: 1080), "images alone default to 1080p")
        let early = try await frame(sequence, at: 0.5)
        let late = try await frame(sequence, at: 19.5)
        #expect(difference(early, late) < 1)

        // 4:3 in 16:9: pillarboxed, picture 48 of 64 columns wide.
        let image = try StillImage.loadImage(Fixtures.photo)
        let expected = pixels { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
            context.draw(image, in: CGRect(x: 8, y: 0, width: 48, height: 36))
        }
        #expect(difference(early, expected) < 8, "\(difference(early, expected))")
    }

    @Test func automaticFormatIgnoresImagesWhenThereIsVideo() async throws {
        let photo = try await Clip.load(from: Fixtures.photo)
        let small = try await Clip.load(from: Fixtures.sampleSmall)
        let format = OutputFormat.automatic(for: [photo, small])
        #expect(format.size == OutputSize(width: 640, height: 480))
        #expect(format.frameRate == 25)
    }

    @Test func pngTransparencyIsKept() async throws {
        let clip = try await Clip.load(from: Fixtures.logo)
        #expect(clip.naturalSize == CGSize(width: 400, height: 200))
        let generator = AVAssetImageGenerator(asset: clip.asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await image(generator, at: t(1))
        let rgba = pixels { $0.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36)) }
        #expect(rgba[3] < 5, "corner transparent")
        let center = (18 * 64 + 32) * 4
        #expect(rgba[center + 3] > 250, "box opaque")
        #expect(rgba[center] > 200 && rgba[center + 1] > 200 && rgba[center + 2] < 60, "yellow")
    }

    // MARK: Export

    @Test func exportsMP4() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleMP4])
        for preset in [ExportPreset.passthrough, .h264] {
            let output = Fixtures.temporaryURL("mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            try await Exporter.export(project.snapshot, preset: preset, container: .mp4, to: output)
            #expect(try brand(of: output) != "qt  ", "\(preset): MPEG-4 file")
            let result = try await Clip.load(from: output)
            #expect(abs(result.duration.seconds - 13) < 0.2, "\(preset)")
            #expect(result.hasAudio)
        }
    }

    @Test func exportsProResOnlyToMov() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sampleB, Fixtures.photo])
        let mp4 = Fixtures.temporaryURL("mp4")
        await #expect(throws: ExportError.self) {
            try await Exporter.export(project.snapshot, preset: .prores, container: .mp4, to: mp4)
        }

        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await Exporter.export(project.snapshot, preset: .prores, container: .mov, to: output)
        #expect(try brand(of: output) == "qt  ")
        let result = try await Clip.load(from: output)
        #expect(abs(result.duration.seconds - 9) < 0.1, "4 s + 5 s image")
        #expect(result.videoCodec == kCMVideoCodecType_AppleProRes422)
    }

    // MARK: Helpers

    /// The major brand of an ISO/QuickTime file ("qt  " for .mov).
    private func brand(of url: URL) throws -> String {
        let data = try Data(contentsOf: url).prefix(12)
        return String(decoding: data.dropFirst(8), as: UTF8.self)
    }

    private func frame(_ sequence: JoinedSequence, at seconds: Double) async throws -> [UInt8] {
        let generator = AVAssetImageGenerator(asset: sequence.composition)
        generator.videoComposition = sequence.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await image(generator, at: t(seconds))
        return pixels { $0.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36)) }
    }

    private func image(_ generator: AVAssetImageGenerator, at time: CMTime) async throws -> CGImage {
        for await result in generator.images(for: [time]) { return try result.image }
        throw CancellationError()
    }

    private func pixels(_ draw: (CGContext) -> Void) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 64 * 36 * 4)
        data.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 64, height: 36, bitsPerComponent: 8,
                                          bytesPerRow: 64 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            draw(context)
        }
        return data
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }
}
