import AVFoundation
import CryptoKit
import Synchronization

enum ReversedMovieError: LocalizedError {
    case noVideoTrack
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: "The movie has no video to reverse."
        case .cannotWrite(let reason): "The reversed copy could not be written: \(reason)"
        }
    }
}

/// Writes a copy of a movie's picture that plays backwards (ProRes 422 LT, no sound), so a
/// reversed clip can be edited and played like any other. Frame `i` of the copy shows the
/// source's frame counted from the end; both have the same duration, size and orientation.
/// Copies are cached per source (path, size and modification date).
enum ReversedMovie {
    static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VEdit/Reversed", isDirectory: true)
    }

    /// Decoded frames held in memory at a time while reversing.
    static let memoryBudget = 256 * 1024 * 1024

    /// Writing blocks its thread, so it runs here, off Swift's cooperative pool.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "vedit.reversed-movies"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    private static let inFlight = Mutex<[String: Task<URL, any Error>]>([:])

    /// The reversed copy of the movie at `url` (whose media is `asset`), written on first use.
    /// `progress` is called with 0...1 on a background thread.
    static func movie(for url: URL, asset: AVURLAsset,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let key = try cacheKey(for: asset.url)
        let output = cacheDirectory.appendingPathComponent(key + ".mov")
        if FileManager.default.fileExists(atPath: output.path) { return output }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ReversedMovieError.noVideoTrack
        }
        let duration = try await asset.load(.duration)
        let (size, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let source = SendableBox(Source(asset: asset, track: track, duration: duration, size: size,
                                        transform: transform, frameRate: Double(fps)))
        let task = inFlight.withLock { tasks in
            if let running = tasks[key] { return running }
            let task = Task<URL, any Error> {
                try await withCheckedThrowingContinuation { continuation in
                    queue.addOperation {
                        continuation.resume(with: Result {
                            try write(source.value, to: output, progress: progress)
                            return output
                        })
                    }
                }
            }
            tasks[key] = task
            return task
        }
        defer { inFlight.withLock { _ = $0.removeValue(forKey: key) } }
        return try await task.value
    }

    /// The cached copy, when it exists (no writing).
    static func cachedMovie(for asset: AVURLAsset) -> URL? {
        guard let key = try? cacheKey(for: asset.url) else { return nil }
        let output = cacheDirectory.appendingPathComponent(key + ".mov")
        return FileManager.default.fileExists(atPath: output.path) ? output : nil
    }

    private static func cacheKey(for url: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let digest = SHA256.hash(data: Data("\(url.standardizedFileURL.path)|\(size)|\(date)|reversed-v1".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Reads the source in windows from its end towards its start (one reader, reset for each
    /// window) and appends each window's frames in reverse order.
    /// The movie to reverse, with the properties the writer needs (loaded beforehand).
    private struct Source {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let duration: CMTime
        let size: CGSize
        let transform: CGAffineTransform
        let frameRate: Double
    }

    private static func write(_ source: Source, to output: URL, progress: (Double) -> Void) throws {
        let (asset, track, duration, size, transform) = (source.asset, source.track, source.duration, source.size,
                                                        source.transform)
        let fps = source.frameRate > 0 ? source.frameRate : 30
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0 else { throw ReversedMovieError.noVideoTrack }

        let frameBytes = width * height * 4
        let framesPerWindow = max(4, min(60, memoryBudget / max(frameBytes, 1)))
        let window = CMTime(seconds: Double(framesPerWindow) / fps, preferredTimescale: 600_000)

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        readerOutput.supportsRandomAccess = true
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else { throw ReversedMovieError.cannotWrite("can't read the video") }
        reader.add(readerOutput)

        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = output.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).partial.mov")
        defer { try? FileManager.default.removeItem(at: partial) }
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422LT,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw ReversedMovieError.cannotWrite("no video input") }
        writer.add(input)

        reader.timeRange = CMTimeRange(start: max(duration - window, .zero), end: duration)
        guard reader.startReading() else {
            throw ReversedMovieError.cannotWrite(reader.error?.localizedDescription ?? "can't read the video")
        }
        guard writer.startWriting() else {
            throw ReversedMovieError.cannotWrite(writer.error?.localizedDescription ?? "can't write")
        }
        writer.startSession(atSourceTime: .zero)

        // The frame after the one being written, in source time: a frame lasts until the next one
        // starts, and in the copy it starts where that next one ends.
        var nextFrameStart = duration
        var windowEnd = duration
        var isFirstWindow = true
        while windowEnd > .zero {
            let windowStart = max(windowEnd - window, .zero)
            // The first window is the reader's own time range (set below, before reading starts);
            // later ones reset the output, which is allowed once the previous range is read out.
            if !isFirstWindow {
                readerOutput.reset(forReadingTimeRanges: [NSValue(timeRange: CMTimeRange(start: windowStart, end: windowEnd))])
            }
            isFirstWindow = false

            var frames: [(time: CMTime, buffer: CVPixelBuffer)] = []
            while let sample = readerOutput.copyNextSampleBuffer() {
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                guard time >= windowStart, time < windowEnd, time < nextFrameStart,
                      let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                frames.append((time, buffer))
            }
            if reader.status == .failed {
                throw ReversedMovieError.cannotWrite(reader.error?.localizedDescription ?? "reading failed")
            }
            for frame in frames.sorted(by: { $0.time > $1.time }) {
                let time = duration - nextFrameStart
                while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
                guard adaptor.append(frame.buffer, withPresentationTime: time) else {
                    throw ReversedMovieError.cannotWrite(writer.error?.localizedDescription ?? "append failed")
                }
                nextFrameStart = frame.time
            }
            windowEnd = windowStart
            progress(min(max(1 - windowEnd.seconds / max(duration.seconds, 0.001), 0), 1))
        }
        readerOutput.markConfigurationAsFinal()
        reader.cancelReading()
        input.markAsFinished()
        writer.endSession(atSourceTime: duration)

        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw ReversedMovieError.cannotWrite(writer.error?.localizedDescription ?? "unknown error")
        }
        if FileManager.default.fileExists(atPath: output.path) { return }
        try FileManager.default.moveItem(at: partial, to: output)
    }

    private struct SendableBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }
}
