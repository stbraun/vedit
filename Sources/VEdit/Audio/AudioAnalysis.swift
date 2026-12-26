import AVFoundation
import Synchronization

/// Results of one decoding pass over a file's first audio track: waveform peaks and EBU R128
/// loudness data, kept fine-grained so that any sub-range (a trimmed clip) can be evaluated
/// without decoding again.
struct AudioAnalysis: Sendable, Equatable {
    /// Waveform: the largest absolute sample value per bin, over all channels.
    let peaks: [Float]
    let peakBinDuration: Double
    /// K-weighted mean square per 100 ms, summed over channels (ITU-R BS.1770 channel weights 1.0).
    let loudnessBlocks: [Double]
    let duration: Double
    /// Onset strength per `BeatDetector.hop`: the rise in high-emphasis energy (for beats).
    var onsets: [Float] = []
    /// Beats found in the onsets (music only uses them).
    var beats: BeatGrid?

    static let peakBinsPerSecond = 200.0
    static let loudnessBlockDuration = 0.1

    /// Integrated loudness (LUFS) of `range` (seconds in the source), gated as in EBU R128:
    /// 400 ms windows every 100 ms, absolute gate -70 LUFS, relative gate -10 LU.
    /// `nil` when the range is silent or shorter than one window.
    func integratedLoudness(from start: Double = 0, to end: Double? = nil) -> Double? {
        let first = max(0, Int((start / Self.loudnessBlockDuration).rounded()))
        let last = min(loudnessBlocks.count, Int(((end ?? duration) / Self.loudnessBlockDuration).rounded()))
        guard last - first >= 4 else { return nil }

        var windows: [Double] = []
        windows.reserveCapacity(last - first - 3)
        for i in first...(last - 4) {
            windows.append((loudnessBlocks[i] + loudnessBlocks[i + 1] + loudnessBlocks[i + 2] + loudnessBlocks[i + 3]) / 4)
        }
        let absoluteGated = windows.filter { Self.loudness($0) > -70 }
        guard !absoluteGated.isEmpty else { return nil }
        let relativeGate = Self.loudness(absoluteGated.reduce(0, +) / Double(absoluteGated.count)) - 10
        let gated = absoluteGated.filter { Self.loudness($0) > relativeGate }
        guard !gated.isEmpty else { return nil }
        return Self.loudness(gated.reduce(0, +) / Double(gated.count))
    }

    /// Largest absolute sample value in `range` (seconds in the source), from the waveform peaks.
    func samplePeak(from start: Double = 0, to end: Double? = nil) -> Float {
        let first = max(0, Int(start / peakBinDuration))
        let last = min(peaks.count, Int(((end ?? duration) / peakBinDuration).rounded(.up)))
        guard first < last else { return 0 }
        return peaks[first..<last].max() ?? 0
    }

    static func loudness(_ meanSquare: Double) -> Double {
        meanSquare > 0 ? -0.691 + 10 * log10(meanSquare) : -.infinity
    }
}

enum AudioAnalysisError: LocalizedError {
    case noAudioTrack
    case unsupportedFormat
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: "The file has no audio track."
        case .unsupportedFormat: "The audio format can't be decoded."
        case .readFailed(let reason): "Reading the audio failed: \(reason)"
        }
    }
}

/// Decodes a file's first audio track to 32-bit float PCM and analyzes it.
enum AudioAnalyzer {
    /// Decoding blocks its thread, so it runs here instead of on Swift's cooperative pool:
    /// blocking enough pool threads at once starves the AVFoundation work the decoding waits for.
    /// At most two files are decoded at the same time. Waiting jobs stay queued without a thread
    /// (threads parked on a semaphore used up GCD's worker limit and starved AVFoundation the same way).
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "vedit.audio-analysis"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    static func analyze(url: URL) async throws -> AudioAnalysis {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AudioAnalysisError.noAudioTrack
        }
        let formats = try await track.load(.formatDescriptions)
        guard let format = formats.first,
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        else { throw AudioAnalysisError.unsupportedFormat }
        let sampleRate = description.mSampleRate
        let channels = Int(description.mChannelsPerFrame)
        guard sampleRate > 0, channels > 0 else { throw AudioAnalysisError.unsupportedFormat }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)

        let job = DecodeJob(reader: reader, output: output, sampleRate: sampleRate, channels: channels)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    continuation.resume(with: Result { try job.run() })
                }
            }
        } onCancel: {
            job.cancel()
        }
    }

    /// The reader and its output, handed over to the decoding queue and only used there
    /// (cancellation only flips a lock-protected flag).
    private final class DecodeJob: @unchecked Sendable {
        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        private let sampleRate: Double
        private let channels: Int
        private let cancelled = Mutex(false)

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, sampleRate: Double, channels: Int) {
            self.reader = reader
            self.output = output
            self.sampleRate = sampleRate
            self.channels = channels
        }

        func cancel() {
            cancelled.withLock { $0 = true }
        }

        func run() throws -> AudioAnalysis {
            guard reader.startReading() else {
                throw AudioAnalysisError.readFailed(reader.error?.localizedDescription ?? "unknown error")
            }
            var accumulator = Accumulator(sampleRate: sampleRate, channels: channels)
            var samples: [Float] = []
            while let buffer = output.copyNextSampleBuffer() {
                if cancelled.withLock({ $0 }) {
                    reader.cancelReading()
                    throw CancellationError()
                }
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let byteCount = CMBlockBufferGetDataLength(block)
                samples.removeAll(keepingCapacity: true)
                samples.append(contentsOf: repeatElement(0, count: byteCount / MemoryLayout<Float>.size))
                let status = samples.withUnsafeMutableBytes { raw in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: raw.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr else { continue }
                accumulator.add(interleaved: samples)
            }
            if reader.status == .failed {
                throw AudioAnalysisError.readFailed(reader.error?.localizedDescription ?? "unknown error")
            }
            return accumulator.finish()
        }
    }

    /// Streams interleaved samples into peak bins and K-weighted 100 ms energy blocks.
    struct Accumulator {
        let channels: Int
        let sampleRate: Double
        private var filters: [KWeightingFilter]
        private let framesPerPeakBin: Int
        private let framesPerBlock: Int
        private var peaks: [Float] = []
        private var blocks: [Double] = []
        private var currentPeak: Float = 0
        private var peakFrames = 0
        private var blockSum = 0.0
        private var blockFrames = 0
        private var totalFrames = 0
        private let framesPerHop: Int
        private var hopSum = 0.0
        private var hopFrames = 0
        private var previousMono = 0.0
        private var previousLogEnergy: Double?
        private var onsets: [Float] = []

        init(sampleRate: Double, channels: Int) {
            self.sampleRate = sampleRate
            self.channels = channels
            filters = Array(repeating: KWeightingFilter(sampleRate: sampleRate), count: channels)
            framesPerPeakBin = max(1, Int((sampleRate / AudioAnalysis.peakBinsPerSecond).rounded()))
            framesPerBlock = max(1, Int((sampleRate * AudioAnalysis.loudnessBlockDuration).rounded()))
            framesPerHop = max(1, Int((sampleRate * BeatDetector.hop).rounded()))
        }

        mutating func add(interleaved samples: [Float]) {
            let frames = samples.count / channels
            samples.withUnsafeBufferPointer { buffer in
                for frame in 0..<frames {
                    var energy = 0.0
                    var mono = 0.0
                    for channel in 0..<channels {
                        let sample = buffer[frame * channels + channel]
                        mono += Double(sample)
                        currentPeak = max(currentPeak, abs(sample))
                        let weighted = filters[channel].process(Double(sample))
                        energy += weighted * weighted
                    }
                    // Pre-emphasis favours the clicks of drums over sustained low notes.
                    mono /= Double(channels)
                    let emphasized = mono - 0.97 * previousMono
                    previousMono = mono
                    hopSum += emphasized * emphasized
                    hopFrames += 1
                    if hopFrames == framesPerHop {
                        let logEnergy = log10(hopSum / Double(framesPerHop) + 1e-9)
                        onsets.append(Float(max(0, logEnergy - (previousLogEnergy ?? logEnergy))))
                        previousLogEnergy = logEnergy
                        hopSum = 0
                        hopFrames = 0
                    }
                    blockSum += energy
                    blockFrames += 1
                    peakFrames += 1
                    if peakFrames == framesPerPeakBin {
                        peaks.append(currentPeak)
                        currentPeak = 0
                        peakFrames = 0
                    }
                    if blockFrames == framesPerBlock {
                        blocks.append(blockSum / Double(framesPerBlock))
                        blockSum = 0
                        blockFrames = 0
                    }
                }
            }
            totalFrames += frames
        }

        func finish() -> AudioAnalysis {
            var peaks = peaks
            if peakFrames > 0 { peaks.append(currentPeak) }
            return AudioAnalysis(
                peaks: peaks,
                peakBinDuration: Double(framesPerPeakBin) / sampleRate,
                loudnessBlocks: blocks,
                duration: Double(totalFrames) / sampleRate,
                onsets: onsets,
                beats: BeatDetector.beats(onsets: onsets))
        }
    }
}

/// The two-stage K-weighting pre-filter of ITU-R BS.1770 (high shelf + high pass), with
/// coefficients derived for any sample rate.
struct KWeightingFilter {
    private var shelf: Biquad
    private var highPass: Biquad

    init(sampleRate: Double) {
        // Stage 1: high shelf, +4 dB above ~1.7 kHz.
        do {
            let f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
            let k = tan(.pi * f0 / sampleRate)
            let vh = pow(10, gain / 20)
            let vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            shelf = Biquad(
                b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }
        // Stage 2: high pass at ~38 Hz.
        do {
            let f0 = 38.13547087602444, q = 0.5003270373238773
            let k = tan(.pi * f0 / sampleRate)
            let a0 = 1 + k / q + k * k
            highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }
    }

    mutating func process(_ x: Double) -> Double {
        highPass.process(shelf.process(x))
    }
}

struct Biquad {
    let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        (self.b0, self.b1, self.b2, self.a1, self.a2) = (b0, b1, b2, a1, a2)
    }

    /// Transposed direct form II.
    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}
