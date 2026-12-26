import AVFoundation
import Testing
@testable import VEdit

/// Roll, slip and slide edits.
@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct ProTrimTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    /// sample.mov 2–8 s, sample-b.mov 1–3 s, sample.mov 4–6 s: media to spare on every side.
    private func threeClips() async throws -> EditorProject {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB, Fixtures.sample])
        try #require(project.clips.count == 3)
        project.trim(project.clips[0].id, to: CMTimeRange(start: t(2), end: t(8)))
        project.trim(project.clips[1].id, to: CMTimeRange(start: t(1), end: t(3)))
        project.trim(project.clips[2].id, to: CMTimeRange(start: t(4), end: t(6)))
        return project
    }

    private func close(_ a: CMTime, _ b: Double) -> Bool { abs(a.seconds - b) < 0.05 }

    @Test func rollMovesTheCutAndKeepsTheLength() async throws {
        let project = try await threeClips()
        let total = project.totalDuration.seconds
        let proposal = try #require(project.rollProposal(cutAfter: 0, by: 0.5))
        project.apply(proposal, undoName: "Roll Edit")
        #expect(close(project.clips[0].sourceRange.end, 8.5) && close(project.clips[1].sourceRange.start, 1.5))
        #expect(close(project.clips[1].sourceRange.end, 3), "the other end stays")
        #expect(abs(project.totalDuration.seconds - total) < 0.05)
        #expect(project.undoActionName == "Roll Edit")

        // Limited by the media: sample-b has only 1 s before its in point.
        let back = try #require(project.rollProposal(cutAfter: 0, by: -5))
        #expect(abs(back.delta + 1.5) < 0.05, "\(back.delta)")
        project.undo()
        #expect(close(project.clips[0].sourceRange.end, 8))
        #expect(project.rollProposal(cutAfter: 2, by: 1) == nil, "no cut after the last clip")
    }

    @Test func slipShowsOtherMediaInTheSamePlace() async throws {
        let project = try await threeClips()
        let before = project.segments.map { $0.start.seconds }
        let proposal = try #require(project.slipProposal(project.clips[1].id, by: 0.5))
        project.apply(proposal, undoName: "Slip Edit", keepsItemsInPlace: true)
        let range = project.clips[1].sourceRange
        #expect(close(range.start, 1.5) && close(range.end, 3.5))
        #expect(zip(before, project.segments.map { $0.start.seconds }).allSatisfy { abs($0 - $1) < 1e-6 })
        // Clamped at the end of the media (sample-b is 4 s long).
        let far = try #require(project.slipProposal(project.clips[1].id, by: 10))
        #expect(close(far.ranges[project.clips[1].id]!.end, 4))
    }

    @Test func slideMovesTheClipBetweenItsNeighbours() async throws {
        let project = try await threeClips()
        let total = project.totalDuration.seconds
        let middle = project.clips[1]
        let proposal = try #require(project.slideProposal(middle.id, by: 1))
        project.apply(proposal, undoName: "Slide Edit")
        #expect(project.clips[1].sourceRange == middle.sourceRange, "the clip shows the same media")
        #expect(close(project.clips[0].sourceRange.end, 9) && close(project.clips[2].sourceRange.start, 5))
        #expect(close(project.segments[1].start, 7))
        #expect(abs(project.totalDuration.seconds - total) < 0.05)
        // The first and last clip have no neighbour to slide against.
        #expect(project.slideProposal(project.clips[0].id, by: 1) == nil)
        #expect(project.slideProposal(project.clips[2].id, by: 1) == nil)
    }

    @Test func rampsAndFreezeFramesAreLeftAlone() async throws {
        let project = try await threeClips()
        project.updateClip(project.clips[1].id, undoName: nil) { $0.speedRamp = SpeedRamp(.slowMiddle) }
        #expect(project.rollProposal(cutAfter: 0, by: 0.5) == nil)
        #expect(project.slipProposal(project.clips[1].id, by: 0.5) == nil)
    }
}
