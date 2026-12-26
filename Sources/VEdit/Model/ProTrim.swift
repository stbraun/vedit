import CoreMedia
import Foundation

/// What dragging on the clip track does: the trim handles ripple (the default) or roll, and
/// dragging a clip moves it (ripple, roll), slips its content or slides it between its neighbours.
enum TrimTool: String, CaseIterable, Identifiable {
    case ripple, roll, slip, slide

    var id: Self { self }

    var title: String {
        switch self {
        case .ripple: "Ripple"
        case .roll: "Roll"
        case .slip: "Slip"
        case .slide: "Slide"
        }
    }

    var systemImage: String {
        switch self {
        case .ripple: "arrow.left.and.right.square"
        case .roll: "arrow.left.arrow.right"
        case .slip: "arrow.left.and.line.vertical.and.arrow.right"
        case .slide: "rectangle.portrait.arrowtriangle.2.outward"
        }
    }

    var explanation: String {
        switch self {
        case .ripple: "Trim handles shorten or lengthen a clip and move what follows; drag clips to reorder them."
        case .roll: "A trim handle moves the cut between two clips: one gets longer, the other shorter, the rest stays."
        case .slip: "Dragging a clip shows an earlier or later part of its media; its place and length stay."
        case .slide: "Dragging a clip moves it between its neighbours, which get longer and shorter to make room."
        }
    }

    static let defaultsKey = "timelineTrimTool"
}

/// New source ranges for a roll, slip or slide edit, and how far each clip's start moves on the
/// timeline (for drawing the edit while it is dragged).
struct TrimProposal: Equatable {
    var ranges: [Clip.ID: CMTimeRange]
    var shifts: [Clip.ID: Double]
    /// The applied amount: timeline seconds (roll, slide) or source seconds (slip), after clamping.
    var delta: Double
}

extension EditorProject {
    /// Roll, slip and slide need a plain clip: speed ramps and freeze frames don't map source and
    /// timeline time one to one.
    static func allowsProTrim(_ clip: Clip) -> Bool {
        !clip.isFreezeFrame && clip.speedRamp == nil
    }

    /// Moves the cut after clip `index` by `delta` timeline seconds: the clip before it ends
    /// later (or earlier) and the one after it starts later (or earlier) in its media.
    func rollProposal(cutAfter index: Int, by delta: Double) -> TrimProposal? {
        guard index >= 0, index + 1 < clips.count else { return nil }
        let a = clips[index], b = clips[index + 1]
        guard Self.allowsProTrim(a), Self.allowsProTrim(b) else { return nil }
        let (ra, rb) = (a.rate, b.rate)
        let upper = min((a.duration - a.sourceRange.end).seconds / ra,
                        (b.sourceRange.duration - b.frameDuration).seconds / rb)
        let lower = max(-(a.sourceRange.duration - a.frameDuration).seconds / ra,
                        -b.sourceRange.start.seconds / rb)
        let d = min(max(delta, min(lower, 0)), max(upper, 0))
        let aRange = a.range(a.sourceRange, withEnd: a.sourceRange.end + Timecode.time(seconds: d * ra))
        let bRange = b.range(b.sourceRange, withStart: b.sourceRange.start + Timecode.time(seconds: d * rb))
        return TrimProposal(ranges: [a.id: aRange, b.id: bRange], shifts: [b.id: d], delta: d)
    }

    /// Shows another part of the clip's media, `delta` source seconds later (negative: earlier),
    /// keeping the clip's place and length.
    func slipProposal(_ id: Clip.ID, by delta: Double) -> TrimProposal? {
        guard let clip = clips.first(where: { $0.id == id }), Self.allowsProTrim(clip), !clip.isStill else { return nil }
        let range = clip.sourceRange
        let d = min(max(delta, -range.start.seconds), max((clip.duration - range.end).seconds, 0))
        var start = clip.snappedToFrame(range.start + Timecode.time(seconds: d))
        start = max(.zero, min(start, clip.duration - range.duration))
        return TrimProposal(ranges: [id: CMTimeRange(start: start, duration: range.duration)], shifts: [:], delta: d)
    }

    /// Moves the clip `delta` timeline seconds between its neighbours: the one before ends later
    /// (or earlier), the one after starts later (or earlier); the total length stays.
    func slideProposal(_ id: Clip.ID, by delta: Double) -> TrimProposal? {
        guard let index = clips.firstIndex(where: { $0.id == id }), index > 0, index + 1 < clips.count else { return nil }
        let p = clips[index - 1], n = clips[index + 1]
        guard Self.allowsProTrim(p), Self.allowsProTrim(n), Self.allowsProTrim(clips[index]) else { return nil }
        let (rp, rn) = (p.rate, n.rate)
        let upper = min((p.duration - p.sourceRange.end).seconds / rp,
                        (n.sourceRange.duration - n.frameDuration).seconds / rn)
        let lower = max(-(p.sourceRange.duration - p.frameDuration).seconds / rp,
                        -n.sourceRange.start.seconds / rn)
        let d = min(max(delta, min(lower, 0)), max(upper, 0))
        let pRange = p.range(p.sourceRange, withEnd: p.sourceRange.end + Timecode.time(seconds: d * rp))
        let nRange = n.range(n.sourceRange, withStart: n.sourceRange.start + Timecode.time(seconds: d * rn))
        return TrimProposal(ranges: [p.id: pRange, n.id: nRange], shifts: [id: d, n.id: d], delta: d)
    }
}
