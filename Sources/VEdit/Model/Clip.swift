import AVFoundation
import UniformTypeIdentifiers

enum ClipLoadError: LocalizedError, Equatable {
    case unsupportedFormat(String)
    case notPlayable
    case noVideoTrack

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            "Unsupported file type “.\(ext)”. Only QuickTime movies (.mov) are supported for now."
        case .notPlayable:
            "The file can't be played. It may be damaged or use an unsupported codec."
        case .noVideoTrack:
            "The file contains no video track."
        }
    }
}

/// A source video placed in the project. `sourceRange` is the part of the source that is used
/// (the whole file for now; trimming edits it later).
struct Clip: Identifiable {
    let id = UUID()
    let url: URL
    let asset: AVURLAsset
    let duration: CMTime
    /// Display size, with the track's rotation applied.
    let naturalSize: CGSize
    /// Encoded size and orientation of the video track (before `preferredTransform`).
    let trackSize: CGSize
    let preferredTransform: CGAffineTransform
    /// Codec of the video track, e.g. 'avc1'. Used to decide whether a lossless join is possible.
    let videoCodec: FourCharCode
    let frameRate: Double
    let hasAudio: Bool
    var sourceRange: CMTimeRange
    var audio = AudioSettings()
    var video = VideoSettings()
    /// Playback speed: 0.5 = half speed (twice as long on the timeline).
    var speed: Double = 1
    /// How this clip hands over to the next one; `nil` for a hard cut.
    var transition: Transition?

    var name: String { url.lastPathComponent }
    /// Duration of the used part of the source.
    var usedDuration: CMTime { sourceRange.duration }
    /// Length on the timeline: the used part at the clip's speed.
    var timelineDuration: CMTime {
        // On the 600 000 timescale used for all timeline maths. (CMTimeMultiplyByFloat64 gives a
        // 1e9 timescale; with that, exporting two clips after a sped-up one never finished.)
        speed == 1 ? usedDuration : Timecode.time(seconds: usedDuration.seconds / speed)
    }
    var aspectRatio: Double { naturalSize.height > 0 ? naturalSize.width / naturalSize.height : 16.0 / 9.0 }

    // MARK: Trimming

    var fullRange: CMTimeRange { CMTimeRange(start: .zero, duration: duration) }
    var isTrimmed: Bool { sourceRange != fullRange }
    var frameDuration: CMTime { Timecode.frameDuration(fps: frameRate) }

    /// `time` rounded to the nearest frame boundary of this clip.
    func snappedToFrame(_ time: CMTime) -> CMTime {
        Timecode.time(seconds: (time.seconds * frameRate).rounded() / frameRate)
    }

    /// `range` with a new start (snapped to a frame), keeping its end and at least one frame.
    func range(_ range: CMTimeRange, withStart start: CMTime) -> CMTimeRange {
        let end = range.end
        let newStart = max(.zero, min(snappedToFrame(start), end - frameDuration))
        return CMTimeRange(start: newStart, end: end)
    }

    /// `range` with a new end (snapped to a frame), keeping its start and at least one frame.
    func range(_ range: CMTimeRange, withEnd end: CMTime) -> CMTimeRange {
        let start = range.start
        let newEnd = min(duration, max(snappedToFrame(end), start + frameDuration))
        return CMTimeRange(start: start, end: newEnd)
    }

    static let supportedTypes: [UTType] = [.quickTimeMovie]

    static func isSupported(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return supportedTypes.contains { type.conforms(to: $0) }
    }

    static func load(from url: URL) async throws -> Clip {
        guard isSupported(url) else { throw ClipLoadError.unsupportedFormat(url.pathExtension) }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (duration, isPlayable) = try await asset.load(.duration, .isPlayable)
        guard isPlayable else { throw ClipLoadError.notPlayable }

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ClipLoadError.noVideoTrack
        }
        let (size, transform, fps, formats) = try await videoTrack.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
        let rotated = CGRect(origin: .zero, size: size).applying(transform).size
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty

        return Clip(
            url: url,
            asset: asset,
            duration: duration,
            naturalSize: CGSize(width: abs(rotated.width), height: abs(rotated.height)),
            trackSize: size,
            preferredTransform: transform,
            videoCodec: formats.first.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0,
            frameRate: fps > 0 ? Double(fps) : 30,
            hasAudio: hasAudio,
            sourceRange: CMTimeRange(start: .zero, duration: duration)
        )
    }
}
