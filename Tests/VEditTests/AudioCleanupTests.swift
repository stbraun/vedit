import AVFoundation
import Testing
@testable import VEdit

struct AudioCleanupDSPTests {
    private func sine(_ frequency: Double, amplitude: Float, seconds: Double, rate: Double = 48_000) -> [Float] {
        (0..<Int(seconds * rate)).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        sqrt(samples.reduce(0) { $0 + Double($1 * $1) } / Double(max(samples.count, 1)))
    }

    private func run(_ settings: AudioCleanup, _ input: [Float]) -> [Float] {
        var samples = input
        let dsp = AudioCleanupDSP(settings: settings, sampleRate: 48_000, channels: 1)
        samples.withUnsafeMutableBufferPointer { buffer in
            // In blocks, as the tap delivers them.
            var offset = 0
            while offset < buffer.count {
                let count = min(512, buffer.count - offset)
                dsp.process([buffer.baseAddress! + offset], frames: count)
                offset += count
            }
        }
        return samples
    }

    @Test func neutralLeavesTheSoundAlone() {
        let input = sine(440, amplitude: 0.3, seconds: 0.2)
        #expect(run(AudioCleanup(), input) == input)
    }

    @Test func lowCutAndShelvesShapeTheSpectrum() {
        let rumble = sine(30, amplitude: 0.3, seconds: 1)
        let voice = sine(1000, amplitude: 0.3, seconds: 1)
        var cut = AudioCleanup()
        cut.lowCut = true
        #expect(rms(run(cut, rumble)[24_000...]) < rms(rumble[24_000...]) * 0.25, "30 Hz removed")
        #expect(abs(rms(run(cut, voice)[24_000...]) / rms(voice[24_000...]) - 1) < 0.05, "1 kHz kept")

        var bright = AudioCleanup()
        bright.highGainDB = 12
        let hiss = sine(12_000, amplitude: 0.05, seconds: 1)
        #expect(rms(run(bright, hiss)[24_000...]) > rms(hiss[24_000...]) * 3)
    }

    @Test func noiseReductionLowersQuietPassages() {
        // Speech-like loud bursts with quiet noise between them.
        var input: [Float] = []
        var generator = SystemRandomNumberGenerator()
        for burst in 0..<6 {
            input += sine(300 + Double(burst) * 50, amplitude: 0.4, seconds: 0.5)
            input += (0..<24_000).map { _ in Float.random(in: -0.01...0.01, using: &generator) }
        }
        var settings = AudioCleanup()
        settings.noiseReduction = 1
        let output = run(settings, input)
        let lastGap = (input.count - 14_000)..<(input.count - 2_000)
        let lastBurst = (input.count - 24_000 - 20_000)..<(input.count - 24_000 - 4_000)
        #expect(rms(output[lastGap]) < rms(input[lastGap]) * 0.3, "noise between bursts lowered")
        #expect(rms(output[lastBurst]) > rms(input[lastBurst]) * 0.8, "the bursts stay")
    }

    @Test func compressionEvensOutLevels() {
        var settings = AudioCleanup()
        settings.compression = 1
        let loud = sine(500, amplitude: 0.9, seconds: 1)
        let quiet = sine(500, amplitude: 0.03, seconds: 1)
        let loudGain = rms(run(settings, loud)[24_000...]) / rms(loud[24_000...])
        let quietGain = rms(run(settings, quiet)[24_000...]) / rms(quiet[24_000...])
        #expect(loudGain < 0.6 && quietGain > 1.5, "loud \(loudGain), quiet \(quietGain)")
    }

    @Test func scheduleFindsTheEntry() {
        let schedule = AudioCleanupSchedule(entries: [.init(start: 0, end: 2, cleanup: .voice),
                                                      .init(start: 2, end: 5, cleanup: AudioCleanup())])
        #expect(schedule.cleanup(at: 1) == .voice)
        #expect(schedule.cleanup(at: 3) == AudioCleanup())
        #expect(schedule.cleanup(at: 6) == nil)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct AudioCleanupExportTests {
    /// A 4 s mono 10 kHz tone as an audio file.
    private func toneFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tone-\(UUID().uuidString).caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 192_000)!
        buffer.frameLength = 192_000
        for i in 0..<192_000 { buffer.floatChannelData![0][i] = 0.25 * Float(sin(2 * .pi * 10_000 * Double(i) / 48_000)) }
        try file.write(from: buffer)
        return url
    }

    /// RMS of the exported mix between `from` and `to` seconds.
    private func rms(of url: URL, from: Double, to: Double) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: Timecode.time(seconds: from), end: Timecode.time(seconds: to))
        let output = AVAssetReaderAudioMixOutput(audioTracks: try await asset.loadTracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 1,
        ])
        reader.add(output)
        #expect(reader.startReading())
        var sum = 0.0, count = 0
        while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
            let data = try block.dataBytes()
            data.withUnsafeBytes { raw in
                for value in raw.bindMemory(to: Float.self) { sum += Double(value * value); count += 1 }
            }
        }
        return sqrt(sum / Double(max(count, 1)))
    }

    @Test func cleanupIsAppliedInExportAtTimelineTime() async throws {
        let tone = try toneFile()
        defer { try? FileManager.default.removeItem(at: tone) }
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])
        let clip = try #require(project.clips.first)
        project.updateAudio(of: clip.id, undoName: nil) { $0.isMuted = true }
        let voiceOver = try #require(await project.addVoiceOver(url: tone, at: 2))

        let plain = Fixtures.temporaryURL("mov")
        let cleaned = Fixtures.temporaryURL("mov")
        defer {
            try? FileManager.default.removeItem(at: plain)
            try? FileManager.default.removeItem(at: cleaned)
        }
        try await Exporter.export(project.snapshot, analyses: project.analyses, preset: .h264, to: plain)
        project.updateVoiceOver(voiceOver.id, undoName: "Cleanup") {
            $0.audio.cleanup = AudioCleanup(highGainDB: -12)
        }
        #expect(project.hasAudioChanges)
        try await Exporter.export(project.snapshot, analyses: project.analyses, preset: .h264, to: cleaned)

        let before = try await rms(of: plain, from: 2.5, to: 5.5)
        let after = try await rms(of: cleaned, from: 2.5, to: 5.5)
        #expect(before > 0.05, "the tone is in the mix (\(before))")
        #expect(after < before * 0.4, "10 kHz lowered by the high shelf: \(before) → \(after)")
    }
}
