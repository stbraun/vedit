import AVFoundation
import Speech
import Testing
@testable import VEdit

struct SubtitleGroupingTests {
    private func words(_ text: String, start: Double = 0, step: Double = 0.3) -> [AutoSubtitles.Word] {
        text.split(separator: " ").enumerated().map { index, word in
            AutoSubtitles.Word(text: String(word), start: start + Double(index) * step, end: start + Double(index) * step + 0.25)
        }
    }

    @Test func pausesAndSentencesStartNewSubtitles() {
        let all = words("Hello there. How are you today?") + words("Fine thanks", start: 5)
        let subtitles = AutoSubtitles.subtitles(from: all)
        #expect(subtitles.map(\.text) == ["Hello there. How are you today?", "Fine thanks"])
        #expect(subtitles[1].start == 5)
        #expect(subtitles.allSatisfy { $0.duration >= 1 }, "short ones are held a little")
    }

    @Test func longSpeechIsSplitIntoTwoLineSubtitles() {
        let text = Array(repeating: "word", count: 60).joined(separator: " ")
        let subtitles = AutoSubtitles.subtitles(from: words(text, step: 0.2))
        #expect(subtitles.count > 1)
        for subtitle in subtitles {
            let lines = subtitle.text.split(separator: "\n")
            #expect(lines.count <= 2)
            #expect(lines.allSatisfy { $0.count <= 42 }, "\(subtitle.text)")
            #expect(subtitle.duration <= 6.01)
        }
        #expect(zip(subtitles, subtitles.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-9 }, "no overlaps")
    }

    @Test func lineBreakNearTheMiddle() {
        #expect(AutoSubtitles.lines(["short"], maxCharactersPerLine: 3) == "short")
        let text = AutoSubtitles.lines("the quick brown fox jumps over the lazy dog again and again".split(separator: " ").map(String.init),
                                       maxCharactersPerLine: 42)
        let lines = text.split(separator: "\n")
        #expect(lines.count == 2 && abs(lines[0].count - lines[1].count) <= 6)
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct AutoSubtitleRecognitionTests {
    @Test func speechAudioCoversTheTimelineWithoutMusic() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])
        await project.setMusic(url: Fixtures.music)
        let url = Fixtures.temporaryURL("m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try await AutoSubtitles.writeSpeechAudio(of: project.snapshot, analyses: project.analyses, to: url)
        let asset = AVURLAsset(url: url)
        #expect(abs(try await asset.load(.duration).seconds - 14) < 0.1)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
    }

    /// Synthesized speech → recognized words. Skipped when the English speech model isn't installed.
    @Test func recognizesSynthesizedSpeech() async throws {
        guard SpeechTranscriber.isAvailable,
              await SpeechTranscriber.installedLocales.contains(where: { $0.identifier.hasPrefix("en") }) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await Self.synthesize("Hello world. This is a test of the subtitles.", to: url)
        let words = try await AutoSubtitles.words(in: url, locale: Locale(identifier: "en_US"))
        let text = words.map(\.text).joined(separator: " ").lowercased()
        #expect(text.contains("hello") && text.contains("test"), "\(text)")
        #expect(zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start })
    }

    private static func synthesize(_ text: String, to url: URL) async throws {
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        final class Writer: @unchecked Sendable {
            var file: AVAudioFile?
            var error: Error?
        }
        let writer = Writer()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var finished = false
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    if !finished {
                        finished = true
                        continuation.resume()
                    }
                    return
                }
                do {
                    if writer.file == nil { writer.file = try AVAudioFile(forWriting: url, settings: pcm.format.settings) }
                    try writer.file?.write(from: pcm)
                } catch {
                    writer.error = error
                }
            }
        }
        if let error = writer.error { throw error }
        writer.file = nil
    }
}
