import AVFoundation
import Testing
@testable import VEdit

/// A click track: a short noise burst on every beat over a quiet hum.
enum ClickTrack {
    static func write(bpm: Double, firstBeat: Double, duration: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vedit-clicks-\(UUID()).wav")
        let rate = 44_100.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = AVAudioFrameCount(duration * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData?[0])
        var generator = SystemRandomNumberGenerator()
        let period = 60 / bpm
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            var value = 0.05 * sin(2 * .pi * 110 * t)
            let sinceBeat = t - firstBeat
            if sinceBeat >= 0 {
                let phase = sinceBeat.truncatingRemainder(dividingBy: period)
                if phase < 0.03 { value += Double.random(in: -0.8...0.8, using: &generator) * exp(-phase / 0.008) }
            }
            samples[i] = Float(value)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}

struct BeatDetectorTests {
    @Test func findsTheTempoAndPhaseOfRegularOnsets() throws {
        // 100 Hz envelope, a pulse every 0.6 s (100 BPM) from 0.3 s, with small noise.
        var onsets = [Float](repeating: 0, count: 2000)
        for i in onsets.indices { onsets[i] = Float.random(in: 0...0.02) }
        var beat = 30
        while beat < onsets.count { onsets[beat] = 1; beat += 60 }
        let grid = try #require(BeatDetector.beats(onsets: onsets))
        #expect(abs(grid.tempo - 100) < 2, "tempo \(grid.tempo)")
        let first = try #require(grid.times.first)
        #expect(abs(first - 0.3) < 0.015)
        #expect(grid.times.count >= 30)
        for time in grid.times {
            let offset = (time - 0.3).truncatingRemainder(dividingBy: 0.6)
            #expect(min(offset, 0.6 - offset) < 0.015, "beat at \(time)")
        }
    }

    @Test func silenceHasNoBeats() {
        #expect(BeatDetector.beats(onsets: [Float](repeating: 0, count: 1000)) == nil)
        #expect(BeatDetector.beats(onsets: [1, 0, 1]) == nil)
    }

    @Test func analysisFindsBeatsInAClickTrack() async throws {
        let url = try ClickTrack.write(bpm: 120, firstBeat: 0.25, duration: 8)
        defer { try? FileManager.default.removeItem(at: url) }
        let analysis = try await AudioAnalyzer.analyze(url: url)
        let grid = try #require(analysis.beats)
        #expect(abs(grid.tempo - 120) < 2, "tempo \(grid.tempo)")
        #expect(grid.times.count >= 14)
        for time in grid.times {
            let offset = (time - 0.25).truncatingRemainder(dividingBy: 0.5)
            #expect(min(abs(offset), 0.5 - abs(offset)) < 0.02, "beat at \(time)")
        }
    }
}

@MainActor
@Suite(.enabled(if: Fixtures.available, "run scripts/make-sample.sh"))
struct BeatEditingTests {
    @Test func clipsSplitAtTheMusicsBeats() async throws {
        let url = try ClickTrack.write(bpm: 120, firstBeat: 0.25, duration: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample])  // 10 s
        await project.setMusic(url: url)
        project.updateMusic(undoName: nil) { $0.loops = true }
        await project.analyses.waitUntilAnalyzed([url])
        let beats = project.musicBeats
        #expect(beats.count >= 16, "beats repeat with the looping music: \(beats.count)")
        #expect(beats.allSatisfy { $0 < 10 })
        #expect(project.snapTargets(playhead: nil).contains { abs($0 - beats[3]) < 1e-9 })

        let id = try #require(project.clips.first?.id)
        let undoName = project.undoActionName
        let cuts = project.splitAtBeats(id, every: 4)
        #expect(cuts >= 4 && project.clips.count == cuts + 1)
        // Each cut lies on a beat.
        for segment in project.segments.dropFirst() {
            #expect(beats.contains { abs($0 - segment.start.seconds) < 0.05 }, "cut at \(segment.start.seconds)")
        }
        #expect(project.undoActionName == "Split at Beats")
        project.undo()
        #expect(project.clips.count == 1 && project.undoActionName == undoName)
    }

    @Test func markersMoveWithEditsAndAreSaved() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.sample, Fixtures.sampleB])  // 10 s + 4 s
        let marker = try #require(project.addMarker(at: 12))
        #expect(project.addMarker(at: 12.005) == marker, "one marker per moment")
        project.updateMarker(marker, undoName: "Marker Note") {
            $0.note = "Check the sound"
            $0.tint = .blue
        }
        project.addMarker(at: 3)
        #expect(project.markers.map(\.time) == [3, 12])
        #expect(project.marker(after: 3)?.id == marker && project.marker(before: 3) == nil)

        // Trimming 2 s off the first clip moves the marker in the second clip along.
        project.trim(project.clips[0].id, to: CMTimeRange(start: Timecode.time(seconds: 2), end: Timecode.time(seconds: 10)))
        let moved = try #require(project.markers.first { $0.id == marker })
        #expect(abs(moved.time - 10) < 0.01, "\(moved.time)")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vedit-markers-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("markers.veditproj")
        try project.save(to: url)
        let reopened = EditorProject()
        await reopened.openProject(at: url)
        #expect(reopened.markers == project.markers)
        #expect(reopened.markers.last?.note == "Check the sound" && reopened.markers.last?.tint == .blue)

        project.removeAllMarkers()
        #expect(project.markers.isEmpty)
        project.undo()
        #expect(project.markers.count == 2)
    }
}
