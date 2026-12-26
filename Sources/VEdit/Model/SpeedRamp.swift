import CoreMedia
import Foundation

/// Speed that changes within a clip: keyframes of (position in the used source, speed), with
/// the speed changing linearly in between. Positions are fractions (0...1) of the clip's used
/// range, so the ramp follows the clip when it is trimmed.
struct SpeedRamp: Equatable, Hashable, Sendable, Codable {
    struct Point: Equatable, Hashable, Sendable, Codable {
        var position: Double
        var speed: Double
    }

    /// Sorted by position, first at 0 and last at 1.
    private(set) var points: [Point]

    static let minSpacing = 0.02

    init(points: [Point]) {
        self.points = points
        normalize()
    }

    /// The same speed throughout.
    init(speed: Double = 1) {
        self.init(points: [Point(position: 0, speed: speed), Point(position: 1, speed: speed)])
    }

    enum Preset: String, CaseIterable, Identifiable {
        case slowMiddle, speedUp, slowDown, fastMiddle
        var id: String { rawValue }
        var title: String {
            switch self {
            case .slowMiddle: "Slow motion in the middle"
            case .fastMiddle: "Fast in the middle"
            case .speedUp: "Speed up"
            case .slowDown: "Slow down"
            }
        }
    }

    init(_ preset: Preset) {
        switch preset {
        case .slowMiddle:
            self.init(points: [.init(position: 0, speed: 1), .init(position: 0.3, speed: 1), .init(position: 0.4, speed: 0.25),
                               .init(position: 0.6, speed: 0.25), .init(position: 0.7, speed: 1), .init(position: 1, speed: 1)])
        case .fastMiddle:
            self.init(points: [.init(position: 0, speed: 1), .init(position: 0.25, speed: 1), .init(position: 0.4, speed: 3),
                               .init(position: 0.6, speed: 3), .init(position: 0.75, speed: 1), .init(position: 1, speed: 1)])
        case .speedUp:
            self.init(points: [.init(position: 0, speed: 0.5), .init(position: 1, speed: 3)])
        case .slowDown:
            self.init(points: [.init(position: 0, speed: 3), .init(position: 1, speed: 0.5)])
        }
    }

    private mutating func normalize() {
        var cleaned: [Point] = []
        for point in points.sorted(by: { $0.position < $1.position }) {
            let point = Point(position: min(max(point.position, 0), 1), speed: Self.clampSpeed(point.speed))
            if let last = cleaned.last, point.position - last.position < Self.minSpacing { continue }
            cleaned.append(point)
        }
        if cleaned.first?.position != 0 {
            cleaned.insert(Point(position: 0, speed: cleaned.first?.speed ?? 1), at: 0)
        }
        if cleaned.last?.position != 1 {
            if let last = cleaned.last, 1 - last.position < Self.minSpacing, cleaned.count > 1 { cleaned.removeLast() }
            cleaned.append(Point(position: 1, speed: cleaned.last?.speed ?? 1))
        }
        points = cleaned
    }

    static func clampSpeed(_ speed: Double) -> Double {
        min(max(speed, Speed.range.lowerBound), Speed.range.upperBound)
    }

    // MARK: Editing

    @discardableResult
    mutating func add(_ point: Point) -> Int {
        points.append(point)
        normalize()
        return nearest(to: point.position)
    }

    /// Moves a point between its neighbours; the end points keep their position.
    mutating func move(_ index: Int, to point: Point) {
        guard points.indices.contains(index) else { return }
        var position = point.position
        if index == 0 { position = 0 } else if index == points.count - 1 { position = 1 } else {
            position = min(max(position, points[index - 1].position + Self.minSpacing),
                           points[index + 1].position - Self.minSpacing)
        }
        points[index] = Point(position: position, speed: Self.clampSpeed(point.speed))
    }

    mutating func remove(_ index: Int) {
        guard index > 0, index < points.count - 1 else { return }
        points.remove(at: index)
    }

    func nearest(to position: Double) -> Int {
        points.indices.min { abs(points[$0].position - position) < abs(points[$1].position - position) } ?? 0
    }

    // MARK: Time mapping

    /// Speed at source fraction `u`.
    func speed(at u: Double) -> Double {
        let u = min(max(u, 0), 1)
        guard let index = points.indices.dropLast().last(where: { points[$0].position <= u }) else { return points[0].speed }
        let a = points[index], b = points[index + 1]
        let f = (u - a.position) / max(b.position - a.position, 1e-12)
        return a.speed + (b.speed - a.speed) * f
    }

    /// Timeline time (as a fraction of the source duration) to play the source from fraction
    /// `u0` to `u1` within one segment where the speed changes linearly from `s0` to `s1`.
    private static func time(from u0: Double, to u1: Double, segment: (Point, Point)) -> Double {
        let (a, b) = segment
        let width = b.position - a.position
        guard width > 0 else { return 0 }
        let slope = (b.speed - a.speed) / width
        let s0 = a.speed + slope * (u0 - a.position), s1 = a.speed + slope * (u1 - a.position)
        if abs(slope) < 1e-9 { return (u1 - u0) / s0 }
        return log(s1 / s0) / slope
    }

    /// Timeline seconds after the clip's start where source fraction `u` plays, for a source
    /// part of `duration` seconds.
    func timelineOffset(atSourceFraction u: Double, duration: Double) -> Double {
        let u = min(max(u, 0), 1)
        var total = 0.0
        for index in points.indices.dropLast() {
            let a = points[index], b = points[index + 1]
            if u <= a.position { break }
            total += Self.time(from: a.position, to: min(u, b.position), segment: (a, b))
        }
        return total * duration
    }

    /// Length on the timeline of a source part of `duration` seconds.
    func timelineDuration(forSource duration: Double) -> Double {
        timelineOffset(atSourceFraction: 1, duration: duration)
    }

    /// The source fraction playing `offset` timeline seconds after the clip's start.
    func sourceFraction(atTimelineOffset offset: Double, duration: Double) -> Double {
        guard duration > 0 else { return 0 }
        var remaining = max(offset, 0) / duration
        for index in points.indices.dropLast() {
            let a = points[index], b = points[index + 1]
            let segment = Self.time(from: a.position, to: b.position, segment: (a, b))
            if remaining <= segment {
                let width = b.position - a.position
                let slope = (b.speed - a.speed) / width
                if abs(slope) < 1e-9 { return a.position + remaining * a.speed }
                // s(u) = s0·e^(slope·t), so u = a + (s(u) − s0) / slope.
                let speed = a.speed * exp(slope * remaining)
                return min(a.position + (speed - a.speed) / slope, b.position)
            }
            remaining -= segment
        }
        return 1
    }

    /// The ramp for part `range` (fractions) of this one, rescaled to 0...1.
    func slice(_ range: ClosedRange<Double>) -> SpeedRamp {
        let lower = min(max(range.lowerBound, 0), 1), upper = min(max(range.upperBound, lower + 1e-6), 1)
        var sliced = [Point(position: 0, speed: speed(at: lower))]
        for point in points where point.position > lower && point.position < upper {
            sliced.append(Point(position: (point.position - lower) / (upper - lower), speed: point.speed))
        }
        sliced.append(Point(position: 1, speed: speed(at: upper)))
        return SpeedRamp(points: sliced)
    }

    /// Pieces of constant speed approximating the ramp, for the composition: source fraction
    /// ranges and their exact timeline length (fractions of the source duration).
    func pieces(sourceDuration: Double, frameDuration: Double) -> [(from: Double, to: Double, timeline: Double)] {
        // About two frames of source per piece, at most 200 pieces.
        let count = min(200, max(1, Int((sourceDuration / max(2 * frameDuration, 0.01)).rounded(.up))))
        return (0..<count).map { index in
            let from = Double(index) / Double(count), to = Double(index + 1) / Double(count)
            let timeline = timelineOffset(atSourceFraction: to, duration: 1) - timelineOffset(atSourceFraction: from, duration: 1)
            return (from, to, timeline)
        }
    }
}
