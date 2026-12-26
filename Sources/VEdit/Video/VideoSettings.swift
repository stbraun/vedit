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
    /// Ken Burns: pan and zoom across the clip's picture over its duration.
    var motion: Motion?
    /// Only for overlays: makes a coloured background (green or blue screen) transparent.
    var chromaKey: ChromaKey?
    /// Lift/gamma/gain and curves, after the colour correction.
    var grade: ColorGrade?
    /// Blurred faces and regions.
    var privacyBlur: PrivacyBlur?
    /// Only for overlays: keeps the people and makes the background transparent.
    var removesBackground: Bool?
    /// Camera shake smoothing (added in 0.4).
    var stabilization: Stabilization?
    /// Colour and framing keyframes (added in 0.4); replace `color` and `motion` while set.
    var animation: PictureAnimation?
    /// Noise reduction, sharpening and vignette (added in 0.4).
    var finish: PictureFinish?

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

/// Ken Burns: the visible part of the clip's picture moves from `start` to `end` over the clip.
/// A framing zooms into the picture as it appears in the output (after fit or fill).
struct Motion: Equatable, Sendable, Codable {
    struct Framing: Equatable, Sendable, Codable {
        /// 1 shows the whole frame, 2 half its width and height.
        var zoom = 1.0
        /// Centre of the visible part, as fractions of the frame (0,0 = top left).
        var centerX = 0.5
        var centerY = 0.5

        /// The centre moved so the visible part stays inside the frame.
        var clamped: Framing {
            let zoom = min(max(zoom, Motion.zoomRange.lowerBound), Motion.zoomRange.upperBound)
            let half = 0.5 / zoom
            return Framing(zoom: zoom, centerX: min(max(centerX, half), 1 - half), centerY: min(max(centerY, half), 1 - half))
        }
    }

    var start = Framing()
    var end = Framing(zoom: 1.3)
    /// Ease in and out instead of moving at a constant pace.
    var isSmooth = true

    static let zoomRange: ClosedRange<Double> = 1...4

    /// The framing `progress` (0...1) through the clip.
    func framing(at progress: Double) -> Framing {
        var p = min(max(progress, 0), 1)
        if isSmooth { p = p * p * (3 - 2 * p) }
        let a = start.clamped, b = end.clamped
        // Zoom changes geometrically, so zooming in looks steady.
        let zoom = a.zoom * pow(b.zoom / a.zoom, p)
        return Framing(zoom: zoom, centerX: a.centerX + (b.centerX - a.centerX) * p,
                       centerY: a.centerY + (b.centerY - a.centerY) * p).clamped
    }

    enum Preset: String, CaseIterable, Identifiable {
        case zoomIn, zoomOut, panLeft, panRight, panUp, panDown
        var id: String { rawValue }
        var title: String {
            switch self {
            case .zoomIn: "Zoom In"
            case .zoomOut: "Zoom Out"
            case .panLeft: "Pan Left"
            case .panRight: "Pan Right"
            case .panUp: "Pan Up"
            case .panDown: "Pan Down"
            }
        }
    }

    init(start: Framing = Framing(), end: Framing = Framing(zoom: 1.3), isSmooth: Bool = true) {
        self.start = start
        self.end = end
        self.isSmooth = isSmooth
    }

    init(_ preset: Preset) {
        let zoom = 1.3, edge = 0.5 / zoom
        switch preset {
        case .zoomIn: self.init(start: Framing(), end: Framing(zoom: zoom))
        case .zoomOut: self.init(start: Framing(zoom: zoom), end: Framing())
        // "Pan left": the view travels to the left across the picture.
        case .panLeft: self.init(start: Framing(zoom: zoom, centerX: 1 - edge), end: Framing(zoom: zoom, centerX: edge))
        case .panRight: self.init(start: Framing(zoom: zoom, centerX: edge), end: Framing(zoom: zoom, centerX: 1 - edge))
        case .panUp: self.init(start: Framing(zoom: zoom, centerY: 1 - edge), end: Framing(zoom: zoom, centerY: edge))
        case .panDown: self.init(start: Framing(zoom: zoom, centerY: edge), end: Framing(zoom: zoom, centerY: 1 - edge))
        }
    }
}

/// Keys out a coloured background: colours near `color`'s hue become transparent.
struct ChromaKey: Hashable, Sendable, Codable {
    enum KeyColor: String, CaseIterable, Identifiable, Sendable, Codable {
        case green, blue
        var id: String { rawValue }
        var title: String { self == .green ? "Green" : "Blue" }
        /// Hue in degrees.
        var hue: Double { self == .green ? 120 : 225 }
    }

    var color: KeyColor = .green
    /// 0...1: how far from the key colour's hue colours are still removed.
    var tolerance = 0.4
    /// 0...1: width of the soft edge between removed and kept colours.
    var softness = 0.3
    /// 0...1: how much of the key colour's tint is taken out of the remaining picture (spill).
    var spillSuppression = 0.6

    /// Hue distance (degrees) up to which a colour is fully removed, and where it is fully kept.
    var hueLimits: (inner: Double, outer: Double) {
        let inner = 15 + min(max(tolerance, 0), 1) * 50
        return (inner, inner + 5 + min(max(softness, 0), 1) * 40)
    }

    /// The colour cube (RGBA float32, premultiplied, red varying fastest) that applies the key.
    func cubeData(dimension n: Int) -> Data {
        var values = [Float](repeating: 0, count: n * n * n * 4)
        let (inner, outer) = hueLimits
        let spill = min(max(spillSuppression, 0), 1)
        func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let t = min(max((x - a) / (b - a), 0), 1)
            return t * t * (3 - 2 * t)
        }
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    var red = Double(r) / Double(n - 1), green = Double(g) / Double(n - 1), blue = Double(b) / Double(n - 1)
                    let maxC = max(red, green, blue), minC = min(red, green, blue), chroma = maxC - minC
                    var hue = 0.0
                    if chroma > 0 {
                        if maxC == red { hue = 60 * ((green - blue) / chroma).truncatingRemainder(dividingBy: 6) }
                        else if maxC == green { hue = 60 * ((blue - red) / chroma + 2) }
                        else { hue = 60 * ((red - green) / chroma + 4) }
                    }
                    if hue < 0 { hue += 360 }
                    var distance = abs(hue - color.hue).truncatingRemainder(dividingBy: 360)
                    if distance > 180 { distance = 360 - distance }
                    let saturation = maxC > 0 ? chroma / maxC : 0
                    // Greys, whites and near-black stay; strong colours near the key hue go.
                    let removal = (1 - smoothstep(inner, outer, distance)) * smoothstep(0.12, 0.3, saturation)
                        * smoothstep(0.08, 0.2, maxC)
                    let alpha = 1 - removal
                    // Spill: limit the key channel to the larger of the other two.
                    if color == .green {
                        let limit = max(red, blue)
                        if green > limit { green -= (green - limit) * spill }
                    } else {
                        let limit = max(red, green)
                        if blue > limit { blue -= (blue - limit) * spill }
                    }
                    if alpha <= 0 { red = 0; green = 0; blue = 0 }
                    let offset = ((b * n + g) * n + r) * 4
                    values[offset] = Float(red * alpha)
                    values[offset + 1] = Float(green * alpha)
                    values[offset + 2] = Float(blue * alpha)
                    values[offset + 3] = Float(alpha)
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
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
    /// Moves the title along with a subject tracked in the video (added in 0.4).
    var follow: FollowPath?
    /// A smaller second line under the text, e.g. a role under a name (added in 0.4).
    var subtitle: String?
    /// How the text is laid out (added in 0.4; nil = plain).
    var style: TitleStyle?
    /// How the title comes in and goes out (added in 0.4; nil = fade).
    var animation: TitleAnimation?
    /// Colour of the lower-third bar, the banner or a shape's outline (sRGB; nil = the default).
    var accent: RGBColor?
    /// Set for a shape instead of text (added in 0.4).
    var shape: ShapeGraphic?
    /// Only while rendering a typewriter title: the full text, so the box keeps its final size.
    var layoutText: LayoutText?

    struct LayoutText: Hashable, Sendable {
        var text: String
        var subtitle: String?
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, start, duration, position, size, red, green, blue, showsBackground, fadeIn, fadeOut
        case follow, subtitle, style, animation, accent, shape
    }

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

/// An sRGB colour.
struct RGBColor: Hashable, Sendable, Codable {
    var red: Double, green: Double, blue: Double

    static let accentBlue = RGBColor(red: 0.16, green: 0.47, blue: 0.96)
}

enum TitleStyle: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case plain, lowerThird, banner
    var id: String { rawValue }
    var title: String {
        switch self {
        case .plain: "Plain"
        case .lowerThird: "Lower third with bar"
        case .banner: "Banner across the picture"
        }
    }
}

enum TitleAnimation: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case fade, slideUp, slideLeft, pop, typewriter
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fade: "Fade"
        case .slideUp: "Slide up"
        case .slideLeft: "Slide in from the right"
        case .pop: "Pop"
        case .typewriter: "Typewriter"
        }
    }
}

/// A rectangle, ellipse or arrow drawn over the video, placed freely.
struct ShapeGraphic: Hashable, Sendable, Codable {
    enum Kind: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
        case rectangle, roundedRectangle, ellipse, arrow
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rectangle: "Rectangle"
            case .roundedRectangle: "Rounded rectangle"
            case .ellipse: "Ellipse"
            case .arrow: "Arrow"
            }
        }
        var systemImage: String {
            switch self {
            case .rectangle: "rectangle"
            case .roundedRectangle: "app"
            case .ellipse: "circle"
            case .arrow: "arrow.right"
            }
        }
    }

    var kind: Kind = .rectangle
    /// Centre and size as fractions of the output (origin top left).
    var centerX = 0.5, centerY = 0.5, width = 0.3, height = 0.2
    /// Filled with the title colour, or only outlined with it.
    var isFilled = false
    /// Outline width as a fraction of the output height.
    var lineWidth = 0.008
    /// Rotation in degrees (clockwise).
    var rotation = 0.0
}

/// Finishing touches to a picture: noise reduction, sharpening and a vignette (all 0...1).
struct PictureFinish: Equatable, Sendable, Codable {
    var denoise = 0.0
    var sharpen = 0.0
    var vignette = 0.0

    var isNeutral: Bool { self == PictureFinish() }
}

extension TitleOverlay {
    var isShape: Bool { shape != nil }

    /// How the title is named in lists and the timeline.
    var displayName: String {
        if let shape { return shape.kind.title }
        let text = self.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Title" : text
    }

    /// Ready-made titles: style, position, animation and size in one go.
    enum Template: String, CaseIterable, Identifiable {
        case lowerThird, banner, centeredTitle, caption, typewriter
        var id: String { rawValue }
        var title: String {
            switch self {
            case .lowerThird: "Lower third (name and role)"
            case .banner: "Banner"
            case .centeredTitle: "Big centred title"
            case .caption: "Caption at the bottom"
            case .typewriter: "Typewriter text"
            }
        }

        func apply(to title: inout TitleOverlay) {
            title.shape = nil
            switch self {
            case .lowerThird:
                title.style = .lowerThird
                title.position = .lowerThird
                title.animation = .slideLeft
                title.size = 0.055
                title.showsBackground = true
                if title.subtitle?.isEmpty ?? true { title.subtitle = "Role or place" }
            case .banner:
                title.style = .banner
                title.position = .bottom
                title.animation = .slideUp
                title.size = 0.06
                title.showsBackground = true
            case .centeredTitle:
                title.style = .plain
                title.position = .center
                title.animation = .pop
                title.size = 0.12
                title.showsBackground = false
            case .caption:
                title.style = .plain
                title.position = .bottom
                title.animation = .fade
                title.size = 0.05
                title.showsBackground = true
            case .typewriter:
                title.style = .plain
                title.position = .center
                title.animation = .typewriter
                title.size = 0.07
                title.showsBackground = false
                title.fadeIn = max(title.fadeIn, min(1.5, title.duration / 2))
            }
        }
    }
}
