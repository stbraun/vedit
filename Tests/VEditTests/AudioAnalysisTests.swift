import Foundation
import Testing
@testable import VEdit

/// Reference values measured with `ffmpeg -af ebur128=peak=sample` on the generated samples.
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct AudioAnalysisTests {
    @Test(arguments: [
        (Fixtures.sample, -21.8, -18.0),
        (Fixtures.sampleSmall, -33.3, -29.6),
        (Fixtures.music, -18.6, -12.5),
    ])
    func loudnessMatchesFFmpeg(url: URL, lufs: Double, peakDBFS: Double) async throws {
        let analysis = try await AudioAnalyzer.analyze(url: url)
        let measured = try #require(analysis.integratedLoudness())
        #expect(abs(measured - lufs) < 0.3, "measured \(measured) LUFS")
        let peak = 20 * log10(Double(analysis.samplePeak()))
        #expect(abs(peak - peakDBFS) < 0.3, "peak \(peak) dBFS")
    }

    @Test func loudnessOfSubrange() async throws {
        let analysis = try await AudioAnalyzer.analyze(url: Fixtures.music)
        let measured = try #require(analysis.integratedLoudness(from: 2, to: 5))
        #expect(abs(measured - -18.7) < 0.3, "measured \(measured) LUFS")
    }

    @Test func waveformCoversDuration() async throws {
        let analysis = try await AudioAnalyzer.analyze(url: Fixtures.sample)
        #expect(abs(analysis.duration - 10) < 0.05)
        #expect(abs(Double(analysis.peaks.count) - 10 * AudioAnalysis.peakBinsPerSecond) <= 2)
        #expect(abs(Double(analysis.loudnessBlocks.count) - 100) <= 1)
    }

    @Test func silenceHasNoLoudness() {
        let analysis = AudioAnalysis(peaks: [0, 0], peakBinDuration: 0.005, loudnessBlocks: Array(repeating: 0, count: 20), duration: 2)
        #expect(analysis.integratedLoudness() == nil)
        #expect(analysis.samplePeak() == 0)
    }

    @Test func rejectsFileWithoutAudio() async throws {
        let url = Fixtures.temporaryURL("mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let ffmpeg = Process()
        ffmpeg.executableURL = URL(fileURLWithPath: "/usr/local/bin/ffmpeg")
        ffmpeg.arguments = ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=160x120:rate=10", "-t", "1", url.path]
        try ffmpeg.run()
        ffmpeg.waitUntilExit()
        await #expect(throws: AudioAnalysisError.self) { try await AudioAnalyzer.analyze(url: url) }
    }
}
