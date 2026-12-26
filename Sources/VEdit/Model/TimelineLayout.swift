import CoreMedia

/// A clip's place on the joined timeline.
struct TimelineSegment: Identifiable {
    let clip: Clip
    let index: Int
    let start: CMTime
    /// Overlap with the previous / next clip (a transition), in timeline time.
    let overlapIn: CMTime
    let overlapOut: CMTime
    /// The transition from the previous clip, when `overlapIn` > 0.
    let transitionIn: Transition?
    /// Split edits: where the clip's sound starts and ends relative to its picture (timeline
    /// seconds; negative start = earlier, positive end = later).
    var audioStartDelta = 0.0
    var audioEndDelta = 0.0

    /// The timeline time the clip's sound covers.
    var audioRange: CMTimeRange {
        CMTimeRange(start: start + Timecode.time(seconds: audioStartDelta), end: end + Timecode.time(seconds: audioEndDelta))
    }
    var hasSplitEdit: Bool { audioStartDelta != 0 || audioEndDelta != 0 }

    var id: Clip.ID { clip.id }
    var duration: CMTime { clip.timelineDuration }
    var end: CMTime { start + duration }
    var timeRange: CMTimeRange { CMTimeRange(start: start, duration: duration) }

    /// The source time shown at `time` on the joined timeline.
    func sourceTime(at time: CMTime) -> CMTime {
        clip.sourceRange.start + Timecode.time(seconds: clip.sourceOffset(atTimelineOffset: (time - start).seconds))
    }

    /// Timeline time of `sourceTime` (seconds into the source file).
    func timelineTime(forSource sourceTime: Double) -> Double {
        start.seconds + clip.timelineOffset(atSourceOffset: sourceTime - clip.sourceRange.start.seconds)
    }
}

/// Places clips one after another; a transition makes neighbours overlap by its duration.
enum TimelineLayout {
    static func segments(_ clips: [Clip]) -> [TimelineSegment] {
        var result: [TimelineSegment] = []
        var start = CMTime.zero
        var overlapIn = CMTime.zero
        var transitionIn: Transition?
        for (index, clip) in clips.enumerated() {
            let overlapOut = Timecode.time(seconds: transitionDuration(after: index, in: clips))
            var segment = TimelineSegment(clip: clip, index: index, start: start, overlapIn: overlapIn,
                                          overlapOut: overlapOut, transitionIn: overlapIn > .zero ? transitionIn : nil)
            let cutIn = index > 0 ? audioCutOffset(after: index - 1, in: clips) : 0
            segment.audioStartDelta = cutIn
            segment.audioEndDelta = audioCutOffset(after: index, in: clips)
            result.append(segment)
            start = start + clip.timelineDuration - overlapOut
            overlapIn = overlapOut
            transitionIn = clip.transition
        }
        return result
    }

    /// The usable split edit at the cut after clip `index` (see `Clip.audioCutOffset`): 0 at a
    /// transition or the last clip, and limited by the media there is to extend into and by the
    /// clips' lengths.
    static func audioCutOffset(after index: Int, in clips: [Clip]) -> Double {
        guard let offset = clips[index].audioCutOffset, offset != 0, index + 1 < clips.count,
              transitionDuration(after: index, in: clips) == 0 else { return 0 }
        let a = clips[index], b = clips[index + 1]
        func plain(_ clip: Clip) -> Bool { !clip.isFreezeFrame && !clip.isReversed && clip.speedRamp == nil }
        guard plain(a), plain(b) else { return 0 }
        if offset > 0 {
            // L-cut: needs more of this clip's media after its end.
            let available = (a.duration - a.sourceRange.end).seconds / a.rate
            return min(offset, available, b.timelineDuration.seconds * 0.45)
        } else {
            // J-cut: needs more of the next clip's media before its start.
            let available = b.sourceRange.start.seconds / b.rate
            return -min(-offset, available, a.timelineDuration.seconds * 0.45)
        }
    }

    /// Effective length of the transition after clip `index`: at most half of either neighbour,
    /// so a clip never overlaps both neighbours at the same moment. 0 without a next clip.
    static func transitionDuration(after index: Int, in clips: [Clip]) -> Double {
        guard let transition = clips[index].transition, index + 1 < clips.count else { return 0 }
        let limit = min(clips[index].timelineDuration.seconds, clips[index + 1].timelineDuration.seconds) / 2
        return max(0, min(transition.duration, limit))
    }
}
