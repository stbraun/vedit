import CoreGraphics
import Foundation

/// Output dimensions, always even (encoders require it).
struct OutputSize: Hashable, Codable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = Self.even(Double(width))
        self.height = Self.even(Double(height))
    }

    init(_ size: CGSize) {
        width = Self.even(size.width)
        height = Self.even(size.height)
    }

    var cgSize: CGSize { CGSize(width: width, height: height) }
    var area: Int { width * height }
    var label: String { "\(width)×\(height)" }

    private static func even(_ value: Double) -> Int { max(2, Int((value / 2).rounded()) * 2) }
}

/// The joined video's size and frame rate.
struct OutputFormat: Equatable {
    var size: OutputSize
    var frameRate: Double

    var label: String { "\(size.label), \(OutputFormat.frameRateLabel(frameRate)) fps" }

    /// The largest clip (by pixel area, the earliest one on a tie) defines the default format.
    /// Images alone (a slideshow) default to 1080p.
    static func automatic(for clips: [Clip]) -> OutputFormat {
        guard let largest = largestClip(in: clips), !largest.isStill else {
            return OutputFormat(size: OutputSize(width: 1920, height: 1080), frameRate: 30)
        }
        return OutputFormat(size: OutputSize(largest.naturalSize), frameRate: normalized(largest.frameRate))
    }

    /// The format to render: explicit choices where given, automatic values otherwise.
    static func resolve(for clips: [Clip], size: OutputSize?, frameRate: Double?) -> OutputFormat {
        let automatic = automatic(for: clips)
        return OutputFormat(size: size ?? automatic.size, frameRate: frameRate ?? automatic.frameRate)
    }

    /// The largest video clip; images only count when there are no videos (a photo shouldn't
    /// make the output 4000 pixels wide).
    static func largestClip(in clips: [Clip]) -> Clip? {
        let videos = clips.filter { !$0.isStill }
        return (videos.isEmpty ? clips : videos).reduce(nil as Clip?) { best, clip in
            guard let best else { return clip }
            return OutputSize(clip.naturalSize).area > OutputSize(best.naturalSize).area ? clip : best
        }
    }

    // MARK: Choices offered in the export sheet

    struct SizeOption: Identifiable {
        let size: OutputSize
        let label: String
        var id: OutputSize { size }
    }

    struct FrameRateOption: Identifiable {
        let frameRate: Double
        let label: String
        var id: Double { frameRate }
    }

    private static let standardSizes: [(OutputSize, String)] = [
        (OutputSize(width: 3840, height: 2160), "4K UHD"),
        (OutputSize(width: 1920, height: 1080), "1080p"),
        (OutputSize(width: 1280, height: 720), "720p"),
        (OutputSize(width: 854, height: 480), "480p"),
    ]

    private static let standardFrameRates: [Double] = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60]

    /// The clips' own sizes (named after the clips) plus common sizes, largest first.
    static func sizeOptions(for clips: [Clip]) -> [SizeOption] {
        var names: [OutputSize: [String]] = [:]
        for (size, name) in standardSizes { names[size, default: []].append(name) }
        for clip in clips { names[OutputSize(clip.naturalSize), default: []].append(clip.name) }
        return names
            .map { size, labels in
                var unique: [String] = []
                for label in labels where !unique.contains(label) { unique.append(label) }
                return SizeOption(size: size, label: "\(size.label) – \(unique.joined(separator: ", "))")
            }
            .sorted { $0.size.area != $1.size.area ? $0.size.area > $1.size.area : $0.size.width > $1.size.width }
    }

    /// The clips' own frame rates plus common rates, ascending.
    static func frameRateOptions(for clips: [Clip]) -> [FrameRateOption] {
        let rates = Set(standardFrameRates.map(normalized) + clips.map { normalized($0.frameRate) })
        return rates.sorted().map { rate in
            let users = clips.filter { normalized($0.frameRate) == rate }.map(\.name)
            var unique: [String] = []
            for name in users where !unique.contains(name) { unique.append(name) }
            let suffix = unique.isEmpty ? "" : " – \(unique.joined(separator: ", "))"
            return FrameRateOption(frameRate: rate, label: "\(frameRateLabel(rate)) fps\(suffix)")
        }
    }

    /// Rounds to 1/1000 so that e.g. a nominal 29.97003 matches 29.97.
    static func normalized(_ rate: Double) -> Double { (rate * 1000).rounded() / 1000 }

    static func frameRateLabel(_ rate: Double) -> String {
        let rounded = normalized(rate)
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%g", rounded)
    }
}
