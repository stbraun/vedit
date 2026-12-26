import Foundation

/// Colour grading after the basic correction: lift/gamma/gain wheels and RGB curves. Everything
/// acts on each channel separately (on Rec. 709 encoded values), so the grade becomes one table
/// per channel (`CIColorCurves`).
struct ColorGrade: Hashable, Sendable, Codable {
    /// Shadows (lift), midtones (gamma) and highlights (gain).
    var lift = Wheel()
    var gamma = Wheel()
    var gain = Wheel()
    var curves = Curves()

    var isNeutral: Bool { self == ColorGrade() }

    /// A colour wheel: a hue shift (`red`, `green`, `blue` offsets that sum to zero, from the
    /// puck's position) and a `master` level that moves all three channels.
    struct Wheel: Hashable, Sendable, Codable {
        var red = 0.0, green = 0.0, blue = 0.0
        var master = 0.0

        static let range: ClosedRange<Double> = -1...1
        var isNeutral: Bool { self == Wheel() }

        /// The colour offsets for a puck at `angle` (radians, 0 = red, counter-clockwise) and
        /// `distance` (0...1 from the centre).
        static func offsets(angle: Double, distance: Double) -> (red: Double, green: Double, blue: Double) {
            let d = min(max(distance, 0), 1)
            // Red at 0°, green at 120°, blue at 240°; the mean is removed, so luminance stays put.
            let r = cos(angle), g = cos(angle - 2 * .pi / 3), b = cos(angle - 4 * .pi / 3)
            return (r * d * 2 / 3, g * d * 2 / 3, b * d * 2 / 3)
        }

        /// The puck's angle and distance for the current offsets (inverse of `offsets`).
        var puck: (angle: Double, distance: Double) {
            // offsets: red = k·cos a, green − blue = √3·k·sin a, with k = 2/3 · distance.
            let x = red * 1.5
            let y = (green - blue) / sqrt(3) * 1.5
            let distance = min(sqrt(x * x + y * y), 1)
            return (atan2(y, x), distance)
        }

        func value(for channel: Int) -> Double {
            master + [red, green, blue][channel]
        }
    }

    /// Tone curves: `master` applies to all channels, then each channel's own.
    struct Curves: Hashable, Sendable, Codable {
        var master = Curve()
        var red = Curve()
        var green = Curve()
        var blue = Curve()

        var isNeutral: Bool { self == Curves() }

        subscript(channel: Channel) -> Curve {
            get {
                switch channel {
                case .master: master
                case .red: red
                case .green: green
                case .blue: blue
                }
            }
            set {
                switch channel {
                case .master: master = newValue
                case .red: red = newValue
                case .green: green = newValue
                case .blue: blue = newValue
                }
            }
        }
    }

    enum Channel: String, CaseIterable, Identifiable, Sendable {
        case master, red, green, blue
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    /// The graded value of `value` (0...1) in `channel` (0 red, 1 green, 2 blue).
    func apply(_ value: Double, channel: Int) -> Double {
        // Lift raises the blacks, gain scales the whites, gamma bends the middle.
        let lift = self.lift.value(for: channel) * 0.25
        let gain = 1 + self.gain.value(for: channel) * 0.5
        let gamma = pow(2, -self.gamma.value(for: channel))
        var v = min(max(value, 0), 1)
        v = lift + v * (gain - lift)
        v = v > 0 ? pow(min(max(v, 0), 1), gamma) : 0
        v = curves.master.value(at: v)
        v = [curves.red, curves.green, curves.blue][channel].value(at: v)
        return min(max(v, 0), 1)
    }

    /// RGB float triples for `CIColorCurves`, `count` entries over 0...1.
    func table(count: Int = 256) -> [Float] {
        var data = [Float](repeating: 0, count: count * 3)
        for index in 0..<count {
            let x = Double(index) / Double(count - 1)
            for channel in 0..<3 { data[index * 3 + channel] = Float(apply(x, channel: channel)) }
        }
        return data
    }
}

/// A tone curve through control points (0...1 both ways), interpolated smoothly without
/// overshooting (monotone cubic where the points rise; Fritsch–Carlson).
struct Curve: Hashable, Sendable, Codable {
    struct Point: Hashable, Sendable, Codable {
        var x: Double
        var y: Double
    }

    /// Sorted by x; always contains at least the two end points.
    private(set) var points: [Point] = [Point(x: 0, y: 0), Point(x: 1, y: 1)]

    static let minSpacing = 0.02

    init() {}

    init(points: [Point]) {
        self.points = points
        normalize()
    }

    var isIdentity: Bool { self == Curve() }

    /// Adds a point; returns its index.
    @discardableResult
    mutating func add(_ point: Point) -> Int {
        points.append(Point(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1)))
        normalize()
        return points.firstIndex { abs($0.x - point.x) < 1e-9 } ?? nearest(to: point.x)
    }

    /// Moves the point at `index`, keeping it between its neighbours (the end points keep their x).
    mutating func move(_ index: Int, to point: Point) {
        guard points.indices.contains(index) else { return }
        var x = min(max(point.x, 0), 1)
        if index == 0 { x = points[0].x == 0 ? 0 : x }
        if index == points.count - 1 { x = points[index].x == 1 ? 1 : x }
        if index > 0 { x = max(x, points[index - 1].x + Self.minSpacing) }
        if index < points.count - 1 { x = min(x, points[index + 1].x - Self.minSpacing) }
        if index == 0 { x = 0 }
        if index == points.count - 1 { x = 1 }
        points[index] = Point(x: x, y: min(max(point.y, 0), 1))
    }

    /// Removes an inner point (the end points stay).
    mutating func remove(_ index: Int) {
        guard index > 0, index < points.count - 1 else { return }
        points.remove(at: index)
    }

    func nearest(to x: Double) -> Int {
        points.indices.min { abs(points[$0].x - x) < abs(points[$1].x - x) } ?? 0
    }

    private mutating func normalize() {
        points.sort { $0.x < $1.x }
        var cleaned: [Point] = []
        for point in points {
            if let last = cleaned.last, point.x - last.x < Self.minSpacing { continue }
            cleaned.append(point)
        }
        if cleaned.first?.x != 0 { cleaned.insert(Point(x: 0, y: cleaned.first?.y ?? 0), at: 0) }
        if cleaned.last?.x != 1 {
            if let last = cleaned.last, 1 - last.x < Self.minSpacing { cleaned.removeLast() }
            cleaned.append(Point(x: 1, y: cleaned.last?.y ?? 1))
        }
        points = cleaned
    }

    func value(at x: Double) -> Double {
        guard !isIdentity else { return x }
        let p = points
        if x <= p[0].x { return p[0].y }
        if x >= p[p.count - 1].x { return p[p.count - 1].y }
        let n = p.count
        var slopes = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { slopes[i] = (p[i + 1].y - p[i].y) / (p[i + 1].x - p[i].x) }
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1..<(n - 1) {
            tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
        }
        for i in 0..<(n - 1) where slopes[i] == 0 {
            tangents[i] = 0
            tangents[i + 1] = 0
        }
        for i in 0..<(n - 1) where slopes[i] != 0 {
            let a = tangents[i] / slopes[i], b = tangents[i + 1] / slopes[i]
            let s = a * a + b * b
            if s > 9 {
                let t = 3 / sqrt(s)
                tangents[i] = t * a * slopes[i]
                tangents[i + 1] = t * b * slopes[i]
            }
        }
        let i = (0..<(n - 1)).last { p[$0].x <= x } ?? 0
        let h = p[i + 1].x - p[i].x
        let t = (x - p[i].x) / h
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * p[i].y + (t3 - 2 * t2 + t) * h * tangents[i]
            + (-2 * t3 + 3 * t2) * p[i + 1].y + (t3 - t2) * h * tangents[i + 1]
    }
}
