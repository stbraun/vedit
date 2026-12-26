import AVFoundation
import Testing
@testable import VEdit

struct AudioLevelsTests {
    private func analysis(loudnessLUFS: Double, peak: Float) -> AudioAnalysis {
        // Constant mean square giving the requested loudness.
        let meanSquare = pow(10, (loudnessLUFS + 0.691) / 10)
        return AudioAnalysis(peaks: Array(repeating: peak, count: 2000), peakBinDuration: 0.005,
                             loudnessBlocks: Array(repeating: meanSquare, count: 100), duration: 10)
    }

    private let full = CMTimeRange(start: .zero, duration: CMTime(value: 10, timescale: 1))

    @Test func normalizationReachesTarget() {
        let gain = AudioLevels.normalizationGainDB(
            analysis(loudnessLUFS: -26, peak: 0.1), range: full, normalization: Normalization(isEnabled: true, targetLUFS: -16))
        #expect(abs(gain - 10) < 0.01)
    }

    @Test func normalizationIsLimitedByPeakCeiling() {
        // Peak at -6 dBFS: at most +5 dB before reaching -1 dBFS.
        let gain = AudioLevels.normalizationGainDB(
            analysis(loudnessLUFS: -26, peak: Float(pow(10, -6.0 / 20))), range: full,
            normalization: Normalization(isEnabled: true, targetLUFS: -16))
        #expect(abs(gain - 5) < 0.01)
    }

    @Test func normalizationBoostIsCapped() {
        let gain = AudioLevels.normalizationGainDB(
            analysis(loudnessLUFS: -60, peak: 0.0001), range: full, normalization: Normalization(isEnabled: true, targetLUFS: -16))
        #expect(gain == Normalization.maxBoostDB)
    }

    @Test func noNormalizationWhenOffOrUnanalyzed() {
        let off = AudioLevels.normalizationGainDB(analysis(loudnessLUFS: -26, peak: 0.1), range: full, normalization: Normalization())
        let missing = AudioLevels.normalizationGainDB(nil, range: full, normalization: Normalization(isEnabled: true))
        #expect(off == 0 && missing == 0)
    }

    @Test func fadesAreClampedAndShapeTheEnvelope() {
        let settings = AudioSettings(fadeIn: 8, fadeOut: 2)
        let (fadeIn, fadeOut) = AudioLevels.fades(settings, duration: 10)
        #expect(fadeIn == 5 && fadeOut == 2)
        #expect(AudioLevels.fadeEnvelope(at: 0, duration: 10, settings: settings) == 0)
        #expect(abs(AudioLevels.fadeEnvelope(at: 2.5, duration: 10, settings: settings) - 0.5) < 0.001)
        #expect(AudioLevels.fadeEnvelope(at: 6, duration: 10, settings: settings) == 1)
        #expect(abs(AudioLevels.fadeEnvelope(at: 9, duration: 10, settings: settings) - 0.5) < 0.001)
    }

    @Test func mutedHasNoGain() {
        #expect(AudioLevels.totalGainDB(AudioSettings(gainDB: 3, isMuted: true), normalizationDB: 2) == nil)
        #expect(AudioLevels.totalGainDB(AudioSettings(gainDB: 3), normalizationDB: 2) == 5)
        #expect(AudioLevels.linear(nil) == 0)
        #expect(abs(AudioLevels.linear(-6.0206) - 0.5) < 0.001)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct AudioProjectTests {
    @Test func audioEditsAreUndoableAndCoalesced() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let id = project.clips[0].id
        #expect(!project.hasAudioChanges)

        // A slider drag: one undo step for many changes.
        project.registerUndo("Volume")
        for db in stride(from: -1.0, through: -6.0, by: -1.0) {
            project.updateAudio(of: id, undoName: nil) { $0.gainDB = db }
        }
        project.updateAudio(of: id, undoName: "Mute") { $0.isMuted = true }
        #expect(project.clips[0].audio == AudioSettings(gainDB: -6, isMuted: true))
        #expect(project.hasAudioChanges)

        project.undo()
        #expect(project.clips[0].audio == AudioSettings(gainDB: -6))
        project.undo()
        #expect(project.clips[0].audio.isNeutral)
        #expect(project.undoActionName == "Open")
    }

    @Test func musicCanBeAddedChangedAndRemoved() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let key = project.sequenceKey
        await project.setMusic(url: Fixtures.music)
        #expect(project.music?.name == "music.m4a")
        #expect(project.sequenceKey != key, "music changes the composition")
        #expect(project.hasAudioChanges)

        let audioKey = project.audioKey
        project.updateMusic(undoName: "Volume") { $0.audio.gainDB = -3 }
        #expect(project.audioKey != audioKey, "level changes only change the audio key")
        project.updateMusic(undoName: "Loop Music") { $0.loops = true }
        #expect(project.sequenceKey.musicLoops)

        project.removeMusic()
        #expect(project.music == nil)
        project.undo()
        #expect(project.music?.loops == true)
    }

    @Test func musicRejectsFilesWithoutAudio() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let silent = Fixtures.temporaryURL("txt")
        try Data("x".utf8).write(to: silent)
        defer { try? FileManager.default.removeItem(at: silent) }
        await project.setMusic(url: silent)
        #expect(project.music == nil)
        #expect(project.errorMessage != nil)
    }

    @Test func openingANewProjectResetsAudio() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        await project.setMusic(url: Fixtures.music)
        project.setNormalization(Normalization(isEnabled: true))
        await project.open(urls: [Fixtures.sampleB])
        #expect(project.music == nil && !project.normalization.isEnabled)
    }

    @Test func clipsAreAnalyzedAfterLoading() async {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleSmall])
        await project.analyses.waitUntilAnalyzed(project.clips.map(\.url))
        let loudness = project.analyses.analysis(for: Fixtures.sampleSmall)?.integratedLoudness()
        #expect(loudness.map { abs($0 - -33.3) < 0.3 } == true)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct AudioExportTests {
    private func clip(_ url: URL, _ change: (inout Clip) -> Void = { _ in }) async throws -> Clip {
        var clip = try await Clip.load(from: url)
        change(&clip)
        return clip
    }

    /// Exports `project` re-encoded and analyzes the result's audio.
    private func exportAndAnalyze(_ project: ProjectSnapshot) async throws -> AudioAnalysis {
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await Exporter.export(project, preset: .h264, to: output)
        return try await AudioAnalyzer.analyze(url: output)
    }

    @Test func musicCoverage() async throws {
        let music = try await MusicTrack.load(from: Fixtures.music)  // 6 s
        let short = try await SequenceBuilder.build([try await clip(Fixtures.sample)], music: music)  // 10 s video
        #expect(abs((short.musicCoverage?.duration.seconds ?? 0) - 6) < 0.05)

        var looping = music
        looping.loops = true
        let looped = try await SequenceBuilder.build([try await clip(Fixtures.sample)], music: looping)
        #expect(abs((looped.musicCoverage?.duration.seconds ?? 0) - 10) < 0.05)

        let cut = try await SequenceBuilder.build([try await clip(Fixtures.sampleSmall)], music: music)  // 5 s video
        #expect(abs((cut.musicCoverage?.duration.seconds ?? 0) - 5) < 0.05)
        #expect(abs(cut.duration.seconds - 5) < 0.05, "music never makes the video longer")
    }

    @Test func gainChangesExportedLoudness() async throws {
        let result = try await exportAndAnalyze(ProjectSnapshot(clips: [
            try await clip(Fixtures.sample) { $0.audio.gainDB = -6 },
        ]))
        let loudness = try #require(result.integratedLoudness())
        #expect(abs(loudness - (-21.8 - 6)) < 0.5, "measured \(loudness) LUFS")
    }

    /// Regression: AVFoundation interpolates between `setVolume(_:at:)` points, which made a clip's
    /// level drift towards the next clip's.
    @Test func levelHoldsUntilTheNextClip() async throws {
        let result = try await exportAndAnalyze(ProjectSnapshot(clips: [
            try await clip(Fixtures.sample) { $0.audio.gainDB = 6 }, try await clip(Fixtures.sampleSmall),
        ]))
        for second in [0.0, 4, 8.5] {
            let loudness = try #require(result.integratedLoudness(from: second, to: second + 1))
            #expect(abs(loudness - (-21.8 + 6)) < 0.5, "at \(second) s: \(loudness) LUFS")
        }
    }

    @Test func normalizationMatchesClipsToTarget() async throws {
        // -21.8 LUFS and -33.3 LUFS sources, both brought to -16 LUFS.
        let result = try await exportAndAnalyze(ProjectSnapshot(
            clips: [try await clip(Fixtures.sample), try await clip(Fixtures.sampleSmall)],
            normalization: Normalization(isEnabled: true, targetLUFS: -16)))
        let first = try #require(result.integratedLoudness(from: 0.5, to: 9.5))
        let second = try #require(result.integratedLoudness(from: 10.5, to: 14.5))
        #expect(abs(first - -16) < 0.5, "first clip \(first) LUFS")
        #expect(abs(second - -16) < 0.5, "second clip \(second) LUFS")
        #expect(result.samplePeak() < Float(pow(10, Normalization.peakCeilingDBFS / 20)) * 1.05)
    }

    @Test func fadeAndMute() async throws {
        let result = try await exportAndAnalyze(ProjectSnapshot(clips: [
            try await clip(Fixtures.sample) { $0.audio.fadeIn = 2 },
            try await clip(Fixtures.sampleB) { $0.audio.isMuted = true },
        ]))
        let start = result.samplePeak(from: 0, to: 0.2)
        let rampMiddle = result.samplePeak(from: 0.95, to: 1.05)
        let full = result.samplePeak(from: 4, to: 6)
        #expect(start < full * 0.15, "start of fade is near silent")
        #expect(abs(Double(rampMiddle / full) - 0.5) < 0.1, "halfway through the fade is at half level")
        #expect(result.samplePeak(from: 10.2, to: 13.8) < 0.001, "muted clip is silent")
    }

    @Test func musicIsMixedIn() async throws {
        let music = try await MusicTrack.load(from: Fixtures.music)
        var loud = music
        loud.audio = AudioSettings()  // 0 dB, no fades
        let result = try await exportAndAnalyze(ProjectSnapshot(
            clips: [try await clip(Fixtures.sampleB) { $0.audio.isMuted = true }], music: loud))
        let reference = try await AudioAnalyzer.analyze(url: Fixtures.music)
        let exported = try #require(result.integratedLoudness(from: 0, to: 4))
        let expected = try #require(reference.integratedLoudness(from: 0, to: 4))
        #expect(abs(exported - expected) < 0.5, "exported \(exported), music \(expected) LUFS")
    }

    @Test func passthroughRefusedWhenAudioChanged() async throws {
        let output = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: output) }
        let project = ProjectSnapshot(clips: [
            try await clip(Fixtures.sample) { $0.audio.gainDB = 3 }, try await clip(Fixtures.sampleB),
        ])
        await #expect(throws: ExportError.self) {
            try await Exporter.export(project, preset: .passthrough, to: output)
        }
    }
}
