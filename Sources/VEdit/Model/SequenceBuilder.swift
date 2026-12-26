import AVFoundation

/// The clips of a project joined into one timeline, ready for playback or export.
@MainActor
struct JoinedSequence {
    let composition: AVComposition
    /// Scales and centers every clip into `renderSize` (letterboxing where aspect ratios differ).
    let videoComposition: AVVideoComposition
    let renderSize: CGSize
    let frameRate: Double
    let duration: CMTime
    /// True when all clips share codec, encoded size and orientation, so the joined video can be
    /// written without re-encoding (`ExportPreset.passthrough`). Audio changes are checked separately.
    let isPassthroughCompatible: Bool
    /// Composition track holding the clips' sound, if any clip has audio.
    let clipAudioTrackID: CMPersistentTrackID?
    /// Composition track holding the music, and the part of the timeline it covers.
    let musicTrackID: CMPersistentTrackID?
    let musicCoverage: CMTimeRange?

    func makePlayerItem(audioMix: AVAudioMix?) -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition
        item.audioMix = audioMix
        return item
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

/// Joins clips end to end in project order, rendered at `format` (by default the largest clip's
/// size and frame rate). Clips are scaled to fit and letterboxed where aspect ratios differ.
@MainActor
enum SequenceBuilder {
    static func build(_ clips: [Clip], music: MusicTrack? = nil, format: OutputFormat? = nil) async throws -> JoinedSequence {
        guard !clips.isEmpty else { throw SequenceBuildError.empty }
        let format = format ?? OutputFormat.automatic(for: clips)

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw SequenceBuildError.cannotCreateTrack }
        let audioTrack = clips.contains(where: \.hasAudio)
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil

        let renderSize = format.size.cgSize
        var instructions: [AVVideoCompositionInstruction.Configuration] = []
        var cursor = CMTime.zero

        for clip in clips {
            let range = clip.sourceRange
            guard let sourceVideo = try await clip.asset.loadTracks(withMediaType: .video).first else {
                throw ClipLoadError.noVideoTrack
            }
            try videoTrack.insertTimeRange(range, of: sourceVideo, at: cursor)
            if let audioTrack, let sourceAudio = try await clip.asset.loadTracks(withMediaType: .audio).first {
                try audioTrack.insertTimeRange(range, of: sourceAudio, at: cursor)
            }

            var layer = AVVideoCompositionLayerInstruction.Configuration(trackID: videoTrack.trackID)
            layer.setTransform(fitTransform(for: clip, into: renderSize), at: cursor)
            var instruction = AVVideoCompositionInstruction.Configuration()
            instruction.timeRange = CMTimeRange(start: cursor, duration: range.duration)
            instruction.layerInstructions = [AVVideoCompositionLayerInstruction(configuration: layer)]
            instructions.append(instruction)

            cursor = cursor + range.duration
        }

        // Music: from 0:00, cut at the end of the video, optionally repeated to fill it.
        var musicTrackID: CMPersistentTrackID?
        var musicCoverage: CMTimeRange?
        if let music, let sourceAudio = try await music.asset.loadTracks(withMediaType: .audio).first,
           let musicTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            var position = CMTime.zero
            repeat {
                let length = min(music.duration, cursor - position)
                guard length > .zero else { break }
                try musicTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceAudio, at: position)
                position = position + length
            } while music.loops && position < cursor
            musicTrackID = musicTrack.trackID
            musicCoverage = CMTimeRange(start: .zero, end: position)
        }

        let videoComposition = AVVideoComposition(configuration: .init(
            frameDuration: Timecode.frameDuration(fps: format.frameRate),
            instructions: instructions.map { AVVideoCompositionInstruction(configuration: $0) },
            renderSize: renderSize
        ))

        return JoinedSequence(
            composition: composition,
            videoComposition: videoComposition,
            renderSize: renderSize,
            frameRate: format.frameRate,
            duration: cursor,
            isPassthroughCompatible: isPassthroughCompatible(clips, format: format),
            clipAudioTrackID: audioTrack?.trackID,
            musicTrackID: musicTrackID,
            musicCoverage: musicCoverage
        )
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

    /// Applies the clip's orientation, then scales it to fit `renderSize` and centers it.
    static func fitTransform(for clip: Clip, into renderSize: CGSize) -> CGAffineTransform {
        let oriented = clip.preferredTransform
        let bounds = CGRect(origin: .zero, size: clip.trackSize).applying(oriented)
        // Move the oriented frame back to the origin (rotation can push it into negative space).
        let normalized = oriented.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let scale = min(renderSize.width / bounds.width, renderSize.height / bounds.height)
        let offsetX = (renderSize.width - bounds.width * scale) / 2
        let offsetY = (renderSize.height - bounds.height * scale) / 2
        return normalized
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: offsetX, y: offsetY))
    }
}
