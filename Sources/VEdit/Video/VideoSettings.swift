import CoreGraphics
import CoreMedia
import Foundation

/// Per-clip image processing, applied by `FrameRenderer` in the order the properties are listed.
struct VideoSettings: Equatable, Sendable, Codable {
    var crop = CropInsets()
    /// Extra rotation in 90° steps, clockwise, after the source's own orientation.
    var rotation: Rotation = .none
    var flipHorizontal = false
    var flipVertical = false
    var color = ColorAdjustments()
    var look: Look = .none
    /// 0...1: how strongly the look (or LUT) is mixed over the corrected image.
    var lookIntensity: Double = 1
    var lut: ColorCube?
    var fit: FitMode = .fit
    /// Fade from black at the start / to black at the end, in seconds of timeline time.
    var fadeIn: Double = 0
    var fadeOut: Double = 0

    static let maxFade: Double = 10

    var isNeutral: Bool { self == VideoSettings() }
}

enum Rotation: Int, CaseIterable, Sendable, Codable {
    case none = 0, clockwise90 = 90, upsideDown = 180, counterClockwise90 = 270

    var rotatedClockwise: Rotation { Rotation(rawValue: (rawValue + 90) % 360)! }
    var rotatedCounterClockwise: Rotation { Rotation(rawValue: (rawValue + 270) % 360)! }
    var swapsDimensions: Bool { self == .clockwise90 || self == .counterClockwise90 }
}

enum FitMode: String, CaseIterable, Sendable, Codable {
    /// Whole picture visible, black bars where the aspect ratio differs.
    case fit
    /// Output filled, picture cropped where the aspect ratio differs.
    case fill
}

/// Fractions (0...0.45) cut from each edge of the oriented source picture.
struct CropInsets: Equatable, Sendable, Codable {
    var left = 0.0, right = 0.0, top = 0.0, bottom = 0.0
    static let maxInset = 0.45
    var isZero: Bool { self == CropInsets() }
}

struct ColorAdjustments: Equatable, Sendable, Codable {
    /// Exposure in stops (EV), -2...2.
    var exposure = 0.0
    /// Contrast factor, 0.5...1.5.
    var contrast = 1.0
    /// Saturation factor, 0 (grey) ... 2.
    var saturation = 1.0
    /// White balance: colour temperature shift in kelvin (-2000 cooler ... +2000 warmer).
    var temperature = 0.0
    /// Green (-) ... magenta (+), -100...100.
    var tint = 0.0

    var isNeutral: Bool { self == ColorAdjustments() }
}

enum Look: String, CaseIterable, Identifiable, Sendable, Codable {
    case none, blackAndWhite, noir, sepia, vivid, fade, chrome, instant, cool, warm

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "None"
        case .blackAndWhite: "Black & White"
        case .noir: "Noir"
        case .sepia: "Sepia"
        case .vivid: "Vivid"
        case .fade: "Faded Film"
        case .chrome: "Chrome"
        case .instant: "Instant"
        case .cool: "Cool"
        case .warm: "Warm"
        }
    }
}

/// A 3D colour lookup table loaded from a .cube file, ready for `CIColorCubeWithColorSpace`.
struct ColorCube: Equatable, Sendable, Codable {
    let name: String
    let dimension: Int
    /// RGBA float32 entries, red varying fastest.
    let data: Data
    private let id = UUID()

    static func == (a: ColorCube, b: ColorCube) -> Bool { a.id == b.id }

    private enum CodingKeys: String, CodingKey { case name, dimension, data }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try container.decode(String.self, forKey: .name),
                  dimension: try container.decode(Int.self, forKey: .dimension),
                  data: try container.decode(Data.self, forKey: .data))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(dimension, forKey: .dimension)
        try container.encode(data, forKey: .data)
    }

    init(name: String, dimension: Int, data: Data) {
        self.name = name
        self.dimension = dimension
        self.data = data
    }

    enum ParseError: LocalizedError {
        case missingSize, wrongEntryCount(expected: Int, found: Int), badLine(String), unsupported1D
        var errorDescription: String? {
            switch self {
            case .missingSize: "The file has no LUT_3D_SIZE line."
            case .wrongEntryCount(let expected, let found): "Expected \(expected) colour entries, found \(found)."
            case .badLine(let line): "Unreadable line: \(line)"
            case .unsupported1D: "1D LUTs are not supported; use a 3D .cube file."
            }
        }
    }

    /// Parses the Adobe/Resolve .cube text format (3D tables, DOMAIN_MIN/MAX 0...1).
    static func parse(_ text: String, name: String) throws -> ColorCube {
        var dimension = 0
        var values: [Float] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            switch parts.first?.uppercased() {
            case "TITLE", "DOMAIN_MIN", "DOMAIN_MAX": continue
            case "LUT_1D_SIZE": throw ParseError.unsupported1D
            case "LUT_3D_SIZE":
                guard parts.count == 2, let size = Int(parts[1]), size >= 2 else { throw ParseError.badLine(line) }
                dimension = size
                values.reserveCapacity(size * size * size * 4)
            default:
                guard parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2])
                else { throw ParseError.badLine(line) }
                values.append(contentsOf: [r, g, b, 1])
            }
        }
        guard dimension > 0 else { throw ParseError.missingSize }
        let expected = dimension * dimension * dimension
        guard values.count == expected * 4 else {
            throw ParseError.wrongEntryCount(expected: expected, found: values.count / 4)
        }
        return ColorCube(name: name, dimension: dimension, data: values.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    static func load(from url: URL) throws -> ColorCube {
        try parse(String(contentsOf: url, encoding: .utf8), name: url.deletingPathExtension().lastPathComponent)
    }
}

/// How one clip hands over to the next.
struct Transition: Equatable, Sendable, Codable {
    enum Kind: String, CaseIterable, Identifiable, Sendable, Codable {
        case crossDissolve, dipToBlack
        var id: String { rawValue }
        var title: String {
            switch self {
            case .crossDissolve: "Cross Dissolve"
            case .dipToBlack: "Dip to Black"
            }
        }
    }

    var kind: Kind = .crossDissolve
    /// Overlap of the two clips in seconds; limited to half of the shorter clip when applied.
    var duration: Double = 1

    static let durationRange: ClosedRange<Double> = 0.1...3
}

/// Speed choices offered in the inspector.
enum Speed {
    static let presets: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]
    static let range: ClosedRange<Double> = 0.25...4

    static func label(_ speed: Double) -> String {
        speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%g×", speed)
    }
}

/// Text drawn over the video between `start` and `start + duration` (timeline seconds).
struct TitleOverlay: Identifiable, Hashable, Sendable, Codable {
    enum Position: String, CaseIterable, Identifiable, Sendable, Codable {
        case top, center, bottom, lowerThird
        var id: String { rawValue }
        var title: String {
            switch self {
            case .top: "Top"
            case .center: "Center"
            case .bottom: "Bottom"
            case .lowerThird: "Lower third (left)"
            }
        }
    }

    let id: UUID
    var text: String
    var start: Double
    var duration: Double
    var position: Position = .bottom
    /// Font size as a fraction of the output height.
    var size: Double = 0.07
    /// sRGB colour components.
    var red = 1.0, green = 1.0, blue = 1.0
    var showsBackground = true
    var fadeIn: Double = 0.3
    var fadeOut: Double = 0.3

    static let sizeRange: ClosedRange<Double> = 0.03...0.2
    static let minDuration = 0.2

    init(id: UUID = UUID(), text: String, start: Double, duration: Double = 3) {
        self.id = id
        self.text = text
        self.start = start
        self.duration = duration
    }

    var end: Double { start + duration }

    /// 0...1 opacity at `time` (timeline seconds), including the fades.
    func opacity(at time: Double) -> Double {
        guard time >= start, time < end else { return 0 }
        let fadeIn = min(self.fadeIn, duration / 2), fadeOut = min(self.fadeOut, duration / 2)
        var value = 1.0
        if fadeIn > 0, time < start + fadeIn { value = min(value, (time - start) / fadeIn) }
        if fadeOut > 0, time > end - fadeOut { value = min(value, (end - time) / fadeOut) }
        return max(0, value)
    }
}
