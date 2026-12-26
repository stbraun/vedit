import AVFoundation
import Testing
@testable import VEdit

struct DuckingTests {
    @Test func mergesCloseIntervalsAndRamps() {
        let ducking = Ducking(amountDB: -20, ramp: 0.5)
        let intervals = ducking.intervals([(5, 6), (1, 2), (2.6, 3), (9, 9)])
        #expect(intervals.map(\.start) == [1, 5])
        #expect(intervals.map(\.end) == [3, 6])
        #expect(ducking.factor(at: 0, intervals: intervals) == 1)
        #expect(abs(ducking.factor(at: 2, intervals: intervals) - 0.1) < 1e-9)
        #expect(abs(ducking.factor(at: 0.75, intervals: intervals) - 0.55) < 1e-9, "half way down the ramp")
        #expect(abs(ducking.factor(at: 3.25, intervals: intervals) - 0.55) < 1e-9, "half way back up")
        #expect(ducking.factor(at: 4, intervals: intervals) == 1)
        #expect(ducking.breakpoints(intervals) == [0.5, 1, 3, 3.5, 4.5, 5, 6, 6.5])
        var off = ducking
        off.isEnabled = false
        #expect(off.factor(at: 2, intervals: intervals) == 1)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct VoiceOverTests {
    private func t(_ seconds: Double) -> CMTime { Timecode.time(seconds: seconds) }

    private func project() async -> EditorProject {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        await project.setMusic(url: Fixtures.music)
        project.updateMusic(undoName: nil) { $0.audio = AudioSettings() }
        return project
    }

    private func volume(_ mix: AVAudioMix?, track: CMPersistentTrackID?, at seconds: Double) -> Double? {
        guard let input = mix?.inputParameters.first(where: { $0.trackID == track }) else { return nil }
        var start: Float = 0, end: Float = 0
        var range = CMTimeRange.zero
        guard input.getVolumeRamp(for: t(seconds), startVolume: &start, endVolume: &end, timeRange: &range) else { return nil }
        let fraction = (seconds - range.start.seconds) / max(range.duration.seconds, 1e-9)
        return Double(start) + (Double(end) - Double(start)) * fraction
    }

    @Test func voiceOverGetsATrackAndDucksTheMusic() async throws {
        let project = await project()
        let voiceOver = try #require(await project.addVoiceOver(url: Fixtures.music, at: 2))
        project.updateVoiceOver(voiceOver.id, undoName: "Trim") { $0.sourceRange.duration = Timecode.time(seconds: 3) }
        #expect(project.voiceOvers.first?.end == 5)
        #expect(project.hasAudioChanges)

        let snapshot = project.snapshot
        let sequence = try await SequenceBuilder.build(snapshot)
        let placement = try #require(sequence.voiceOverPlacements.first)
        #expect(placement.timeRange.start.seconds == 2 && placement.timeRange.duration.seconds == 3)
        let mix = AudioMixBuilder.build(for: sequence, project: snapshot, analyses: project.analyses)
        let lowered = pow(10, Ducking().amountDB / 20)
        let music = sequence.musicTrackID
        #expect(abs((volume(mix, track: music, at: 1) ?? 0) - 1) < 1e-3)
        #expect(abs((volume(mix, track: music, at: 3.5) ?? 0) - lowered) < 1e-3)
        #expect(abs((volume(mix, track: music, at: 5.8) ?? 0) - 1) < 1e-3)
        #expect(abs((volume(mix, track: placement.audioTrackID, at: 3.5) ?? 0) - 1) < 1e-3, "the voice-over itself isn't ducked")
        // The clip's sound is left alone unless asked for.
        let clipTrack = sequence.placements.first?.audioTrackID
        #expect(abs((volume(mix, track: clipTrack, at: 3.5) ?? 0) - 1) < 1e-3)

        var ducking = project.ducking
        ducking.includesClipSound = true
        project.setDucking(ducking, undoName: "Duck Clip Sound")
        let both = AudioMixBuilder.build(for: sequence, project: project.snapshot, analyses: project.analyses)
        #expect(abs((volume(both, track: clipTrack, at: 3.5) ?? 0) - lowered) < 1e-3)
    }

    @Test func voiceOverIsCutAtTheEndAndSaved() async throws {
        let project = await project()
        let voiceOver = try #require(await project.addVoiceOver(url: Fixtures.music, at: 8))
        #expect(abs(voiceOver.duration - 2) < 0.01, "cut where the video ends")
        project.updateVoiceOver(voiceOver.id, undoName: "Volume") { $0.audio.gainDB = -6 }
        var ducking = project.ducking
        ducking.amountDB = -18
        project.setDucking(ducking, undoName: "Ducking")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).veditproj")
        defer { try? FileManager.default.removeItem(at: url) }
        try project.save(to: url)
        let reopened = EditorProject()
        await reopened.openProject(at: url)
        let loaded = try #require(reopened.voiceOvers.first)
        #expect(loaded.id == voiceOver.id && loaded.start == 8)
        #expect(loaded.sourceRange == project.voiceOvers[0].sourceRange)
        #expect(loaded.audio.gainDB == -6)
        #expect(reopened.ducking.amountDB == -18)

        project.undo()
        project.undo()
        #expect(project.voiceOvers.first?.audio.gainDB == 0)
        project.undo()
        #expect(project.voiceOvers.isEmpty)
    }

    @Test func exportMixesTheVoiceOver() async throws {
        let project = await project()
        try #require(await project.addVoiceOver(url: Fixtures.music, at: 1) != nil)
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await Exporter.export(project.snapshot, analyses: project.analyses, preset: .h264, to: output)
        let asset = AVURLAsset(url: output)
        #expect(try await asset.loadTracks(withMediaType: .audio).count >= 1)
        #expect(abs(try await asset.load(.duration).seconds - 10) < 0.1)
    }
}
