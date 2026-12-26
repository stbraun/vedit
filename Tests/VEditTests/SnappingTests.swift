import CoreMedia
import Testing
@testable import VEdit

struct SnappingTests {
    @Test func snapsToTheNearestTargetWithinTolerance() {
        #expect(Snapping.snap(2.04, to: [0, 2, 5], tolerance: 0.1) == 2)
        #expect(Snapping.snap(2.2, to: [0, 2, 5], tolerance: 0.1) == nil)
        #expect(Snapping.snap(4.95, to: [2, 5], tolerance: 0.1) == 5)
        #expect(Snapping.snap(1, to: [], tolerance: 1) == nil)
    }

    @Test func aMovedBlockSnapsWithItsNearerEdge() {
        // Start 1.03 is near 1; its end (3.03) isn't near anything.
        #expect(Snapping.snapBlock(start: 1.03, duration: 2, to: [1, 10], tolerance: 0.1)! == (start: 1, target: 1))
        // End 4.97 is near 5.
        let byEnd = Snapping.snapBlock(start: 2.97, duration: 2, to: [5], tolerance: 0.1)!
        #expect(abs(byEnd.start - 3) < 1e-9 && byEnd.target == 5)
        // Both near: the closer one wins.
        let both = Snapping.snapBlock(start: 1.08, duration: 2, to: [1, 3.1], tolerance: 0.1)!
        #expect(both.target == 3.1)
        #expect(Snapping.snapBlock(start: 1.5, duration: 1, to: [0, 5], tolerance: 0.1) == nil)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct SnapTargetTests {
    @Test func targetsIncludeEdgesMarksAndItemsButNotTheDraggedOne() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        project.setMarkIn(Timecode.time(seconds: 2.5))
        let title = try #require(project.addTitle(at: 6))
        let targets = project.snapTargets(playhead: 7.5)
        for expected in [0.0, 10, 14, 2.5, 6, 9, 7.5] {
            #expect(targets.contains { abs($0 - expected) < 1e-6 }, "\(expected)")
        }
        let withoutTitle = project.snapTargets(playhead: nil, excluding: .title(title))
        #expect(!withoutTitle.contains { abs($0 - 6) < 1e-6 })
        #expect(!withoutTitle.contains { abs($0 - 7.5) < 1e-6 }, "no playhead given")
        let withoutClip = project.snapTargets(playhead: nil, excluding: .clip(project.clips[1].id))
        // 10 is still the first clip's end; 14 is still the timeline's end.
        #expect(withoutClip.contains(10) && withoutClip.contains(14))
    }
}
