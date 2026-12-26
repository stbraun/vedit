import AVFoundation
import Observation

/// Generates the thumbnail strip for a clip in the background and caches results
/// per (clip, tile count), so zooming back to an earlier level is instant.
@MainActor
@Observable
final class ThumbnailGenerator {
    struct Request: Equatable {
        let clipID: Clip.ID
        let count: Int
        let tileSize: CGSize
    }

    private(set) var images: [Int: CGImage] = [:]
    private(set) var current: Request?

    @ObservationIgnored private var cache: [Request: [Int: CGImage]] = [:]

    /// Fills `images` for `request`. Cancelling the calling task stops generation.
    func generate(_ request: Request, asset: AVAsset, duration: CMTime) async {
        current = request
        if let cached = cache[request], cached.count == request.count {
            images = cached
            return
        }
        // Drop caches of other clips.
        cache = cache.filter { $0.key.clipID == request.clipID }
        images = cache[request] ?? [:]

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: request.tileSize.width * 2, height: request.tileSize.height * 2)
        let total = duration.seconds
        let interval = total / Double(max(request.count, 1))
        let tolerance = CMTime(seconds: max(interval / 2, 0.01), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var indexForTime: [CMTime: Int] = [:]
        var times: [CMTime] = []
        for index in 0..<request.count where images[index] == nil {
            let seconds = min((Double(index) + 0.5) * interval, max(total - 0.01, 0))
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if indexForTime[time] == nil {
                indexForTime[time] = index
                times.append(time)
            }
        }

        for await result in generator.images(for: times) {
            if Task.isCancelled { break }
            guard let index = indexForTime[result.requestedTime], let image = try? result.image else { continue }
            // Ignore late results from a request that has since been replaced.
            guard current == request else { break }
            images[index] = image
            cache[request, default: [:]][index] = image
        }
    }
}

extension ThumbnailGenerator.Request: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(clipID)
        hasher.combine(count)
        hasher.combine(tileSize.width)
        hasher.combine(tileSize.height)
    }
}
