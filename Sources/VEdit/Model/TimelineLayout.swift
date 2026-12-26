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
            result.append(TimelineSegment(clip: clip, index: index, start: start, overlapIn: overlapIn,
                                          overlapOut: overlapOut, transitionIn: overlapIn > .zero ? transitionIn : nil))
            start = start + clip.timelineDuration - overlapOut
            overlapIn = overlapOut
            transitionIn = clip.transition
        }
        return result
    }

    /// Effective length of the transition after clip `index`: at most half of either neighbour,
    /// so a clip never overlaps both neighbours at the same moment. 0 without a next clip.
    static func transitionDuration(after index: Int, in clips: [Clip]) -> Double {
        guard let transition = clips[index].transition, index + 1 < clips.count else { return 0 }
        let limit = min(clips[index].timelineDuration.seconds, clips[index + 1].timelineDuration.seconds) / 2
        return max(0, min(transition.duration, limit))
    }
}
