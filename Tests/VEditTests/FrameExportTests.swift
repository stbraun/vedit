import AVFoundation
import ImageIO
import Testing
@testable import VEdit

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct FrameExportTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func temporaryURL(_ name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(name)
    }

    @Test func currentFrameIsRenderedWithTitlesAtOutputSize() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let plain = try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: t(2))
        #expect(plain.width == 1280 && plain.height == 720)
        project.addTitle(at: 1, text: "Hello")
        let titled = try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: t(2))
        #expect(titled.width == 1280)
        #expect(Self.meanDifference(plain, titled) > 0.5, "the title is in the picture")

        for ext in ["png", "jpg", "heic", "tiff"] {
            let url = try temporaryURL("frame.\(ext)")
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            try FrameExporter.write(titled, to: url)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let type = try #require(CGImageSourceGetType(source) as String?)
            #expect(UTType(type)?.conforms(to: UTType(filenameExtension: ext)!) == true, "\(ext) → \(type)")
            #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 1280)
        }
    }

    @Test func frameAtTheVeryEndIsTheLastFrame() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sampleB])
        let image = try await FrameExporter.image(of: project.snapshot, format: project.outputFormat, at: project.totalDuration)
        #expect(image.width == 1280)
    }

    @Test func gifHasOneFramePerStepAndLoops() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let url = try temporaryURL("clip.gif")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let options = GIFOptions(range: CMTimeRange(start: t(1), duration: t(2)), width: 320, frameRate: 10, loops: true)
        #expect(options.times.count == 20)
        var reported: [Double] = []
        try await GIFExporter.export(project.snapshot, format: project.outputFormat, options: options, to: url) {
            reported.append($0)
        }
        #expect(reported.last == 1)

        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 20)
        let first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(first.width == 320 && first.height == 180)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        #expect(abs((gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0) - 0.1) < 0.001)
        let fileProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let loop = (fileProperties?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int
        #expect(loop == 0, "0 = forever")
        // A moving picture: frames differ.
        let last = try #require(CGImageSourceCreateImageAtIndex(source, 19, nil))
        #expect(Self.meanDifference(first, last) > 1)
    }

    @Test func gifRangeIsLimitedToTheVideo() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sampleB])
        let url = try temporaryURL("end.gif")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let options = GIFOptions(range: CMTimeRange(start: t(3), duration: t(5)), width: 320, frameRate: 10)
        try await GIFExporter.export(project.snapshot, format: project.outputFormat, options: options, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 10, "only the last second exists")
    }

    /// Mean absolute difference (0...255) of two images scaled to 64×36.
    static func meanDifference(_ a: CGImage, _ b: CGImage) -> Double {
        func pixels(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 64 * 36 * 4)
            data.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 256,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 36))
            }
            return data
        }
        let x = pixels(a), y = pixels(b)
        return Double(zip(x, y).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(x.count)
    }
}
