import Foundation

/// Snapping on the timeline: dragged edges and the playhead jump to nearby clip edges, marks,
/// the playhead and other items when they come within a few pixels.
enum Snapping {
    /// Distance in points within which an edge snaps.
    static let distance: Double = 8

    /// User setting (View menu); on by default.
    static let defaultsKey = "timelineSnapping"

    /// The nearest target within `tolerance` of `value`.
    static func snap(_ value: Double, to targets: [Double], tolerance: Double) -> Double? {
        targets.min { abs($0 - value) < abs($1 - value) }.flatMap { abs($0 - value) <= tolerance ? $0 : nil }
    }

    /// A block moved to `start` (keeping `duration`): the start that makes its start or end meet
    /// the nearest target, and that target (for the guide line).
    static func snapBlock(start: Double, duration: Double, to targets: [Double],
                          tolerance: Double) -> (start: Double, target: Double)? {
        let atStart = snap(start, to: targets, tolerance: tolerance)
        let atEnd = snap(start + duration, to: targets, tolerance: tolerance)
        switch (atStart, atEnd) {
        case let (s?, e?):
            return abs(s - start) <= abs(e - (start + duration)) ? (s, s) : (e - duration, e)
        case let (s?, nil): return (s, s)
        case let (nil, e?): return (e - duration, e)
        case (nil, nil): return nil
        }
    }
}

/// What a snap target list leaves out: the item being dragged, whose own edges must not attract it.
enum SnapExclusion: Equatable {
    case clip(Clip.ID)
    case title(TitleOverlay.ID)
    case overlay(Overlay.ID)
    case subtitle(Subtitle.ID)
    case chapter(Chapter.ID)
    case voiceOver(VoiceOver.ID)
    case marker(Marker.ID)
    case playhead
}

extension EditorProject {
    /// Times (timeline seconds) that dragged edges and the playhead snap to: start and end,
    /// clip edges, marks, titles, overlays and overlay keyframes, voice-overs, subtitles, chapters,
    /// markers, the music's beats (while shown) and the playhead.
    func snapTargets(playhead: Double?, excluding exclusion: SnapExclusion? = nil) -> [Double] {
        var targets: [Double] = [0, totalDuration.seconds]
        for segment in segments where exclusion != .clip(segment.id) {
            targets += [segment.start.seconds, segment.end.seconds]
        }
        targets += [markIn, markOut].compactMap { $0?.seconds }
        for title in titles where exclusion != .title(title.id) {
            targets += [title.start, title.end]
        }
        for overlay in overlays where exclusion != .overlay(overlay.id) {
            targets += [overlay.start, overlay.end]
            targets += (overlay.layout.keyframes ?? []).map { overlay.start + $0.time }
        }
        for subtitle in subtitles where exclusion != .subtitle(subtitle.id) {
            targets += [subtitle.start, subtitle.end]
        }
        for voiceOver in voiceOvers where exclusion != .voiceOver(voiceOver.id) {
            targets += [voiceOver.start, voiceOver.end]
        }
        targets += chapters.filter { exclusion != .chapter($0.id) }.map(\.time)
        targets += markers.filter { exclusion != .marker($0.id) }.map(\.time)
        if BeatDisplay.isOn { targets += musicBeats }
        if let playhead, exclusion != .playhead { targets.append(playhead) }
        return targets
    }
}
