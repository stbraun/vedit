import Foundation
import SwiftUI

/// A note pinned to a moment of the timeline. Markers help editing; they are never exported
/// (chapters are the markers that end up in the movie).
struct Marker: Identifiable, Hashable, Sendable, Codable {
    enum Tint: String, CaseIterable, Codable, Sendable {
        case red, orange, yellow, green, blue, purple

        var color: Color {
            switch self {
            case .red: .red
            case .orange: .orange
            case .yellow: .yellow
            case .green: .green
            case .blue: .blue
            case .purple: .purple
            }
        }

        var name: String { rawValue.capitalized }
    }

    let id: UUID
    /// Timeline seconds.
    var time: Double
    var note: String
    var tint: Tint

    init(id: UUID = UUID(), time: Double, note: String = "", tint: Tint = .orange) {
        self.id = id
        self.time = time
        self.note = note
        self.tint = tint
    }

    var displayName: String { note.isEmpty ? "Marker" : note }
}

/// Showing the music's beats on the timeline, where they also attract dragged edges.
enum BeatDisplay {
    static let defaultsKey = "timelineBeats"

    static var isOn: Bool { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
}

extension EditorProject {
    /// The music's beats in timeline seconds (repeated when the music loops), inside the timeline.
    /// Empty without music or before its analysis is done.
    var musicBeats: [Double] {
        guard let music, let grid = analyses.analysis(for: music.url)?.beats else { return [] }
        let total = totalDuration.seconds
        let length = music.duration.seconds
        guard total > 0, length > 0 else { return [] }
        var beats: [Double] = []
        var offset = 0.0
        repeat {
            for time in grid.times {
                let t = offset + time
                guard t < total else { return beats }
                beats.append(t)
            }
            offset += length
        } while music.loops
        return beats
    }

    /// The tempo of the music, when beats were found.
    var musicTempo: Double? {
        music.flatMap { analyses.analysis(for: $0.url)?.beats?.tempo }
    }

    /// The nearest marker before or after `time` (timeline seconds), for jumping between them.
    func marker(before time: Double) -> Marker? { markers.last { $0.time < time - 0.005 } }
    func marker(after time: Double) -> Marker? { markers.first { $0.time > time + 0.005 } }
}
