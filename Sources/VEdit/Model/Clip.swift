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

    var name: String { url.lastPathComponent }
    /// Duration of the used part of the source.
    var usedDuration: CMTime { sourceRange.duration }
    var aspectRatio: Double { naturalSize.height > 0 ? naturalSize.width / naturalSize.height : 16.0 / 9.0 }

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
