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
    /// written without re-encoding (`ExportPreset.passthrough`).
    let isPassthroughCompatible: Bool

    func makePlayerItem() -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition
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

/// Joins clips end to end in project order. The largest clip defines the output size (smaller clips
/// are scaled up to fit); the first clip defines the frame rate.
@MainActor
enum SequenceBuilder {
    static func build(_ clips: [Clip]) async throws -> JoinedSequence {
        guard let first = clips.first else { throw SequenceBuildError.empty }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw SequenceBuildError.cannotCreateTrack }
        let audioTrack = clips.contains(where: \.hasAudio)
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil

        let renderSize = outputSize(for: clips)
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

        let videoComposition = AVVideoComposition(configuration: .init(
            frameDuration: Timecode.frameDuration(fps: first.frameRate),
            instructions: instructions.map { AVVideoCompositionInstruction(configuration: $0) },
            renderSize: renderSize
        ))

        return JoinedSequence(
            composition: composition,
            videoComposition: videoComposition,
            renderSize: renderSize,
            frameRate: first.frameRate,
            duration: cursor,
            isPassthroughCompatible: isPassthroughCompatible(clips)
        )
    }

    /// Display size of the largest clip by pixel area (the earliest one on a tie), rounded to even
    /// dimensions as encoders require.
    static func outputSize(for clips: [Clip]) -> CGSize {
        let largest = clips.reduce(CGSize.zero) { best, clip in
            clip.naturalSize.width * clip.naturalSize.height > best.width * best.height ? clip.naturalSize : best
        }
        return evenSize(largest)
    }

    /// Clips can be joined without re-encoding when codec, encoded size and orientation all match.
    static func isPassthroughCompatible(_ clips: [Clip]) -> Bool {
        guard let first = clips.first else { return false }
        return clips.allSatisfy {
            $0.videoCodec == first.videoCodec
                && $0.trackSize == first.trackSize
                && $0.preferredTransform == first.preferredTransform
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

    /// Encoders require even dimensions.
    private static func evenSize(_ size: CGSize) -> CGSize {
        CGSize(width: (size.width / 2).rounded() * 2, height: (size.height / 2).rounded() * 2)
    }
}
