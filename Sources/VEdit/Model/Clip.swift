import AVFoundation
import UniformTypeIdentifiers

enum ClipLoadError: LocalizedError, Equatable {
    case unsupportedFormat(String)
    case notPlayable
    case noVideoTrack

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            "Unsupported file type “.\(ext)”. Use movies (.mov, .mp4, .m4v) or images (PNG, JPEG, HEIC, TIFF…)."
        case .notPlayable:
            "The file can't be played. It may be damaged or use an unsupported codec."
        case .noVideoTrack:
            "The file contains no video track."
        }
    }
}

/// A source video (or still image) placed in the project. `sourceRange` is the part of the source
/// that is used. A still image is edited through a generated movie (`StillImage`): `url` is the
/// image, `asset` the movie.
///
/// A reversed clip plays a generated reversed copy of its movie (`ReversedMovie`); `sourceRange`
/// is then measured in that copy's time (0 = the original's end), so trimming and splitting work
/// unchanged. A freeze frame shows one frame of its source (`sourceRange`) for `freezeDuration`.
struct Clip: Identifiable {
    var id = UUID()
    let url: URL
    /// The media as loaded (for a still image, its generated movie).
    let sourceAsset: AVURLAsset
    /// The reversed copy, while the clip plays backwards.
    var reversedAsset: AVURLAsset?
    /// Whether the clip shows a still image (no audio; any length up to `StillImage.movieDuration`).
    var isStill = false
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
    /// Seconds a freeze frame is shown; `nil` for a normal clip.
    var freezeDuration: Double?
    /// Speed changing within the clip; replaces `speed` while set.
    var speedRamp: SpeedRamp?
    /// Split edit at the cut to the next clip, in timeline seconds: > 0 lets this clip's sound go on
    /// under the next clip (L-cut), < 0 starts the next clip's sound early (J-cut). The other
    /// clip's sound gives way by the same amount.
    var audioCutOffset: Double?

    static let freezeRange: ClosedRange<Double> = 0.2...60
    /// Seconds a photo can be given on the timeline (see `EditorProject.setPhotoLength`).
    static let photoLengthRange: ClosedRange<Double> = 0.2...StillImage.movieDuration.seconds

    var name: String { url.lastPathComponent }
    /// The media played: the reversed copy or the source.
    var asset: AVURLAsset { reversedAsset ?? sourceAsset }
    var isReversed: Bool { reversedAsset != nil }
    var isFreezeFrame: Bool { freezeDuration != nil }
    /// A still image or a freeze frame: one picture for the whole clip.
    var showsSinglePicture: Bool { isStill || isFreezeFrame }
    /// A still image whose length is set by trimming (not one held as a freeze frame).
    var isPhoto: Bool { isStill && !isFreezeFrame }
    /// Whether the clip's sound is played (reversed clips and freeze frames are silent).
    var playsAudio: Bool { hasAudio && !isReversed && !isFreezeFrame }
    /// Duration of the used part of the source.
    var usedDuration: CMTime { sourceRange.duration }
    /// Length on the timeline: the used part at the clip's speed, or a freeze frame's duration.
    var timelineDuration: CMTime {
        if let freezeDuration { return Timecode.time(seconds: freezeDuration) }
        // On the 600 000 timescale used for all timeline maths. (CMTimeMultiplyByFloat64 gives a
        // 1e9 timescale; with that, exporting two clips after a sped-up one never finished.)
        if let speedRamp { return Timecode.time(seconds: speedRamp.timelineDuration(forSource: usedDuration.seconds)) }
        return speed == 1 ? usedDuration : Timecode.time(seconds: usedDuration.seconds / speed)
    }
    /// Seconds of source played per second of timeline: the speed, its average over a ramp, or
    /// almost 0 for a freeze frame.
    var rate: Double {
        guard isFreezeFrame || speedRamp != nil else { return speed }
        let timeline = timelineDuration.seconds
        return timeline > 0 ? usedDuration.seconds / timeline : 1
    }
    /// Whether the clip plays at another speed than normal (constant or ramped).
    var changesSpeed: Bool { speedRamp != nil || speed != 1 }

    /// Seconds of source (after `sourceRange.start`) shown `offset` timeline seconds into the clip.
    func sourceOffset(atTimelineOffset offset: Double) -> Double {
        guard let speedRamp, !isFreezeFrame else { return offset * rate }
        let duration = usedDuration.seconds
        return speedRamp.sourceFraction(atTimelineOffset: offset, duration: duration) * duration
    }

    /// Timeline seconds into the clip where `offset` seconds of source (after `sourceRange.start`) play.
    func timelineOffset(atSourceOffset offset: Double) -> Double {
        guard let speedRamp, !isFreezeFrame else { return offset / rate }
        let duration = usedDuration.seconds
        return speedRamp.timelineOffset(atSourceFraction: duration > 0 ? offset / duration : 0, duration: duration)
    }
    var aspectRatio: Double { naturalSize.height > 0 ? naturalSize.width / naturalSize.height : 16.0 / 9.0 }

    // MARK: Trimming

    var fullRange: CMTimeRange { CMTimeRange(start: .zero, duration: duration) }
    /// The range of a newly added clip: the whole movie, or the default length of an image.
    var defaultRange: CMTimeRange {
        isStill ? CMTimeRange(start: .zero, duration: StillImage.defaultDuration) : fullRange
    }
    var isTrimmed: Bool { !isFreezeFrame && sourceRange != defaultRange }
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

    static let movieTypes: [UTType] = [.quickTimeMovie, .mpeg4Movie, UTType("com.apple.m4v-video") ?? .mpeg4Movie]
    static let supportedTypes: [UTType] = movieTypes + [.image]

    static func isSupported(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return supportedTypes.contains { type.conforms(to: $0) }
    }

    static func load(from url: URL) async throws -> Clip {
        guard isSupported(url) else { throw ClipLoadError.unsupportedFormat(url.pathExtension) }
        let isStill = StillImage.isImage(url)
        let mediaURL = isStill ? try await StillImage.movie(for: url) : url

        let asset = AVURLAsset(url: mediaURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (duration, isPlayable) = try await asset.load(.duration, .isPlayable)
        guard isPlayable else { throw ClipLoadError.notPlayable }

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ClipLoadError.noVideoTrack
        }
        let (size, transform, fps, formats) = try await videoTrack.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
        let rotated = CGRect(origin: .zero, size: size).applying(transform).size
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty

        var clip = Clip(
            url: url,
            sourceAsset: asset,
            isStill: isStill,
            duration: duration,
            naturalSize: CGSize(width: abs(rotated.width), height: abs(rotated.height)),
            trackSize: size,
            preferredTransform: transform,
            videoCodec: formats.first.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0,
            // A still's movie has only two frames; edit it at a normal frame rate.
            frameRate: isStill ? StillImage.frameRate : (fps > 0 ? Double(fps) : 30),
            hasAudio: hasAudio,
            sourceRange: CMTimeRange(start: .zero, duration: duration)
        )
        clip.sourceRange = clip.defaultRange
        return clip
    }

    /// `range` of the source as a range of the reversed copy, and back (the mapping is its own inverse).
    func mirrored(_ range: CMTimeRange) -> CMTimeRange {
        CMTimeRange(start: max(duration - range.end, .zero), end: duration - range.start)
    }

    /// The clip playing backwards (`reversed` is the reversed copy of its movie) or forwards again
    /// (`nil`), showing the same part of the source.
    func reversing(with reversed: AVURLAsset?) -> Clip {
        var clip = self
        guard (reversed != nil) != isReversed else { return clip }
        clip.reversedAsset = reversed
        clip.sourceRange = mirrored(sourceRange)
        return clip
    }
}

/// Maps time on the timeline to time in a clip's original media, for the renderer (speed, ramps,
/// freeze frames and reversed copies included). Paths measured in the media (stabilization,
/// tracking, picture keyframes) are looked up with it.
struct SourceClock: Hashable, Sendable {
    /// Where the clip starts on the timeline, in seconds.
    var timelineStart: Double
    /// Start of the used range in the played asset (the reversed copy for a reversed clip).
    var sourceStart: Double
    var usedDuration: Double
    var rate: Double
    var ramp: SpeedRamp?
    var isFreeze: Bool
    /// The media's duration when a reversed copy is played (its time runs backwards).
    var reversedDuration: Double?

    /// Seconds into the original media shown at `time` (timeline seconds).
    func mediaTime(at time: Double) -> Double {
        let offset = max(time - timelineStart, 0)
        let played: Double
        if isFreeze {
            played = sourceStart
        } else if let ramp {
            played = sourceStart + ramp.sourceFraction(atTimelineOffset: offset, duration: usedDuration) * usedDuration
        } else {
            played = sourceStart + offset * rate
        }
        return reversedDuration.map { $0 - played } ?? played
    }
}

extension Clip {
    func sourceClock(timelineStart: Double) -> SourceClock {
        SourceClock(timelineStart: timelineStart, sourceStart: sourceRange.start.seconds,
                    usedDuration: usedDuration.seconds, rate: rate, ramp: isFreezeFrame ? nil : speedRamp,
                    isFreeze: isFreezeFrame, reversedDuration: isReversed ? duration.seconds : nil)
    }

    /// The used range in the original media (seconds), whichever way the clip plays.
    var mediaRange: ClosedRange<Double> {
        let start = sourceRange.start.seconds, end = sourceRange.end.seconds
        return isReversed ? (duration.seconds - end)...(duration.seconds - start) : start...end
    }
}
