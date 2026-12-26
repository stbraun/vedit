import AVFoundation
import Observation

/// Generates the thumbnail strip for one clip in the background. Results are cached per request
/// (tile count, size and source range), so zooming back to an earlier level is instant.
@MainActor
@Observable
final class ThumbnailGenerator {
    struct Request: Hashable {
        /// The media the thumbnails come from (a clip's reversed copy differs from its source).
        let media: URL
        let count: Int
        let tileWidth: Double
        let tileHeight: Double
        /// The used part of the source, in seconds.
        let rangeStart: Double
        let rangeDuration: Double
    }

    private(set) var images: [Int: CGImage] = [:]
    private(set) var current: Request?

    @ObservationIgnored private var cache: [Request: [Int: CGImage]] = [:]

    /// Fills `images` for `request`. Cancelling the calling task stops generation.
    func generate(_ request: Request, asset: AVAsset) async {
        current = request
        images = cache[request] ?? [:]
        if images.count == request.count { return }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: request.tileWidth * 2, height: request.tileHeight * 2)
        let interval = request.rangeDuration / Double(max(request.count, 1))
        let tolerance = CMTime(seconds: max(interval / 2, 0.01), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let lastUsable = request.rangeStart + max(request.rangeDuration - 0.01, 0)
        var indexForTime: [CMTime: Int] = [:]
        var times: [CMTime] = []
        for index in 0..<request.count where images[index] == nil {
            let seconds = min(request.rangeStart + (Double(index) + 0.5) * interval, lastUsable)
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if indexForTime[time] == nil {
                indexForTime[time] = index
                times.append(time)
            }
        }

        for await result in generator.images(for: times) {
            // Stop on cancellation or when a newer request replaced this one.
            if Task.isCancelled || current != request { break }
            guard let index = indexForTime[result.requestedTime], let image = try? result.image else { continue }
            images[index] = image
            cache[request, default: [:]][index] = image
        }
    }
}
