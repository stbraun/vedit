import AVFoundation
import Speech

/// Subtitles from the timeline's speech, recognized on this Mac (`SpeechAnalyzer`).
enum AutoSubtitles {
    struct Word: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
    }

    enum TranscriptionError: LocalizedError {
        case unavailable
        case unsupportedLanguage(String)
        case noSpeech
        case modelNotInstalled(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: "Speech recognition isn't available on this Mac."
            case .unsupportedLanguage(let name): "Speech recognition doesn't support \(name)."
            case .noSpeech: "No speech was recognized."
            case .modelNotInstalled(let name): "The speech model for \(name) isn't installed yet."
            }
        }
    }

    /// Line length and timing limits for subtitles made from words.
    struct Layout: Sendable {
        var maxCharactersPerLine = 42
        var maxLines = 2
        var maxDuration = 6.0
        /// A pause this long starts a new subtitle.
        var pause = 0.7
        /// Subtitles stay at least this long (if the next one leaves room).
        var minDuration = 1.0
    }

    // MARK: Words to subtitles

    /// Groups words into subtitles of at most two lines, broken at pauses, sentence ends and
    /// the length limits.
    static func subtitles(from words: [Word], layout: Layout = Layout()) -> [Subtitle] {
        var groups: [[Word]] = []
        var current: [Word] = []
        func length(_ words: [Word]) -> Int { words.map(\.text.count).reduce(0, +) + max(words.count - 1, 0) }
        for word in words where !word.text.isEmpty {
            if let last = current.last {
                let sentenceEnded = last.text.last.map { ".?!".contains($0) } ?? false
                if word.start - last.end > layout.pause
                    || !fits((current + [word]).map(\.text), layout: layout)
                    || word.end - current[0].start > layout.maxDuration
                    || (sentenceEnded && length(current) > layout.maxCharactersPerLine / 2) {
                    groups.append(current)
                    current = []
                }
            }
            current.append(word)
        }
        if !current.isEmpty { groups.append(current) }

        var subtitles = groups.map { group in
            Subtitle(text: lines(group.map(\.text), maxCharactersPerLine: layout.maxCharactersPerLine),
                     start: group[0].start, duration: max(group[group.count - 1].end - group[0].start, Subtitle.minDuration))
        }
        for index in subtitles.indices {
            let next = index + 1 < subtitles.count ? subtitles[index + 1].start : .infinity
            // Short subtitles stay a little longer; none runs into the next one.
            let duration = max(subtitles[index].duration, layout.minDuration)
            subtitles[index].duration = max(min(duration, next - subtitles[index].start), 0.05)
        }
        return subtitles
    }

    /// Whether the words wrap into at most `maxLines` lines of `maxCharactersPerLine`.
    static func fits(_ words: [String], layout: Layout) -> Bool {
        var lines = 1, width = 0
        for word in words {
            if width == 0 {
                width = word.count
            } else if width + 1 + word.count <= layout.maxCharactersPerLine {
                width += 1 + word.count
            } else {
                lines += 1
                width = word.count
            }
            if lines > layout.maxLines { return false }
        }
        return true
    }

    /// The words on one line, or split into two lines near the middle when too long.
    static func lines(_ words: [String], maxCharactersPerLine: Int) -> String {
        let text = words.joined(separator: " ")
        guard text.count > maxCharactersPerLine, words.count > 1 else { return text }
        // The most even split whose lines both fit (any split if none does).
        var best = 1, bestDifference = Int.max, bestFits = false
        for split in 1..<words.count {
            let first = words[..<split].joined(separator: " ").count
            let second = words[split...].joined(separator: " ").count
            let lineFits = first <= maxCharactersPerLine && second <= maxCharactersPerLine
            if lineFits && !bestFits { bestDifference = Int.max }
            if (lineFits || !bestFits) && abs(first - second) < bestDifference {
                bestFits = lineFits
                bestDifference = abs(first - second)
                best = split
            }
        }
        return words[..<best].joined(separator: " ") + "\n" + words[best...].joined(separator: " ")
    }

    // MARK: Recognition

    /// The languages speech recognition supports, and which of them are on this Mac already.
    static func languages() async -> (supported: [Locale], installed: Set<String>) {
        let supported = await SpeechTranscriber.supportedLocales
        let installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
        return (supported.sorted { name($0) < name($1) }, installed)
    }

    static func name(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }

    /// Whether macOS must download the speech model for `locale` first.
    static func needsDownload(_ locale: Locale) async throws -> AssetInstallationRequest? {
        try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)])
    }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    /// Recognizes the speech in an audio file; word times are seconds into the file.
    static func words(in url: URL, locale: Locale, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws
        -> [Word] {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unavailable }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriptionError.unsupportedLanguage(name(locale))
        }
        let transcriber = transcriber(supported)
        // Downloading is the user's decision (see `needsDownload`); never done silently here.
        guard try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) == nil else {
            throw TranscriptionError.modelNotInstalled(name(supported))
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.processingFormat.sampleRate

        let collector = Task {
            var words: [Word] = []
            for try await result in transcriber.results {
                words += Self.words(from: result)
                if duration > 0 { progress(min(result.range.end.seconds / duration, 1)) }
            }
            return words
        }
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        return try await collector.value
    }

    /// The words of one result with their times (from the time attributes, or spread evenly).
    static func words(from result: SpeechTranscriber.Result) -> [Word] {
        var words: [Word] = []
        let text = result.text
        for run in text.runs {
            let piece = String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self], range.duration.seconds > 0 {
                // A run may hold several words (or punctuation); keep its time.
                let parts = piece.split(separator: " ").map(String.init)
                let step = range.duration.seconds / Double(parts.count)
                for (index, part) in parts.enumerated() {
                    words.append(Word(text: part, start: range.start.seconds + Double(index) * step,
                                      end: range.start.seconds + Double(index + 1) * step))
                }
            } else if let last = words.last, piece.allSatisfy({ $0.isPunctuation }) {
                words[words.count - 1].text = last.text + piece
            } else {
                words.append(Word(text: piece, start: .nan, end: .nan))
            }
        }
        // Words without times share the result's range.
        if words.contains(where: { $0.start.isNaN }) {
            let range = result.range
            let step = range.duration.seconds / Double(max(words.count, 1))
            for index in words.indices {
                words[index].start = range.start.seconds + Double(index) * step
                words[index].end = words[index].start + step
            }
        }
        return words
    }

    // MARK: The timeline's speech

    /// Writes the sound of the timeline (clips, overlays and voice-overs as mixed, without the
    /// music) to an audio file, so its times are timeline times.
    @MainActor
    static func writeSpeechAudio(of project: ProjectSnapshot, analyses: AudioAnalysisStore, to url: URL) async throws {
        var speech = project
        speech.music = nil
        let sequence = try await SequenceBuilder.build(speech)
        guard let session = AVAssetExportSession(asset: sequence.composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw ExportError.cannotCreateSession
        }
        session.audioMix = AudioMixBuilder.build(for: sequence, project: speech, analyses: analyses)
        session.audioTimePitchAlgorithm = .spectral
        try? FileManager.default.removeItem(at: url)
        try await session.export(to: url, as: .m4a)
    }
}
