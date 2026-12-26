import AVFoundation
import CryptoKit
import ImageIO
import Synchronization
import UniformTypeIdentifiers

enum StillImageError: LocalizedError {
    case unreadable
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .unreadable: "The image can't be read."
        case .cannotWrite(let reason): "The image could not be prepared for editing: \(reason)"
        }
    }
}

/// Turns a still image into a movie so it can be edited like any clip: a ProRes 4444 movie
/// (alpha kept, for logos) holding the picture for `movieDuration`, with only two frames
/// stored. Movies are cached per image (path, size and modification date).
enum StillImage {
    /// Longest an image can be on the timeline.
    static let movieDuration = CMTime(value: 600, timescale: 1)
    /// Length of a newly added image.
    static let defaultDuration = CMTime(value: 5, timescale: 1)
    static let frameRate = 30.0
    /// Larger images are scaled down to fit this (ProRes and the compositor stay fast).
    static let maxDimension = 4096

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VEdit/Stills", isDirectory: true)
    }

    /// Writing blocks its thread (it waits for the writer), so it runs here, off Swift's
    /// cooperative pool, at most two at a time.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "vedit.still-images"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    /// Movies being written, so that the same image loaded twice at once is written once.
    private static let inFlight = Mutex<[String: Task<URL, any Error>]>([:])

    /// The movie for `url`, written on first use.
    static func movie(for url: URL) async throws -> URL {
        let key = try cacheKey(for: url)
        let output = cacheDirectory.appendingPathComponent(key + ".mov")
        if FileManager.default.fileExists(atPath: output.path) { return output }
        let task = inFlight.withLock { tasks in
            if let running = tasks[key] { return running }
            let task = Task<URL, any Error> {
                try await withCheckedThrowingContinuation { continuation in
                    queue.addOperation {
                        continuation.resume(with: Result { try writeMovie(from: url, to: output); return output })
                    }
                }
            }
            tasks[key] = task
            return task
        }
        defer { inFlight.withLock { _ = $0.removeValue(forKey: key) } }
        return try await task.value
    }

    private static func cacheKey(for url: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let digest = SHA256.hash(data: Data("\(url.standardizedFileURL.path)|\(size)|\(date)|v1".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The image upright (EXIF orientation applied), at most `maxDimension` on its longer side.
    static func loadImage(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxDimension,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else { throw StillImageError.unreadable }
        return image
    }

    private static func writeMovie(from url: URL, to output: URL) throws {
        let image = try loadImage(url)
        // Even dimensions: encoders and the output format require them.
        let width = max(2, image.width / 2 * 2), height = max(2, image.height / 2 * 2)

        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = output.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).partial.mov")
        defer { try? FileManager.default.removeItem(at: partial) }

        let writer = try AVAssetWriter(outputURL: partial, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw StillImageError.cannotWrite("no video input") }
        writer.add(input)
        guard writer.startWriting() else { throw StillImageError.cannotWrite(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else { throw StillImageError.cannotWrite("no pixel buffers") }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw StillImageError.cannotWrite("no pixel buffer") }
        try draw(image, into: buffer, width: width, height: height)

        // The same picture at the start and one frame before the end; it is held in between.
        let lastFrame = movieDuration - CMTime(value: 1, timescale: CMTimeScale(frameRate))
        for time in [CMTime.zero, lastFrame] {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw StillImageError.cannotWrite(writer.error?.localizedDescription ?? "append failed")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: movieDuration)

        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw StillImageError.cannotWrite(writer.error?.localizedDescription ?? "unknown error")
        }
        // Another process may have written the same movie meanwhile; either copy is fine.
        if FileManager.default.fileExists(atPath: output.path) { return }
        try FileManager.default.moveItem(at: partial, to: output)
    }

    private static func draw(_ image: CGImage, into buffer: CVPixelBuffer, width: Int, height: Int) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw StillImageError.cannotWrite("no drawing context") }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
}
