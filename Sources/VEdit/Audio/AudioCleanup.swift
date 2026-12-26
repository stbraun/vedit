import AVFoundation
import MediaToolbox

/// Sound cleanup for one source: low cut, three-band EQ, noise reduction and compression.
/// Applied in the audio mix through a processing tap, so preview and export sound the same.
struct AudioCleanup: Hashable, Sendable, Codable {
    /// Removes rumble below about 80 Hz.
    var lowCut = false
    /// Shelf at 120 Hz, presence peak at 2.5 kHz, shelf at 8 kHz (dB).
    var lowGainDB = 0.0
    var midGainDB = 0.0
    var highGainDB = 0.0
    /// 0...1: how strongly background noise between words is lowered.
    var noiseReduction = 0.0
    /// 0...1: evens out loud and quiet passages (with make-up gain).
    var compression = 0.0

    static let gainRange: ClosedRange<Double> = -12...12

    var isNeutral: Bool { self == AudioCleanup() }

    /// Clearer speech: rumble removed, presence lifted, noise and dynamics reduced.
    static let voice = AudioCleanup(lowCut: true, lowGainDB: -2, midGainDB: 3, highGainDB: 2, noiseReduction: 0.5,
                                    compression: 0.5)
}

// MARK: DSP

/// The cleanup DSP for one channel group, at one sample rate. Not thread-safe: used from one
/// audio thread at a time.
final class AudioCleanupDSP {
    private struct Biquad {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

        enum Kind { case highPass, lowShelf, peak, highShelf }

        /// RBJ audio EQ cookbook.
        init(_ kind: Kind, frequency: Double, gainDB: Double = 0, q: Double = 0.707, sampleRate: Double) {
            let a = pow(10, gainDB / 40)
            let w = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
            let cosw = cos(w), sinw = sin(w)
            let alpha = sinw / (2 * q)
            var c: (b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double)
            switch kind {
            case .highPass:
                c = ((1 + cosw) / 2, -(1 + cosw), (1 + cosw) / 2, 1 + alpha, -2 * cosw, 1 - alpha)
            case .peak:
                c = (1 + alpha * a, -2 * cosw, 1 - alpha * a, 1 + alpha / a, -2 * cosw, 1 - alpha / a)
            case .lowShelf:
                let s = 2 * sqrt(a) * alpha
                c = (a * ((a + 1) - (a - 1) * cosw + s), 2 * a * ((a - 1) - (a + 1) * cosw), a * ((a + 1) - (a - 1) * cosw - s),
                     (a + 1) + (a - 1) * cosw + s, -2 * ((a - 1) + (a + 1) * cosw), (a + 1) + (a - 1) * cosw - s)
            case .highShelf:
                let s = 2 * sqrt(a) * alpha
                c = (a * ((a + 1) + (a - 1) * cosw + s), -2 * a * ((a - 1) + (a + 1) * cosw), a * ((a + 1) + (a - 1) * cosw - s),
                     (a + 1) - (a - 1) * cosw + s, 2 * ((a - 1) - (a + 1) * cosw), (a + 1) - (a - 1) * cosw - s)
            }
            b0 = Float(c.b0 / c.a0); b1 = Float(c.b1 / c.a0); b2 = Float(c.b2 / c.a0)
            a1 = Float(c.a1 / c.a0); a2 = Float(c.a2 / c.a0)
        }

        init() {}
    }

    /// Direct form I state per channel and filter.
    private struct FilterState { var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0 }

    let settings: AudioCleanup
    private let filters: [Biquad]
    private var states: [[FilterState]]
    // Noise reduction and compression state (linked across channels).
    private var envelope: Float = 0
    /// Starts at -60 dBFS; follows the quietest level down at once and creeps up at 10 dB/s.
    private var noiseFloor: Float = 1e-3
    private var gateGain: Float = 1
    private var compEnvelope: Float = 0
    private let coefficients: (attack: Float, release: Float, gateOpen: Float, gateClose: Float, floorRise: Float,
                               compAttack: Float, compRelease: Float)

    init(settings: AudioCleanup, sampleRate: Double, channels: Int) {
        self.settings = settings
        var filters: [Biquad] = []
        if settings.lowCut { filters.append(Biquad(.highPass, frequency: 80, sampleRate: sampleRate)) }
        if settings.lowGainDB != 0 {
            filters.append(Biquad(.lowShelf, frequency: 120, gainDB: settings.lowGainDB, sampleRate: sampleRate))
        }
        if settings.midGainDB != 0 {
            filters.append(Biquad(.peak, frequency: 2500, gainDB: settings.midGainDB, q: 1, sampleRate: sampleRate))
        }
        if settings.highGainDB != 0 {
            filters.append(Biquad(.highShelf, frequency: 8000, gainDB: settings.highGainDB, sampleRate: sampleRate))
        }
        self.filters = filters
        states = Array(repeating: Array(repeating: FilterState(), count: filters.count), count: max(channels, 1))
        func smoothing(_ seconds: Double) -> Float { Float(exp(-1 / (seconds * sampleRate))) }
        coefficients = (smoothing(0.005), smoothing(0.04), smoothing(0.002), smoothing(0.06),
                        Float(pow(10, 10 / 20 / sampleRate)), smoothing(0.01), smoothing(0.15))
    }

    /// Processes non-interleaved channels in place (`channels[c][frame]`).
    func process(_ channels: [UnsafeMutablePointer<Float>], frames: Int) {
        guard !settings.isNeutral, frames > 0 else { return }
        let count = min(channels.count, states.count)
        // EQ, channel by channel.
        for c in 0..<count {
            let samples = channels[c]
            for f in filters.indices {
                let filter = filters[f]
                var s = states[c][f]
                for i in 0..<frames {
                    let x = samples[i]
                    let y = filter.b0 * x + filter.b1 * s.x1 + filter.b2 * s.x2 - filter.a1 * s.y1 - filter.a2 * s.y2
                    s.x2 = s.x1; s.x1 = x; s.y2 = s.y1; s.y1 = y
                    samples[i] = y
                }
                // Flush denormals.
                if abs(s.y1) < 1e-20 { s.y1 = 0 }
                if abs(s.y2) < 1e-20 { s.y2 = 0 }
                states[c][f] = s
            }
        }
        guard settings.noiseReduction > 0 || settings.compression > 0 else { return }

        let amount = Float(settings.noiseReduction)
        let thresholdFactor = 2 + 6 * amount
        let ratio = 2 + 2 * amount
        let minGain = Float(pow(10, -30 * Double(amount) / 20))
        let compAmount = Float(settings.compression)
        let compThresholdDB: Float = -24
        let compRatio = 1 + 3 * compAmount
        let makeUp = Float(pow(10, Double(6 * compAmount) / 20))
        let k = coefficients
        for i in 0..<frames {
            var peak: Float = 0
            for c in 0..<count { peak = max(peak, abs(channels[c][i])) }
            var gain: Float = 1
            if amount > 0 {
                envelope = peak > envelope ? k.attack * envelope + (1 - k.attack) * peak
                    : k.release * envelope + (1 - k.release) * peak
                noiseFloor = envelope < noiseFloor ? envelope : noiseFloor * k.floorRise
                noiseFloor = max(noiseFloor, 1e-5)
                let threshold = noiseFloor * thresholdFactor
                var target: Float = 1
                if envelope < threshold {
                    target = max(minGain, pow(max(envelope, 1e-9) / threshold, ratio - 1))
                }
                gateGain = target > gateGain ? k.gateOpen * gateGain + (1 - k.gateOpen) * target
                    : k.gateClose * gateGain + (1 - k.gateClose) * target
                gain *= gateGain
            }
            if compAmount > 0 {
                let level = peak * gain
                compEnvelope = level > compEnvelope ? k.compAttack * compEnvelope + (1 - k.compAttack) * level
                    : k.compRelease * compEnvelope + (1 - k.compRelease) * level
                let levelDB = 20 * log10(max(compEnvelope, 1e-9))
                let over = levelDB - compThresholdDB
                let reductionDB = over > 0 ? over * (1 - 1 / compRatio) : 0
                gain *= pow(10, -reductionDB / 20) * makeUp
            }
            if gain != 1 {
                for c in 0..<count { channels[c][i] *= gain }
            }
        }
    }
}

// MARK: Processing tap

/// Which cleanup applies when, in a composition track's time (several clips share a track).
struct AudioCleanupSchedule: Sendable {
    struct Entry: Sendable {
        let start: Double
        let end: Double
        let cleanup: AudioCleanup
    }

    var entries: [Entry]

    var isEmpty: Bool { entries.allSatisfy { $0.cleanup.isNeutral } }

    func cleanup(at time: Double) -> AudioCleanup? {
        entries.first { time >= $0.start - 1e-6 && time < $0.end }?.cleanup
    }
}

/// Builds `MTAudioProcessingTap`s that run `AudioCleanupDSP` on a track.
enum AudioCleanupTap {
    /// Per-tap state, owned by the tap (released in finalize).
    final class Context: @unchecked Sendable {
        let schedule: AudioCleanupSchedule
        var sampleRate: Double = 48_000
        var channels = 2
        var isFloat = true
        var current: (index: Int, dsp: AudioCleanupDSP)?

        init(schedule: AudioCleanupSchedule) {
            self.schedule = schedule
        }

        func dsp(at time: Double) -> AudioCleanupDSP? {
            guard let index = schedule.entries.firstIndex(where: { time >= $0.start - 1e-6 && time < $0.end }) else {
                current = nil
                return nil
            }
            if let current, current.index == index { return current.dsp }
            let dsp = AudioCleanupDSP(settings: schedule.entries[index].cleanup, sampleRate: sampleRate, channels: channels)
            current = (index, dsp)
            return dsp
        }
    }

    static func make(_ schedule: AudioCleanupSchedule) -> MTAudioProcessingTap? {
        guard !schedule.isEmpty else { return nil }
        let context = Context(schedule: schedule)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: { _, clientInfo, storage in
                storage.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let context = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let description = format.pointee
                context.sampleRate = description.mSampleRate
                context.channels = Int(description.mChannelsPerFrame)
                context.isFloat = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
                    && description.mBitsPerChannel == 32
                    && description.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
                context.current = nil
            },
            unprepare: { tap in
                Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().current = nil
            },
            process: { tap, frameCount, _, bufferList, framesOut, flagsOut in
                var timeRange = CMTimeRange.zero
                let status = MTAudioProcessingTapGetSourceAudio(tap, frameCount, bufferList, flagsOut, &timeRange, framesOut)
                guard status == noErr else { return }
                let context = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard context.isFloat, timeRange.start.isNumeric, let dsp = context.dsp(at: timeRange.start.seconds) else {
                    return
                }
                let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
                let frames = Int(framesOut.pointee)
                let channels = buffers.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
                dsp.process(channels, frames: frames)
            })
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<Context>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }
        return tap
    }
}
