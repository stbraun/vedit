import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Testing
@testable import VEdit

/// Writes a short H.264 movie whose frames come from `frame(index)` (each `size` large).
enum SyntheticMovie {
    static func write(frames count: Int, size: CGSize, fps: Int32 = 30,
                      frame: @Sendable (Int) -> CIImage) async throws -> URL {
        let url = Fixtures.temporaryURL("mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let context = CIContext()
        for index in 0..<count {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            context.render(frame(index), to: buffer!, bounds: CGRect(origin: .zero, size: size),
                           colorSpace: CGColorSpaceCreateDeviceRGB())
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    /// Blurred noise: plenty of detail for Vision to register. The generator repeats every 256
    /// pixels, so it is enlarged until one period covers the picture.
    static func texture(size: CGSize) -> CIImage {
        let scale = max(size.width, size.height) / 200
        let noise = CIFilter.randomGenerator().outputImage!
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .cropped(to: CGRect(origin: .zero, size: size))
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = noise.clampedToExtent()
        blur.radius = Float(scale)
        return blur.outputImage!.cropped(to: CGRect(origin: .zero, size: size))
    }

    /// A bright square on a dark background.
    static func square(at origin: CGPoint, side: CGFloat, in size: CGSize) -> CIImage {
        CIImage(color: CIColor(red: 1, green: 0.8, blue: 0.2)).cropped(to: CGRect(origin: origin, size: CGSize(width: side, height: side)))
            .composited(over: CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.15)).cropped(to: CGRect(origin: .zero, size: size)))
    }
}

struct MotionPathTests {
    @Test func sampledPathInterpolates() {
        let path = SampledPath(start: 1, interval: 0.5, values: [0, 1, 3])
        #expect(path.value(at: 0) == 0)
        #expect(path.value(at: 1.25) == 0.5)
        #expect(path.value(at: 1.75) == 2)
        #expect(path.value(at: 9) == 3)
        #expect(path.end == 2)
    }

    @Test func resamplesIrregularTimes() {
        let path = MotionAnalysis.resample([0, 0.1, 0.3], [0, 1, 3], interval: 0.1)
        #expect(path.values.count == 4)
        #expect(abs(path.value(at: 0.2) - 2) < 1e-5)
    }

    @Test func stabilizationSmoothsAJitter() {
        // Content jumps back and forth by ±1 % every frame around a slow pan.
        let values = (0..<90).map { Float(Double($0) * 0.001 + ($0.isMultiple(of: 2) ? 0.01 : -0.01)) }
        let path = SampledPath(start: 0, interval: 1.0 / 30, values: values)
        let flat = SampledPath(start: 0, interval: 1.0 / 30, values: Array(repeating: 0, count: 90))
        let stabilization = Stabilization(strength: 0.5, x: path, y: flat)
        for index in 20..<70 {
            let time = Double(index) / 30
            let corrected = path.value(at: time) + stabilization.correction(at: time).dx
            #expect(abs(corrected - Double(index) * 0.001) < 0.003)
        }
        #expect(stabilization.zoom > 1.015 && stabilization.zoom <= Stabilization.maxZoom)
    }

    @Test func followMovesWithTheSubject() {
        func path(_ values: [Float]) -> SampledPath { SampledPath(start: 0, interval: 1, values: values) }
        let track = TrackPath(x: path([0.1, 0.3]), y: path([0.2, 0.2]), width: path([0.1, 0.1]), height: path([0.1, 0.1]))
        var layout = OverlayLayout()
        layout.follow = FollowPath(track: track)
        let moved = layout.resolved(at: 1)
        #expect(abs(moved.centerX - 0.7) < 1e-6 && abs(moved.centerY - 0.5) < 1e-6)
    }
}

@Suite(.serialized)
struct MotionAnalysisTests {
    static let size = CGSize(width: 640, height: 360)

    /// Window offsets of a camera shaking over a larger picture (pixels, Core Image axes).
    static func shake(_ index: Int) -> CGPoint {
        CGPoint(x: (12 * sin(Double(index) * 1.3)).rounded(), y: (8 * cos(Double(index) * 0.9)).rounded())
    }

    @Test func measuresCameraShake() async throws {
        let canvas = SyntheticMovie.texture(size: CGSize(width: 760, height: 480))
        let url = try await SyntheticMovie.write(frames: 45, size: Self.size) { index in
            let offset = Self.shake(index)
            return canvas.transformed(by: CGAffineTransform(translationX: -60 - offset.x, y: -60 - offset.y))
                .cropped(to: CGRect(origin: .zero, size: Self.size))
        }
        defer { try? FileManager.default.removeItem(at: url) }

        let asset = AVURLAsset(url: url)
        let source = try await MotionAnalysis.FrameSource.media(
            asset, transform: .identity, range: CMTimeRange(start: .zero, duration: try await asset.load(.duration)))
        let path = try await MotionAnalysis.measureCameraPath(source, interval: 1.0 / 30)
        #expect(path.x.values.count == 45)
        // The window moving right makes the content move left.
        let first = Self.shake(0)
        var worst = 0.0
        for index in 0..<45 {
            let time = Double(index) / 30
            let expectedX = -(Self.shake(index).x - first.x) / Self.size.width
            let expectedY = -(Self.shake(index).y - first.y) / Self.size.height
            worst = max(worst, abs(path.x.value(at: time) - expectedX) * Self.size.width,
                        abs(path.y.value(at: time) - expectedY) * Self.size.height)
        }
        #expect(worst < 4, "largest error \(worst) px")

        // Stabilized frames hardly move any more.
        var stabilization = Stabilization(strength: 1, x: path.x, y: path.y)
        stabilization.updateZoom()
        let before = (1..<45).map { abs(Self.shake($0).x - Self.shake($0 - 1).x) }.reduce(0, +)
        let after = (1..<45).map { index -> Double in
            let a = stabilization.correction(at: Double(index) / 30).dx * Self.size.width - Self.shake(index).x
            let b = stabilization.correction(at: Double(index - 1) / 30).dx * Self.size.width - Self.shake(index - 1).x
            return abs(a - b)
        }.reduce(0, +)
        #expect(after < before * 0.4, "movement \(before) px → \(after) px")
    }

    @Test func tracksAMovingSquare() async throws {
        // A square moving right by 4 px per frame (Core Image y up).
        let url = try await SyntheticMovie.write(frames: 40, size: Self.size) { index in
            SyntheticMovie.square(at: CGPoint(x: 100 + 4 * CGFloat(index), y: 150), side: 60, in: Self.size)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let source = try await MotionAnalysis.FrameSource.media(
            asset, transform: .identity, range: CMTimeRange(start: .zero, duration: try await asset.load(.duration)))
        // The square in top-left fractions: y from the top is 360 - 150 - 60 = 150.
        let start = CGRect(x: 100 / 640.0, y: 150 / 360.0, width: 60 / 640.0, height: 60 / 360.0)
        let track = try await MotionAnalysis.track(source, from: start, interval: 1.0 / 30)
        let end = track.center(at: 39.0 / 30)
        #expect(abs(end.x * 640 - (130 + 4 * 39)) < 8, "x \(end.x * 640)")
        #expect(abs(end.y * 360 - 180) < 8, "y \(end.y * 360)")
    }
}

@MainActor
@Suite(.serialized)
struct MotionProjectTests {
    nonisolated static let size = CGSize(width: 640, height: 360)

    private func shakyMovie() async throws -> URL {
        let canvas = SyntheticMovie.texture(size: CGSize(width: 760, height: 480))
        return try await SyntheticMovie.write(frames: 60, size: Self.size) { index in
            let offset = MotionAnalysisTests.shake(index)
            return canvas.transformed(by: CGAffineTransform(translationX: -60 - offset.x, y: -60 - offset.y))
                .cropped(to: CGRect(origin: .zero, size: Self.size))
        }
    }

    /// Mean difference (0...255) of two frames at 320×180.
    private func difference(_ a: CGImage, _ b: CGImage) -> Double {
        func pixels(_ image: CGImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 320 * 180 * 4)
            data.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 1280,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(image, in: CGRect(x: 0, y: 0, width: 320, height: 180))
            }
            return data
        }
        let x = pixels(a), y = pixels(b)
        return Double(zip(x, y).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(x.count)
    }

    private func frameDifferences(_ project: EditorProject) async throws -> Double {
        var total = 0.0
        for index in stride(from: 20, to: 40, by: 4) {
            let a = try await FrameExporter.image(of: project.snapshot, format: project.outputFormat,
                                                  at: Timecode.time(seconds: Double(index) / 30))
            let b = try await FrameExporter.image(of: project.snapshot, format: project.outputFormat,
                                                  at: Timecode.time(seconds: Double(index + 1) / 30))
            total += difference(a, b)
        }
        return total
    }

    @Test func stabilizedFramesMoveLess() async throws {
        let url = try await shakyMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let project = EditorProject()
        await project.open(urls: [url])
        let id = try #require(project.clips.first?.id)
        let shaky = try await frameDifferences(project)

        await project.stabilize(id, strength: 1)
        let stabilization = try #require(project.clips[0].video.stabilization)
        #expect(stabilization.zoom > 1.02)
        #expect(EditorProject.stabilizationCovers(project.clips[0]))
        #expect(project.hasVideoChanges)
        #expect(project.undoActionName == "Stabilize")
        let steady = try await frameDifferences(project)
        #expect(steady < shaky * 0.6, "frame-to-frame change \(shaky) → \(steady)")

        project.undo()
        #expect(project.clips[0].video.stabilization == nil)
    }

    private func squareMovie() async throws -> URL {
        try await SyntheticMovie.write(frames: 40, size: Self.size) { index in
            SyntheticMovie.square(at: CGPoint(x: 100 + 4 * CGFloat(index), y: 150), side: 60, in: Self.size)
        }
    }

    @Test func blurRegionFollowsTheSubject() async throws {
        let url = try await squareMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let project = EditorProject()
        await project.open(urls: [url])
        let id = try #require(project.clips.first?.id)
        var region = PrivacyBlur.Region()
        region.x = 100 / 640.0; region.y = 150 / 360.0; region.width = 60 / 640.0; region.height = 60 / 360.0
        project.updateVideo(of: id, undoName: "Add") { $0.privacyBlur = PrivacyBlur(regions: [region]) }

        await project.trackBlurRegion(region.id, inClip: id, at: .zero)
        let tracked = try #require(project.clips[0].video.privacyBlur?.regions.first?.track)
        #expect(project.undoActionName == "Track Region")
        #expect(abs(tracked.center(at: 39.0 / 30).x * 640 - (130 + 4 * 39)) < 8)
    }

    @Test func overlayFollowsTheSubject() async throws {
        let url = try await squareMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let project = EditorProject()
        await project.open(urls: [url])
        await project.addOverlay(url: Fixtures.logo, at: 0)
        let overlay = try #require(project.overlays.first)
        let before = overlay.layout.resolved(at: 39.0 / 30)

        project.requestFollow(.overlay(overlay.id))
        #expect(project.followRequest == .overlay(overlay.id))
        let subject = CGRect(x: 100 / 640.0, y: 150 / 360.0, width: 60 / 640.0, height: 60 / 360.0)
        await project.follow(.overlay(overlay.id), subject: subject, at: .zero)
        #expect(project.followRequest == nil)
        let follow = try #require(project.overlays[0].layout.follow)
        #expect(project.undoActionName == "Follow Subject")
        let after = project.overlays[0].layout.resolved(at: 39.0 / 30)
        #expect(abs((after.centerX - before.centerX) * 640 - 4 * 39) < 8, "moved \((after.centerX - before.centerX) * 640) px")
        #expect(abs(after.centerY - before.centerY) < 0.03)
        #expect(follow.offset(at: 0) == .zero)

        project.stopFollowing(.overlay(overlay.id))
        #expect(project.overlays[0].layout.follow == nil)
    }
}
