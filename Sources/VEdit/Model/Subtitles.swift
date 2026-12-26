import Foundation

/// A line of dialogue shown at the bottom of the picture for a while. Subtitles can be burnt into
/// the picture, written as a subtitle track that players switch on and off, or saved as SRT.
struct Subtitle: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    var text: String
    /// Timeline seconds.
    var start: Double
    var duration: Double

    static let minDuration = 0.2

    init(id: UUID = UUID(), text: String, start: Double, duration: Double = 2) {
        self.id = id
        self.text = text
        self.start = start
        self.duration = duration
    }

    var end: Double { start + duration }
}

/// How burnt-in subtitles look.
struct SubtitleStyle: Hashable, Sendable, Codable {
    /// Draw the subtitles into the picture (otherwise they are only exported as a track or SRT).
    var burnIn = false
    /// Font size as a fraction of the output height.
    var size = 0.05

    static let sizeRange: ClosedRange<Double> = 0.03...0.1
}

/// A named point on the timeline that players offer for navigation.
struct Chapter: Identifiable, Hashable, Sendable, Codable {
    let id: UUID
    var title: String
    /// Timeline seconds.
    var time: Double

    init(id: UUID = UUID(), title: String, time: Double) {
        self.id = id
        self.title = title
        self.time = time
    }
}

extension Subtitle {
    /// The subtitle drawn as a title (for burning in).
    func title(style: SubtitleStyle) -> TitleOverlay {
        var title = TitleOverlay(id: id, text: text, start: start, duration: duration)
        title.position = .bottom
        title.size = style.size
        title.fadeIn = 0
        title.fadeOut = 0
        title.showsBackground = true
        return title
    }
}

/// SubRip (.srt) subtitle files.
enum SRT {
    enum ParseError: LocalizedError {
        case noSubtitles

        var errorDescription: String? { "The file contains no subtitles in SubRip (.srt) format." }
    }

    /// Reads SRT text: numbered blocks of `00:00:01,000 --> 00:00:03,500` and the text lines,
    /// separated by blank lines. Formatting tags (`<i>`, `{\an8}`) are removed; blocks without
    /// a valid time line are skipped.
    static func parse(_ string: String) throws -> [Subtitle] {
        let normalized = string
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var subtitles: [Subtitle] = []
        for block in normalized.components(separatedBy: "\n\n") {
            var lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            lines = lines.drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }.map { $0 }
            guard let timeIndex = lines.prefix(2).firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timeIndex].components(separatedBy: "-->")
            guard parts.count == 2, let start = time(parts[0]),
                  let end = time(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ")[0])
            else { continue }
            let text = lines[(timeIndex + 1)...]
                .map { stripTags($0).trimmingCharacters(in: .whitespaces) }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, end > start else { continue }
            subtitles.append(Subtitle(text: text, start: start, duration: end - start))
        }
        guard !subtitles.isEmpty else { throw ParseError.noSubtitles }
        return subtitles.sorted { $0.start < $1.start }
    }

    /// Writes subtitles as SRT, in time order.
    static func string(_ subtitles: [Subtitle]) -> String {
        subtitles.sorted { $0.start < $1.start }.enumerated().map { index, subtitle in
            "\(index + 1)\n\(timestamp(subtitle.start)) --> \(timestamp(subtitle.end))\n\(subtitle.text)\n"
        }.joined(separator: "\n")
    }

    /// `HH:MM:SS,mmm` (a dot instead of the comma is accepted too).
    static func time(_ string: String) -> Double? {
        let fields = string.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: ":")
        guard (2...3).contains(fields.count) else { return nil }
        var seconds = 0.0
        for field in fields {
            guard let value = Double(field), value >= 0 else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    static func timestamp(_ seconds: Double) -> String {
        let millis = Int((max(seconds, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", millis / 3_600_000, millis / 60_000 % 60, millis / 1000 % 60,
                      millis % 1000)
    }

    private static func stripTags(_ line: String) -> String {
        line.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
    }
}

/// A project's subtitles, chapter markers and subtitle look, kept together for undo and saving.
struct Captions: Hashable, Sendable, Codable {
    var subtitles: [Subtitle] = []
    var chapters: [Chapter] = []
    var style = SubtitleStyle()

    var isEmpty: Bool { subtitles.isEmpty && chapters.isEmpty }

    /// Subtitles drawn into the picture: none unless burning in is on.
    var burntInTitles: [TitleOverlay] {
        style.burnIn ? subtitles.map { $0.title(style: style) } : []
    }

    /// Chapters in time order, starting at 0 (the first chapter is moved there, since players
    /// expect chapters to cover the whole movie).
    func exportedChapters() -> [Chapter] {
        var sorted = chapters.sorted { $0.time < $1.time }
        if !sorted.isEmpty { sorted[0].time = 0 }
        return sorted
    }
}
