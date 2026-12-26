import AVFoundation
import Observation

/// Narration on its own lane: a recording or an audio file placed anywhere on the timeline.
struct VoiceOver: Identifiable {
    let id: UUID
    let url: URL
    let asset: AVURLAsset
    /// Length of the whole file.
    let fileDuration: CMTime
    /// Timeline seconds where it starts.
    var start: Double
    /// The part of the file that is used.
    var sourceRange: CMTimeRange
    var audio = AudioSettings()
    /// A clip's own sound, detached from its picture (doesn't duck the music like a voice-over).
    var isDetachedSound = false

    static let minDuration = 0.2

    var name: String {
        let base = url.deletingPathExtension().lastPathComponent
        return isDetachedSound ? "\(base) (sound)" : base
    }
    var duration: Double { sourceRange.duration.seconds }
    var end: Double { start + duration }

    static func load(from url: URL, id: UUID = UUID(), start: Double) async throws -> VoiceOver {
        let track = try await MusicTrack.load(from: url)
        return VoiceOver(id: id, url: url, asset: track.asset, fileDuration: track.duration, start: start,
                         sourceRange: CMTimeRange(start: .zero, duration: track.duration))
    }
}

/// Lowers the music (and optionally the clips' own sound) while a voice-over speaks.
struct Ducking: Equatable, Codable {
    var isEnabled = true
    /// How much quieter the ducked sound gets (dB, negative).
    var amountDB = -12.0
    /// Seconds the level takes to go down before a voice-over and back up after it.
    var ramp = 0.4
    /// Duck the clips' and overlays' sound too, not only the music.
    var includesClipSound = false

    static let amountRange: ClosedRange<Double> = -30 ... -3
    static let rampRange: ClosedRange<Double> = 0.1...2

    /// Where the voice-overs speak (timeline seconds), merged where the gap between two is too
    /// short for the level to come back up and go down again.
    func intervals(_ ranges: [(start: Double, end: Double)]) -> [(start: Double, end: Double)] {
        var merged: [(start: Double, end: Double)] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) where range.end > range.start {
            if let last = merged.last, range.start - last.end < 2 * ramp {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// The level factor (linear) at timeline `time`: lowered fully during the intervals, with
    /// linear ramps before each start and after each end.
    func factor(at time: Double, intervals: [(start: Double, end: Double)]) -> Double {
        guard isEnabled, !intervals.isEmpty else { return 1 }
        var coverage = 0.0
        for interval in intervals {
            let value: Double
            if time >= interval.start, time <= interval.end {
                value = 1
            } else if time < interval.start {
                value = max(0, 1 - (interval.start - time) / ramp)
            } else {
                value = max(0, 1 - (time - interval.end) / ramp)
            }
            coverage = max(coverage, value)
        }
        let lowered = pow(10, amountDB / 20)
        return 1 - (1 - lowered) * coverage
    }

    /// Times where the factor changes slope (for the volume ramps).
    func breakpoints(_ intervals: [(start: Double, end: Double)]) -> [Double] {
        guard isEnabled else { return [] }
        return intervals.flatMap { [$0.start - ramp, $0.start, $0.end, $0.end + ramp] }
    }
}

/// Records narration from the default microphone into ~/Movies/VEdit/Voice-overs.
@MainActor
@Observable
final class VoiceOverRecorder {
    enum RecorderError: LocalizedError {
        case permissionDenied
        case cannotStart

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                "VEdit may not use the microphone. Allow it in System Settings › Privacy & Security › Microphone."
            case .cannotStart: "The recording could not be started. Is a microphone connected?"
            }
        }
    }

    /// Timeline seconds where the running recording belongs.
    private(set) var startTime: Double?
    /// Seconds recorded so far, and the input level (0...1) for the meter.
    private(set) var elapsed: Double = 0
    private(set) var level: Double = 0
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var meterTask: Task<Void, Never>?

    var isRecording: Bool { startTime != nil }

    static var directory: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VEdit/Voice-overs", isDirectory: true)
    }

    /// Starts recording a voice-over that will be placed at `time` (timeline seconds).
    func start(at time: Double) async throws {
        guard !isRecording else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw RecorderError.permissionDenied }
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false)
            .timeSeparator(.omitted))
        let url = Self.directory.appendingPathComponent("Voice-over \(stamp).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.record() else { throw RecorderError.cannotStart }
        self.recorder = recorder
        startTime = time
        elapsed = 0
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                self.elapsed = recorder.currentTime
                self.level = Double(pow(10, recorder.averagePower(forChannel: 0) / 20))
            }
        }
    }

    /// Stops recording: the file and where it belongs on the timeline, nil if nothing was recorded.
    func stop() -> (url: URL, start: Double)? {
        guard let recorder, let startTime else { return nil }
        meterTask?.cancel()
        meterTask = nil
        let recorded = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        self.startTime = nil
        level = 0
        guard recorded >= VoiceOver.minDuration else {
            try? FileManager.default.removeItem(at: recorder.url)
            return nil
        }
        return (recorder.url, startTime)
    }

    /// Stops and throws the recording away.
    func cancel() {
        guard let url = stop()?.url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
