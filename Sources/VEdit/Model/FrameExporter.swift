import AVFoundation
import ImageIO
import Observation
import UniformTypeIdentifiers

enum FrameExportError: LocalizedError {
    case noFrame
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .noFrame: "No picture could be rendered at that time."
        case .cannotWrite(let reason): "The file could not be written: \(reason)"
        }
    }
}

/// Still frames and animated GIFs of the finished picture (processing, overlays and titles).
@MainActor
enum FrameExporter {
    nonisolated static let imageTypes: [UTType] = [.png, .jpeg, .heic, .tiff]

    /// The rendered frame at `time`, at the output size.
    static func image(of project: ProjectSnapshot, format: OutputFormat, at time: CMTime) async throws -> CGImage {
        let sequence = try await SequenceBuilder.build(project, format: format)
        let generator = makeGenerator(sequence, maximumSize: nil)
        let clamped = min(max(time, .zero), sequence.duration - Timecode.frameDuration(fps: sequence.frameRate))
        for await result in generator.images(for: [max(clamped, .zero)]) {
            return try result.image
        }
        throw FrameExportError.noFrame
    }

    static func makeGenerator(_ sequence: JoinedSequence, maximumSize: CGSize?) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: sequence.composition)
        generator.videoComposition = sequence.videoComposition
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        if let maximumSize { generator.maximumSize = maximumSize }
        return generator
    }

    /// Writes `image` as PNG, JPEG, HEIC or TIFF, chosen by the file extension (PNG otherwise).
    /// Refuses to overwrite a file in `media` (the project's sources).
    nonisolated static func write(_ image: CGImage, to url: URL, protecting media: [URL] = []) throws {
        let type = UTType(filenameExtension: url.pathExtension).flatMap { type in
            imageTypes.first { type.conforms(to: $0) }
        } ?? .png
        let file = try PendingFile(for: url, protecting: media)
        defer { file.discard() }
        guard let destination = CGImageDestinationCreateWithURL(file.url as CFURL, type.identifier as CFString, 1, nil) else {
            throw FrameExportError.cannotWrite("unsupported image type")
        }
        let options: [CFString: Any] = type == .png || type == .tiff ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.92]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FrameExportError.cannotWrite("encoding failed") }
        try file.commit()
    }
}

/// Settings of an animated GIF.
struct GIFOptions: Equatable {
    /// Part of the timeline to export.
    var range: CMTimeRange
    /// Width in pixels; the height follows the output's aspect ratio.
    var width = 480
    var frameRate = 15.0
    var loops = true

    static let widths = [320, 480, 640, 800]
    static let frameRates: [Double] = [10, 12, 15, 20, 25]

    /// Frame times: from the range's start, one per frame, ending before the range's end.
    var times: [CMTime] {
        let step = 1 / frameRate
        let count = max(1, Int((range.duration.seconds * frameRate).rounded(.down)))
        return (0..<count).map { range.start + Timecode.time(seconds: Double($0) * step) }
    }

    func size(for output: OutputSize) -> CGSize {
        let height = Double(width) * Double(output.height) / Double(max(output.width, 1))
        return CGSize(width: Double(width), height: (height / 2).rounded() * 2)
    }
}

/// Writes an animated GIF of part of the timeline, with progress; cancellable.
@MainActor
@Observable
final class GIFExporter {
    enum State: Equatable {
        case idle
        case exporting(progress: Double)
        case finished(URL)
        case failed(String)
        case cancelled
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var task: Task<Void, Never>?

    var isExporting: Bool {
        if case .exporting = state { return true }
        return false
    }

    func start(_ project: ProjectSnapshot, format: OutputFormat, options: GIFOptions, to url: URL) {
        task?.cancel()
        state = .exporting(progress: 0)
        task = Task {
            do {
                try await Self.export(project, format: format, options: options, to: url) { progress in
                    self.state = .exporting(progress: progress)
                }
                state = .finished(url)
            } catch {
                state = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func waitUntilFinished() async {
        await task?.value
    }

    static func export(_ project: ProjectSnapshot, format: OutputFormat, options: GIFOptions, to url: URL,
                       progress: (Double) -> Void = { _ in }) async throws {
        let sequence = try await SequenceBuilder.build(project, format: format)
        var options = options
        options.range = options.range.intersection(CMTimeRange(start: .zero, duration: sequence.duration))
        let times = options.times
        let generator = FrameExporter.makeGenerator(sequence, maximumSize: options.size(for: format.size))

        let file = try PendingFile(for: url, protecting: project.mediaURLs)
        defer { file.discard() }
        guard let destination = CGImageDestinationCreateWithURL(file.url as CFURL, UTType.gif.identifier as CFString,
                                                                times.count, nil) else {
            throw FrameExportError.cannotWrite("can't create the GIF")
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: options.loops ? 0 : 1],
        ] as CFDictionary)
        let delay = 1 / options.frameRate
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ],
        ] as CFDictionary

        var written = 0
        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            CGImageDestinationAddImage(destination, try result.image, frameProperties)
            written += 1
            progress(Double(written) / Double(times.count))
        }
        try Task.checkCancellation()
        guard written == times.count, CGImageDestinationFinalize(destination) else {
            throw FrameExportError.cannotWrite("encoding failed")
        }
        try file.commit()
    }
}
