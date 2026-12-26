import AVFoundation
import CoreImage
import Synchronization
import Vision

/// Measures camera shake (for `Stabilization`) and follows a subject (`TrackPath`) with Vision.
/// Frames are read with `AVAssetReader`, scaled down, and analysed on an `OperationQueue`, one job
/// at a time.
enum MotionAnalysis {
    /// Width frames are scaled to for analysis.
    static let analysisWidth: CGFloat = 320

    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "VEdit.MotionAnalysis"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    enum AnalysisError: LocalizedError {
        case noFrames
        var errorDescription: String? { "No frames could be read." }
    }

    /// Set when the calling task is cancelled; checked between frames.
    final class CancelFlag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    /// Where frames come from: one track of a movie (media time, oriented with the track's
    /// transform), or a rendered composition (timeline time).
    struct FrameSource: @unchecked Sendable {
        enum Kind {
            case track(AVAssetTrack, transform: CGAffineTransform)
            case composition(AVVideoComposition, tracks: [AVAssetTrack])
        }
        let asset: AVAsset
        let kind: Kind
        let range: CMTimeRange

        static func media(_ asset: AVAsset, transform: CGAffineTransform, range: CMTimeRange) async throws -> FrameSource {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ClipLoadError.noVideoTrack }
            return FrameSource(asset: asset, kind: .track(track, transform: transform), range: range)
        }

        /// The rendered timeline in `range` (timeline time).
        static func rendered(_ composition: AVComposition, videoComposition: AVVideoComposition,
                             range: CMTimeRange) -> FrameSource {
            FrameSource(asset: composition, kind: .composition(videoComposition, tracks: composition.tracks(withMediaType: .video)),
                        range: range)
        }

        /// Reads the frames in order, scaled to `analysisWidth`, and hands each to `body`.
        func forEachFrame(cancelled: CancelFlag, progress: (Double) -> Void,
                          _ body: (_ time: Double, _ image: CGImage) throws -> Void) throws {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = range
            let settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            let output: AVAssetReaderOutput
            var transform = CGAffineTransform.identity
            switch kind {
            case .track(let track, let preferred):
                let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                trackOutput.alwaysCopiesSampleData = false
                output = trackOutput
                transform = preferred
            case .composition(let videoComposition, let tracks):
                let compositionOutput = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: settings)
                compositionOutput.videoComposition = videoComposition
                output = compositionOutput
            }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? AnalysisError.noFrames }
            defer { reader.cancelReading() }

            let context = CIContext(options: [.cacheIntermediates: false])
            let start = range.start.seconds, duration = max(range.duration.seconds, 0.001)
            while let sample = output.copyNextSampleBuffer() {
                if cancelled.isSet { throw CancellationError() }
                guard let buffer = sample.imageBuffer else { continue }
                var image = FrameRenderer.orient(CIImage(cvPixelBuffer: buffer), transform: transform)
                let scale = MotionAnalysis.analysisWidth / max(image.extent.width, 1)
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                let extent = image.extent.integral
                guard let picture = context.createCGImage(image, from: extent) else { continue }
                let time = sample.presentationTimeStamp.seconds
                try body(time, picture)
                progress(min(max((time - start) / duration, 0), 1))
            }
            if reader.status == .failed { throw reader.error ?? AnalysisError.noFrames }
        }
    }

    /// Runs `work` on the analysis queue; cancelling the calling task stops it between frames.
    private static func run<T: Sendable>(_ work: @escaping @Sendable (CancelFlag) throws -> T) async throws -> T {
        let cancelled = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    continuation.resume(with: Result { try work(cancelled) })
                }
            }
        } onCancel: {
            cancelled.set()
        }
    }

    // MARK: Camera path

    /// The picture content's position in every frame of `source`, relative to the first frame
    /// (fractions of the frame, y up), resampled at `interval` seconds.
    static func measureCameraPath(_ source: FrameSource, interval: Double,
                                  progress: @escaping @Sendable (Double) -> Void = { _ in })
        async throws -> (x: SampledPath, y: SampledPath) {
        try await run { (cancelled: CancelFlag) -> (x: SampledPath, y: SampledPath) in
            var times: [Double] = [], xs: [Double] = [], ys: [Double] = []
            // Frames are compared with an anchor frame rather than their predecessor, so the
            // whole-pixel results don't add up to drift; a new anchor is taken after a large move.
            var anchor: (image: CGImage, position: CGPoint)?
            var position = CGPoint.zero
            try source.forEachFrame(cancelled: cancelled, progress: progress) { time, image in
                if let current = anchor {
                    // How far this frame must move to line up with the anchor.
                    let request = VNTranslationalImageRegistrationRequest(targetedCGImage: image)
                    try VNImageRequestHandler(cgImage: current.image).perform([request])
                    if let shift = request.results?.first?.alignmentTransform {
                        position = CGPoint(x: current.position.x - shift.tx / CGFloat(image.width),
                                           y: current.position.y - shift.ty / CGFloat(image.height))
                    }
                    if abs(position.x - current.position.x) > 0.15 || abs(position.y - current.position.y) > 0.15 {
                        anchor = (image, position)
                    }
                } else {
                    anchor = (image, position)
                }
                times.append(time)
                xs.append(position.x)
                ys.append(position.y)
            }
            guard !times.isEmpty else { throw AnalysisError.noFrames }
            return (resample(times, xs, interval: interval), resample(times, ys, interval: interval))
        }
    }

    // MARK: Tracking

    /// Follows the subject in `rect` (fractions, origin top left) from the first frame of `source`
    /// to its end. Where the tracker loses the subject, the last position is held.
    static func track(_ source: FrameSource, from rect: CGRect, interval: Double,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> TrackPath {
        try await run { (cancelled: CancelFlag) -> TrackPath in
            var times: [Double] = []
            var rects: [CGRect] = []
            let handler = VNSequenceRequestHandler()
            // Vision uses normalised coordinates with the origin bottom left.
            var observation = VNDetectedObjectObservation(
                boundingBox: CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height))
            var lost = false
            try source.forEachFrame(cancelled: cancelled, progress: progress) { time, image in
                if !times.isEmpty, !lost {
                    let request = VNTrackObjectRequest(detectedObjectObservation: observation)
                    request.trackingLevel = .accurate
                    try handler.perform([request], on: image)
                    if let result = request.results?.first as? VNDetectedObjectObservation, result.confidence >= 0.25 {
                        observation = result
                    } else {
                        lost = true
                    }
                }
                let box = observation.boundingBox
                times.append(time)
                rects.append(CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
            }
            guard !times.isEmpty else { throw AnalysisError.noFrames }
            return TrackPath(x: resample(times, rects.map { Double($0.minX) }, interval: interval),
                             y: resample(times, rects.map { Double($0.minY) }, interval: interval),
                             width: resample(times, rects.map { Double($0.width) }, interval: interval),
                             height: resample(times, rects.map { Double($0.height) }, interval: interval))
        }
    }

    /// Values at irregular `times` as an evenly spaced path.
    static func resample(_ times: [Double], _ values: [Double], interval: Double) -> SampledPath {
        guard let first = times.first, let last = times.last, interval > 0 else {
            return SampledPath(start: times.first ?? 0, interval: max(interval, 0.001), values: values.map(Float.init))
        }
        let count = Int(((last - first) / interval).rounded()) + 1
        var result: [Float] = []
        result.reserveCapacity(count)
        var cursor = 0
        for index in 0..<count {
            let time = first + Double(index) * interval
            while cursor + 1 < times.count, times[cursor + 1] <= time { cursor += 1 }
            if cursor + 1 < times.count, times[cursor + 1] > times[cursor] {
                let t = (time - times[cursor]) / (times[cursor + 1] - times[cursor])
                result.append(Float(values[cursor] + (values[cursor + 1] - values[cursor]) * min(max(t, 0), 1)))
            } else {
                result.append(Float(values[cursor]))
            }
        }
        return SampledPath(start: first, interval: interval, values: result)
    }
}
