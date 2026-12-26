import AVFoundation
import CoreImage
import Synchronization

/// Finds hard cuts in a movie: frames are scaled down to a few hundred pixels and compared with
/// the previous frame (colour histogram and pixel difference). A cut is a frame whose change
/// stands out well above the usual change around it.
enum SceneDetector {
    /// 0...1: how big a jump counts as a cut (lower finds more).
    static let defaultSensitivity = 0.5
    /// Cuts closer together than this are merged.
    static let minimumShot = 0.5

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "VEdit.SceneDetector"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Set when the calling task is cancelled; checked between frames.
    private final class CancelFlag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    private struct Source: @unchecked Sendable {
        let asset: AVAsset
        let track: AVAssetTrack
    }

    /// Times (seconds, in the asset's time) where a new shot starts within `range`.
    static func cuts(in asset: AVAsset, range: CMTimeRange, sensitivity: Double = defaultSensitivity,
                     progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [Double] {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ClipLoadError.noVideoTrack }
        let source = Source(asset: asset, track: track)
        let cancelled = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    do {
                        let scores = try frameScores(source, range: range, cancelled: cancelled, progress: progress)
                        continuation.resume(returning: pickCuts(scores, sensitivity: sensitivity))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }

    /// How much each frame differs from the previous one: (time, score).
    private static func frameScores(_ source: Source, range: CMTimeRange, cancelled: CancelFlag,
                                    progress: @Sendable (Double) -> Void) throws -> [(time: Double, score: Double)] {
        let reader = try AVAssetReader(asset: source.asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: source.track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CancellationError() }
        defer { reader.cancelReading() }

        let context = CIContext(options: [.cacheIntermediates: false])
        let width = 48, height = 27
        var previous: [UInt8]?
        var scores: [(time: Double, score: Double)] = []
        let start = range.start.seconds, duration = max(range.duration.seconds, 0.001)
        while let sample = output.copyNextSampleBuffer() {
            if cancelled.isSet { throw CancellationError() }
            guard let buffer = sample.imageBuffer else { continue }
            let time = sample.presentationTimeStamp.seconds
            let image = CIImage(cvPixelBuffer: buffer)
            let extent = image.extent
            let scaled = image.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width,
                                                                 y: CGFloat(height) / extent.height))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            context.render(scaled, toBitmap: &pixels, rowBytes: width * 4,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8,
                           colorSpace: CGColorSpaceCreateDeviceRGB())
            if let previous { scores.append((time, difference(previous, pixels))) }
            previous = pixels
            progress(min(max((time - start) / duration, 0), 1))
        }
        if reader.status == .failed { throw reader.error ?? CancellationError() }
        return scores
    }

    /// 0...1: half histogram distance (per channel, 16 bins) and half mean pixel difference.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var histogramA = [Int](repeating: 0, count: 48), histogramB = [Int](repeating: 0, count: 48)
        var pixelDifference = 0
        let pixels = a.count / 4
        for p in 0..<pixels {
            for c in 0..<3 {
                let va = Int(a[p * 4 + c]), vb = Int(b[p * 4 + c])
                histogramA[c * 16 + va / 16] += 1
                histogramB[c * 16 + vb / 16] += 1
                pixelDifference += abs(va - vb)
            }
        }
        var histogramDistance = 0
        for i in 0..<48 { histogramDistance += abs(histogramA[i] - histogramB[i]) }
        let histogram = Double(histogramDistance) / Double(max(pixels * 3 * 2, 1))
        let mean = Double(pixelDifference) / Double(max(pixels * 3, 1)) / 255
        return 0.5 * histogram + 0.5 * mean
    }

    /// Frames whose score is above an absolute threshold and several times the median around them.
    static func pickCuts(_ scores: [(time: Double, score: Double)], sensitivity: Double) -> [Double] {
        let s = min(max(sensitivity, 0), 1)
        let threshold = 0.35 - 0.25 * s
        let factor = 6 - 3 * s
        var cuts: [Double] = []
        for (index, entry) in scores.enumerated() where entry.score >= threshold {
            let window = scores[max(0, index - 8)..<min(scores.count, index + 9)].map(\.score).sorted()
            let median = window[window.count / 2]
            guard entry.score >= factor * max(median, 0.01) else { continue }
            if let last = cuts.last, entry.time - last < minimumShot { continue }
            cuts.append(entry.time)
        }
        return cuts
    }
}
