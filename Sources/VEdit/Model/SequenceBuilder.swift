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

    func makePlayerItem(audioMix: AVAudioMix?) -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition
        item.audioMix = audioMix
        item.audioTimePitchAlgorithm = .spectral
        return item
    }

    /// The same sequence with new picture settings and titles (no change to timing or tracks).
    func withVideoComposition(for project: ProjectSnapshot) -> JoinedSequence {
        let updated = SequenceBuilder.makeVideoComposition(placements: placements, project: project,
                                                           renderSize: renderSize, frameRate: frameRate)
        return JoinedSequence(composition: composition, videoComposition: updated, renderSize: renderSize,
                              frameRate: frameRate, duration: duration, isPassthroughCompatible: isPassthroughCompatible,
                              placements: placements, musicTrackID: musicTrackID, musicCoverage: musicCoverage)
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
/// frame rate). Clips alternate between two video (and audio) tracks so that neighbours can
/// overlap during transitions; speed changes scale each clip's time range.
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
        let needsSecondTrack = clips.count > 1
        let videoTracks = try [addTrack(.video)] + (needsSecondTrack ? [addTrack(.video)] : [])
        let hasAudio = clips.contains(where: \.hasAudio)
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
            if hasAudio, let sourceAudio = try await clip.asset.loadTracks(withMediaType: .audio).first {
                let track = audioTracks[lane % audioTracks.count]
                try insert(clip, from: sourceAudio, into: track, at: segment.start)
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

        let renderSize = format.size.cgSize
        return JoinedSequence(
            composition: composition,
            videoComposition: makeVideoComposition(placements: placements, project: project,
                                                   renderSize: renderSize, frameRate: format.frameRate),
            renderSize: renderSize,
            frameRate: format.frameRate,
            duration: duration,
            isPassthroughCompatible: isPassthroughCompatible(clips, format: format),
            placements: placements,
            musicTrackID: musicTrackID,
            musicCoverage: musicCoverage
        )
    }

    static func build(_ clips: [Clip], music: MusicTrack? = nil, format: OutputFormat? = nil) async throws -> JoinedSequence {
        try await build(ProjectSnapshot(clips: clips, music: music), format: format)
    }

    /// Inserts the clip's used range at `time`, padding the track with an empty edit if needed,
    /// and scales it to the clip's speed.
    private static func insert(_ clip: Clip, from source: AVAssetTrack, into track: AVMutableCompositionTrack,
                               at time: CMTime) throws {
        let trackEnd = track.timeRange.end.isNumeric ? track.timeRange.end : .zero
        if time > trackEnd {
            track.insertEmptyTimeRange(CMTimeRange(start: trackEnd, end: time))
        }
        try track.insertTimeRange(clip.sourceRange, of: source, at: time)
        if clip.speed != 1 {
            track.scaleTimeRange(CMTimeRange(start: time, duration: clip.usedDuration), toDuration: clip.timelineDuration)
        }
    }

    /// One instruction per time slice: a clip alone, or two clips blending in a transition.
    static func makeVideoComposition(placements: [JoinedSequence.Placement], project: ProjectSnapshot,
                                     renderSize: CGSize, frameRate: Double) -> AVVideoComposition {
        func layer(_ placement: JoinedSequence.Placement) -> CompositionInstruction.Layer {
            let segment = placement.segment
            let clip = project.clips.first { $0.id == placement.clipID } ?? segment.clip
            return .init(trackID: placement.videoTrackID, clip: ClipRender(
                sourceTransform: clip.preferredTransform, video: clip.video,
                timelineStart: segment.start.seconds, timelineDuration: segment.duration.seconds))
        }

        var instructions: [CompositionInstruction] = []
        for (index, placement) in placements.enumerated() {
            let segment = placement.segment
            let soloStart = segment.start + segment.overlapIn
            let soloEnd = segment.end - segment.overlapOut
            if soloEnd > soloStart {
                instructions.append(CompositionInstruction(
                    timeRange: CMTimeRange(start: soloStart, end: soloEnd), layers: [layer(placement)],
                    transition: nil, titles: project.titles))
            }
            if segment.overlapOut > .zero, index + 1 < placements.count {
                let next = placements[index + 1]
                let range = CMTimeRange(start: soloEnd, end: segment.end)
                instructions.append(CompositionInstruction(
                    timeRange: range, layers: [layer(placement), layer(next)],
                    transition: .init(kind: segment.clip.transition?.kind ?? .crossDissolve,
                                      start: range.start.seconds, duration: range.duration.seconds),
                    titles: project.titles))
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
