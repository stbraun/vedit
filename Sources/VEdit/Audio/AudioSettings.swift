import AVFoundation
import UniformTypeIdentifiers

/// Level controls for one audio source (a clip's sound or the music track).
struct AudioSettings: Equatable, Codable {
    /// Gain in dB on top of normalization.
    var gainDB: Double = 0
    var isMuted = false
    /// Fade durations in seconds. Clamped to half the source's used duration when applied.
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /// EQ, noise reduction and compression (missing in projects from before 0.3).
    var cleanup: AudioCleanup?
    /// The volume line: extra gain at moments of the media (added in 0.4).
    var volumeKeyframes: [VolumeKeyframe]?

    static let gainRange: ClosedRange<Double> = -30...12
    static let maxFade: Double = 10

    var isNeutral: Bool { self == AudioSettings() }
}

/// Loudness normalization for the whole project (EBU R128 integrated loudness).
struct Normalization: Equatable, Codable {
    var isEnabled = false
    var targetLUFS: Double = -16

    struct Target: Identifiable {
        let lufs: Double
        let label: String
        var id: Double { lufs }
    }

    static let targets: [Target] = [
        Target(lufs: -14, label: "-14 LUFS (streaming: YouTube, Spotify)"),
        Target(lufs: -16, label: "-16 LUFS (online video, podcasts)"),
        Target(lufs: -23, label: "-23 LUFS (broadcast, EBU R128)"),
    ]

    /// Normalization never pushes sample peaks above this level.
    static let peakCeilingDBFS = -1.0
    /// Upper limit of the boost, so near-silent sources aren't amplified into noise.
    static let maxBoostDB = 24.0
}

/// A separate audio file under the whole video, starting at 0:00 and cut at the video's end.
struct MusicTrack: Identifiable {
    let id = UUID()
    let url: URL
    let asset: AVURLAsset
    let duration: CMTime
    var audio = AudioSettings(gainDB: -12, fadeIn: 1, fadeOut: 2)
    /// Repeat the music until the video ends.
    var loops = false

    var name: String { url.lastPathComponent }

    /// Audio files, and movies whose sound is used.
    static let supportedTypes: [UTType] = [.audio, .movie]

    static func load(from url: URL) async throws -> MusicTrack {
        guard let type = UTType(filenameExtension: url.pathExtension),
              supportedTypes.contains(where: { type.conforms(to: $0) })
        else { throw ClipLoadError.unsupportedFormat(url.pathExtension) }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw MusicLoadError.noAudioTrack }
        guard duration.seconds > 0 else { throw ClipLoadError.notPlayable }
        return MusicTrack(url: url, asset: asset, duration: duration)
    }
}

enum MusicLoadError: LocalizedError {
    case noAudioTrack
    var errorDescription: String? { "The file contains no audio track." }
}

/// The resulting level of an audio source: user gain plus normalization, as dB and linear factor.
enum AudioLevels {
    /// Gain (dB) that brings `range` of an analyzed source to the normalization target, limited
    /// so peaks stay below the ceiling. 0 when normalization is off or the source is silent.
    static func normalizationGainDB(_ analysis: AudioAnalysis?, range: CMTimeRange, normalization: Normalization) -> Double {
        guard normalization.isEnabled, let analysis,
              let loudness = analysis.integratedLoudness(from: range.start.seconds, to: range.end.seconds)
        else { return 0 }
        var gain = min(normalization.targetLUFS - loudness, Normalization.maxBoostDB)
        let peak = analysis.samplePeak(from: range.start.seconds, to: range.end.seconds)
        if peak > 0 {
            gain = min(gain, Normalization.peakCeilingDBFS - 20 * log10(Double(peak)))
        }
        return gain
    }

    /// Total gain in dB (user gain + normalization), or `nil` when muted.
    static func totalGainDB(_ settings: AudioSettings, normalizationDB: Double) -> Double? {
        settings.isMuted ? nil : settings.gainDB + normalizationDB
    }

    static func linear(_ db: Double?) -> Float {
        guard let db else { return 0 }
        return Float(pow(10, db / 20))
    }

    /// Fade durations clamped so fade-in and fade-out together fit into `duration`.
    static func fades(_ settings: AudioSettings, duration: Double) -> (fadeIn: Double, fadeOut: Double) {
        let half = max(duration / 2, 0)
        return (min(max(settings.fadeIn, 0), half), min(max(settings.fadeOut, 0), half))
    }

    /// Relative level (0...1) of the fade envelope at `time` seconds into a source of `duration`.
    static func fadeEnvelope(at time: Double, duration: Double, settings: AudioSettings) -> Double {
        let (fadeIn, fadeOut) = fades(settings, duration: duration)
        var level = 1.0
        if fadeIn > 0, time < fadeIn { level = min(level, max(time, 0) / fadeIn) }
        if fadeOut > 0, time > duration - fadeOut { level = min(level, max(duration - time, 0) / fadeOut) }
        return level
    }
}
