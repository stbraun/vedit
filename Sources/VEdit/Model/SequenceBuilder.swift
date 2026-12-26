import AVFoundation

/// The project joined into one timeline, ready for playback or export.
@MainActor
struct JoinedSequence {
    /// Where one clip's media sits in the composition.
    struct Placement {
        let clipID: Clip.ID
        let videoTrackID: CMPersistentTrackID
        let audioTrackID: CMPersistentTrackID?
        let segment: TimelineSegment
    }

    /// Where an overlay's media sits in the composition (each overlay has its own tracks).
    struct OverlayPlacement {
        let overlayID: Overlay.ID
        let videoTrackID: CMPersistentTrackID
        let audioTrackID: CMPersistentTrackID?
        /// Its time on the timeline, cut off at the end of the main video.
        let timeRange: CMTimeRange
    }

    /// Where a voice-over sits in the composition (each has its own audio track).
    struct VoiceOverPlacement {
        let voiceOverID: VoiceOver.ID
        let audioTrackID: CMPersistentTrackID
        /// Its time on the timeline, cut off at the end of the main video.
        let timeRange: CMTimeRange
    }

    let composition: AVComposition
    /// Renders every frame through `VideoCompositor` (processing, transitions, titles).
    let videoComposition: AVVideoComposition
    let renderSize: CGSize
    let frameRate: Double
    let duration: CMTime
    /// True when all clips share codec, encoded size and orientation, so the joined video can be
    /// written without re-encoding (`ExportPreset.passthrough`). Picture and audio changes are
    /// checked separately.
    let isPassthroughCompatible: Bool
    let placements: [Placement]
    /// Composition track holding the music, and the part of the timeline it covers.
    let musicTrackID: CMPersistentTrackID?
    let musicCoverage: CMTimeRange?
    var overlayPlacements: [OverlayPlacement] = []
    var voiceOverPlacements: [VoiceOverPlacement] = []

    func makePlayerItem(audioMix: AVAudioMix?) -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition
        item.audioMix = audioMix
        item.audioTimePitchAlgorithm = .spectral
        return item
    }

    /// The same sequence with new picture settings and titles (no change to timing or tracks).
    func withVideoComposition(for project: ProjectSnapshot) -> JoinedSequence {
        let updated = SequenceBuilder.makeVideoComposition(placements: placements, overlays: overlayPlacements,
                                                           project: project, renderSize: renderSize, frameRate: frameRate)
        return JoinedSequence(composition: composition, videoComposition: updated, renderSize: renderSize,
                              frameRate: frameRate, duration: duration, isPassthroughCompatible: isPassthroughCompatible,
                              placements: placements, musicTrackID: musicTrackID, musicCoverage: musicCoverage,
                              overlayPlacements: overlayPlacements, voiceOverPlacements: voiceOverPlacements)
    }
}

enum SequenceBuildError: LocalizedError {
    case empty
    case cannotCreateTrack

    var errorDescription: String? {
        switch self {
        case .empty: "There are no clips to join."
        case .cannotCreateTrack: "Could not create the joined video track."
        }
    }
}

/// Joins clips in project order, rendered at `format` (by default the largest clip's size and
/// frame rate). With transitions, clips alternate between two video (and audio) tracks so that
/// neighbours can overlap; speed changes scale each clip's time range.
@MainActor
enum SequenceBuilder {
    static func build(_ project: ProjectSnapshot, format: OutputFormat? = nil) async throws -> JoinedSequence {
        let clips = project.clips
        guard !clips.isEmpty else { throw SequenceBuildError.empty }
        let format = format ?? OutputFormat.automatic(for: clips)
        let segments = TimelineLayout.segments(clips)

        let composition = AVMutableComposition()
        func addTrack(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
            guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw SequenceBuildError.cannotCreateTrack }
            return track
        }
        // A second (B) track only when clips overlap in a transition: an exported movie should
        // have one video and one audio track, or players and editors see only the first part.
        let needsSecondTrack = segments.contains { $0.overlapOut > .zero }
        let videoTracks = try [addTrack(.video)] + (needsSecondTrack ? [addTrack(.video)] : [])
        let hasAudio = clips.contains(where: \.playsAudio)
        let audioTracks = hasAudio ? try [addTrack(.audio)] + (needsSecondTrack ? [addTrack(.audio)] : []) : []

        var placements: [JoinedSequence.Placement] = []
        for segment in segments {
            let clip = segment.clip
            let lane = segment.index % videoTracks.count
            guard let sourceVideo = try await clip.asset.loadTracks(withMediaType: .video).first else {
                throw ClipLoadError.noVideoTrack
            }
            try insert(clip, from: sourceVideo, into: videoTracks[lane], at: segment.start)

            var audioTrackID: CMPersistentTrackID?
            if hasAudio, clip.playsAudio, let sourceAudio = try await clip.asset.loadTracks(withMediaType: .audio).first {
                let track = audioTracks[lane % audioTracks.count]
                if segment.hasSplitEdit {
                    try insertSound(of: segment, from: sourceAudio, into: track)
                } else {
                    try insert(clip, from: sourceAudio, into: track, at: segment.start)
                }
                audioTrackID = track.trackID
            }
            placements.append(.init(clipID: clip.id, videoTrackID: videoTracks[lane].trackID,
                                    audioTrackID: audioTrackID, segment: segment))
        }
        let duration = segments.last?.end ?? .zero

        // Music: from 0:00, cut at the end of the video, optionally repeated to fill it.
        var musicTrackID: CMPersistentTrackID?
        var musicCoverage: CMTimeRange?
        if let music = project.music, let sourceAudio = try await music.asset.loadTracks(withMediaType: .audio).first {
            let musicTrack = try addTrack(.audio)
            var position = CMTime.zero
            repeat {
                let length = min(music.duration, duration - position)
                guard length > .zero else { break }
                try musicTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceAudio, at: position)
                position = position + length
            } while music.loops && position < duration
            musicTrackID = musicTrack.trackID
            musicCoverage = CMTimeRange(start: .zero, end: position)
        }

        // Overlays: one video (and audio) track each, cut off where the main video ends.
        var overlayPlacements: [JoinedSequence.OverlayPlacement] = []
        for overlay in project.overlays {
            let start = Timecode.time(seconds: overlay.start)
            guard start < duration, let sourceVideo = try await overlay.clip.asset.loadTracks(withMediaType: .video).first
            else { continue }
            var range = overlay.clip.sourceRange
            range.duration = min(range.duration, duration - start)
            guard range.duration > .zero else { continue }
            func place(_ source: AVAssetTrack, in track: AVMutableCompositionTrack) throws {
                if start > .zero { track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: start)) }
                try track.insertTimeRange(range, of: source, at: start)
            }
            let videoTrack = try addTrack(.video)
            try place(sourceVideo, in: videoTrack)
            var audioTrackID: CMPersistentTrackID?
            // Added even when muted, so that turning the sound on only changes the audio mix.
            if overlay.clip.hasAudio, let sourceAudio = try await overlay.clip.asset.loadTracks(withMediaType: .audio).first {
                let audioTrack = try addTrack(.audio)
                try place(sourceAudio, in: audioTrack)
                audioTrackID = audioTrack.trackID
            }
            overlayPlacements.append(.init(overlayID: overlay.id, videoTrackID: videoTrack.trackID, audioTrackID: audioTrackID,
                                           timeRange: CMTimeRange(start: start, duration: range.duration)))
        }

        // Voice-overs: one audio track each, cut off where the main video ends.
        var voiceOverPlacements: [JoinedSequence.VoiceOverPlacement] = []
        for voiceOver in project.voiceOvers {
            let start = Timecode.time(seconds: voiceOver.start)
            guard start < duration, let source = try await voiceOver.asset.loadTracks(withMediaType: .audio).first
            else { continue }
            var range = voiceOver.sourceRange
            range.duration = min(range.duration, duration - start)
            guard range.duration > .zero else { continue }
            let track = try addTrack(.audio)
            if start > .zero { track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: start)) }
            try track.insertTimeRange(range, of: source, at: start)
            voiceOverPlacements.append(.init(voiceOverID: voiceOver.id, audioTrackID: track.trackID,
                                             timeRange: CMTimeRange(start: start, duration: range.duration)))
        }

        let renderSize = format.size.cgSize
        return JoinedSequence(
            composition: composition,
            videoComposition: makeVideoComposition(placements: placements, overlays: overlayPlacements, project: project,
                                                   renderSize: renderSize, frameRate: format.frameRate),
            renderSize: renderSize,
            frameRate: format.frameRate,
            duration: duration,
            isPassthroughCompatible: isPassthroughCompatible(clips, format: format),
            placements: placements,
            musicTrackID: musicTrackID,
            musicCoverage: musicCoverage,
            overlayPlacements: overlayPlacements,
            voiceOverPlacements: voiceOverPlacements
        )
    }

    static func build(_ clips: [Clip], music: MusicTrack? = nil, format: OutputFormat? = nil) async throws -> JoinedSequence {
        try await build(ProjectSnapshot(clips: clips, music: music), format: format)
    }

    /// Inserts the clip's used range at `time`, padding the track with an empty edit if needed,
    /// and scales it to the clip's length on the timeline (its speed, or a freeze frame's duration).
    private static func insert(_ clip: Clip, from source: AVAssetTrack, into track: AVMutableCompositionTrack,
                               at time: CMTime) throws {
        let trackEnd = track.timeRange.end.isNumeric ? track.timeRange.end : .zero
        if time > trackEnd {
            track.insertEmptyTimeRange(CMTimeRange(start: trackEnd, end: time))
        }
        if let ramp = clip.speedRamp, !clip.isFreezeFrame {
            // Short pieces of constant speed, each scaled to its exact length on the ramp.
            let range = clip.sourceRange, duration = range.duration.seconds
            let pieces = ramp.pieces(sourceDuration: duration, frameDuration: clip.frameDuration.seconds)
            let end = time + clip.timelineDuration
            var cursor = time, sourceCursor = range.start
            for (index, piece) in pieces.enumerated() {
                let last = index == pieces.count - 1
                let sourceEnd = last ? range.end : range.start + Timecode.time(seconds: piece.to * duration)
                let sourcePiece = CMTimeRange(start: sourceCursor, end: sourceEnd)
                guard sourcePiece.duration > .zero else { continue }
                let timelineEnd = last ? end
                    : time + Timecode.time(seconds: ramp.timelineOffset(atSourceFraction: piece.to, duration: duration))
                try track.insertTimeRange(sourcePiece, of: source, at: cursor)
                let length = timelineEnd - cursor
                if length > .zero, length != sourcePiece.duration {
                    track.scaleTimeRange(CMTimeRange(start: cursor, duration: sourcePiece.duration), toDuration: length)
                }
                cursor = cursor + (length > .zero ? length : sourcePiece.duration)
                sourceCursor = sourceEnd
            }
            return
        }
        try track.insertTimeRange(clip.sourceRange, of: source, at: time)
        if clip.timelineDuration != clip.usedDuration {
            track.scaleTimeRange(CMTimeRange(start: time, duration: clip.usedDuration), toDuration: clip.timelineDuration)
        }
    }

    /// A clip's sound with a split edit: it starts and ends where `segment.audioRange` says,
    /// taking the media before or after the clip's used range (constant speed only).
    private static func insertSound(of segment: TimelineSegment, from source: AVAssetTrack,
                                    into track: AVMutableCompositionTrack) throws {
        let clip = segment.clip
        let timeline = segment.audioRange
        guard timeline.duration > .zero else { return }
        let trackEnd = track.timeRange.end.isNumeric ? track.timeRange.end : .zero
        // Neighbouring sound ranges meet exactly; never insert into what is already there.
        let at = max(timeline.start, trackEnd)
        if at > trackEnd { track.insertEmptyTimeRange(CMTimeRange(start: trackEnd, end: at)) }
        let skipped = (at - timeline.start).seconds
        let rate = clip.rate
        let sourceStart = max(clip.sourceRange.start.seconds + (segment.audioStartDelta + skipped) * rate, 0)
        let sourceEnd = min(clip.sourceRange.end.seconds + segment.audioEndDelta * rate, clip.duration.seconds)
        let range = CMTimeRange(start: Timecode.time(seconds: sourceStart), end: Timecode.time(seconds: sourceEnd))
        guard range.duration > .zero else { return }
        try track.insertTimeRange(range, of: source, at: at)
        let length = timeline.end - at
        if length > .zero, length != range.duration {
            track.scaleTimeRange(CMTimeRange(start: at, duration: range.duration), toDuration: length)
        }
    }

    /// One instruction per time slice: a clip alone, or two clips blending in a transition.
    static func makeVideoComposition(placements: [JoinedSequence.Placement], overlays: [JoinedSequence.OverlayPlacement] = [],
                                     project: ProjectSnapshot, renderSize: CGSize, frameRate: Double) -> AVVideoComposition {
        let overlayLayers: [(range: CMTimeRange, layer: CompositionInstruction.OverlayLayer)] = overlays.compactMap { placement in
            guard let overlay = project.overlays.first(where: { $0.id == placement.overlayID }) else { return nil }
            return (placement.timeRange, .init(trackID: placement.videoTrackID, overlay: OverlayRender(
                sourceTransform: overlay.clip.preferredTransform, video: overlay.clip.video, layout: overlay.layout,
                start: placement.timeRange.start.seconds, duration: placement.timeRange.duration.seconds,
                sourceStart: overlay.clip.mediaRange.lowerBound)))
        }
        /// The overlays visible somewhere in `range`.
        func overlaysIn(_ range: CMTimeRange) -> [CompositionInstruction.OverlayLayer] {
            overlayLayers.filter { $0.range.intersection(range).duration > .zero }.map(\.layer)
        }

        func layer(_ placement: JoinedSequence.Placement) -> CompositionInstruction.Layer {
            let segment = placement.segment
            let clip = project.clips.first { $0.id == placement.clipID } ?? segment.clip
            return .init(trackID: placement.videoTrackID, clip: ClipRender(
                sourceTransform: clip.preferredTransform, video: clip.video,
                timelineStart: segment.start.seconds, timelineDuration: segment.duration.seconds,
                clock: clip.sourceClock(timelineStart: segment.start.seconds)))
        }

        var instructions: [CompositionInstruction] = []
        for (index, placement) in placements.enumerated() {
            let segment = placement.segment
            let soloStart = segment.start + segment.overlapIn
            let soloEnd = segment.end - segment.overlapOut
            if soloEnd > soloStart {
                instructions.append(CompositionInstruction(
                    timeRange: CMTimeRange(start: soloStart, end: soloEnd), layers: [layer(placement)],
                    transition: nil, overlays: overlaysIn(CMTimeRange(start: soloStart, end: soloEnd)),
                    titles: project.renderedTitles))
            }
            if segment.overlapOut > .zero, index + 1 < placements.count {
                let next = placements[index + 1]
                let range = CMTimeRange(start: soloEnd, end: segment.end)
                instructions.append(CompositionInstruction(
                    timeRange: range, layers: [layer(placement), layer(next)],
                    transition: .init(kind: segment.clip.transition?.kind ?? .crossDissolve,
                                      start: range.start.seconds, duration: range.duration.seconds),
                    overlays: overlaysIn(range), titles: project.renderedTitles))
            }
        }

        var configuration = AVVideoComposition.Configuration()
        configuration.customVideoCompositorClass = VideoCompositor.self
        configuration.frameDuration = Timecode.frameDuration(fps: frameRate)
        configuration.renderSize = renderSize
        configuration.instructions = instructions
        // The compositor renders Rec. 709; declaring it keeps colours unchanged end to end.
        configuration.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        configuration.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        configuration.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return AVVideoComposition(configuration: configuration)
    }

    /// Clips can be joined without re-encoding when codec, encoded size, orientation and frame rate
    /// all match, and `format` asks for exactly that size and frame rate.
    static func isPassthroughCompatible(_ clips: [Clip], format: OutputFormat) -> Bool {
        guard let first = clips.first,
              OutputSize(first.naturalSize) == format.size,
              OutputFormat.normalized(first.frameRate) == OutputFormat.normalized(format.frameRate)
        else { return false }
        return clips.allSatisfy {
            $0.videoCodec == first.videoCodec
                && $0.trackSize == first.trackSize
                && $0.preferredTransform == first.preferredTransform
                && OutputFormat.normalized($0.frameRate) == OutputFormat.normalized(first.frameRate)
        }
    }
}
