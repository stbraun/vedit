import AVFoundation
import Synchronization

/// Subtitles and chapters to put into an exported movie as tracks of their own.
struct MovieExtras: Sendable {
    var subtitles: [Subtitle] = []
    var chapters: [Chapter] = []

    var isEmpty: Bool { subtitles.isEmpty && chapters.isEmpty }
}

enum MovieTextTrackError: LocalizedError {
    case cannotAddTrack(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cannotAddTrack(let kind): "The \(kind) track can't be written to this file type."
        case .failed(let reason): "Adding subtitles or chapters failed: \(reason)"
        }
    }
}

/// Adds a subtitle track (3GPP timed text, which players can switch on and off) and a chapter
/// track to a movie. The movie is rewritten with its own tracks copied as they are (no
/// re-encoding) and then replaces the original file.
enum MovieTextTracks {
    /// One sample of a text track: what is shown from `start` to `end` (empty text shows nothing).
    struct TextSample: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
    }

    /// Subtitle samples covering 0...`duration` without gaps or overlaps: a subtitle is cut off
    /// where the next one starts, and the time between subtitles gets empty samples.
    static func subtitleSamples(_ subtitles: [Subtitle], duration: Double) -> [TextSample] {
        let sorted = subtitles.sorted { $0.start < $1.start }
        var samples: [TextSample] = []
        var cursor = 0.0
        for (index, subtitle) in sorted.enumerated() {
            let start = max(subtitle.start, cursor)
            let next = index + 1 < sorted.count ? sorted[index + 1].start : duration
            let end = min(subtitle.end, next, duration)
            guard end - start > 0.001 else { continue }
            if start - cursor > 0.001 { samples.append(TextSample(text: "", start: cursor, end: start)) }
            samples.append(TextSample(text: subtitle.text, start: start, end: end))
            cursor = end
        }
        if duration - cursor > 0.001 { samples.append(TextSample(text: "", start: cursor, end: duration)) }
        return samples
    }

    /// Chapter samples: each chapter lasts until the next one, the last until the end.
    static func chapterSamples(_ chapters: [Chapter], duration: Double) -> [TextSample] {
        let sorted = Captions(chapters: chapters).exportedChapters().filter { $0.time < duration }
        return sorted.enumerated().map { index, chapter in
            TextSample(text: chapter.title, start: chapter.time,
                       end: index + 1 < sorted.count ? sorted[index + 1].time : duration)
        }
    }

    static func add(_ extras: MovieExtras, to url: URL, fileType: AVFileType) async throws {
        guard !extras.isEmpty else { return }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.load(.tracks)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: temporary, fileType: fileType)
        var pumps: [Pump] = []
        var videoInput: AVAssetWriterInput?
        for track in tracks {
            let (formats, transform, language) = try await track.load(.formatDescriptions, .preferredTransform,
                                                                        .languageCode)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: formats.first)
            input.transform = transform
            input.expectsMediaDataInRealTime = false
            if let language { input.languageCode = language }
            guard writer.canAdd(input) else { throw MovieTextTrackError.failed("can't copy a \(track.mediaType.rawValue) track") }
            writer.add(input)
            if track.mediaType == .video, videoInput == nil { videoInput = input }
            pumps.append(Pump(input: input, source: .reader(output)))
        }

        if !extras.subtitles.isEmpty {
            let format = try textFormat(mediaType: kCMMediaType_Subtitle)
            let input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: format)
            input.languageCode = "und"
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MovieTextTrackError.cannotAddTrack("subtitle") }
            writer.add(input)
            let samples = try subtitleSamples(extras.subtitles, duration: duration).map { try sampleBuffer($0, format: format) }
            pumps.append(Pump(input: input, source: .samples(samples)))
        }
        if !extras.chapters.isEmpty {
            let format = try textFormat(mediaType: kCMMediaType_Text)
            let input = AVAssetWriterInput(mediaType: .text, outputSettings: nil, sourceFormatHint: format)
            input.marksOutputTrackAsEnabled = false
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MovieTextTrackError.cannotAddTrack("chapter") }
            writer.add(input)
            let association = AVAssetTrack.AssociationType.chapterList.rawValue
            guard let videoInput, videoInput.canAddTrackAssociation(withTrackOf: input, type: association) else {
                throw MovieTextTrackError.cannotAddTrack("chapter")
            }
            videoInput.addTrackAssociation(withTrackOf: input, type: association)
            let samples = try chapterSamples(extras.chapters, duration: duration).map { try sampleBuffer($0, format: format) }
            pumps.append(Pump(input: input, source: .samples(samples)))
        }

        guard reader.startReading() else {
            throw MovieTextTrackError.failed(reader.error?.localizedDescription ?? "the movie can't be read")
        }
        guard writer.startWriting() else {
            throw MovieTextTrackError.failed(writer.error?.localizedDescription ?? "the movie can't be written")
        }
        writer.startSession(atSourceTime: .zero)

        let job = Job(reader: reader, writer: writer, pumps: pumps)
        try await withTaskCancellationHandler {
            try await job.run()
        } onCancel: {
            job.cancel()
        }
        try Task.checkCancellation()
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }

    // MARK: Writing

    /// Feeds one writer input from a reader output or from prepared samples.
    private final class Pump: @unchecked Sendable {
        enum Source {
            case reader(AVAssetReaderTrackOutput)
            case samples([CMSampleBuffer])
        }

        let input: AVAssetWriterInput
        /// Set once the input is finished; only touched on `queue`.
        var isFinished = false
        private var source: Source
        private var index = 0
        let queue = DispatchQueue(label: "VEdit.MovieTextTracks.pump")

        init(input: AVAssetWriterInput, source: Source) {
            self.input = input
            self.source = source
        }

        /// The next sample, or nil at the end.
        func next() -> CMSampleBuffer? {
            switch source {
            case .reader(let output):
                return output.copyNextSampleBuffer()
            case .samples(let samples):
                guard index < samples.count else { return nil }
                defer { index += 1 }
                return samples[index]
            }
        }
    }

    /// Runs all pumps on their own queues (no thread waits) and finishes the file.
    private final class Job: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        let pumps: [Pump]
        private let state = Mutex<(remaining: Int, failure: String?, continuation: CheckedContinuation<Void, Error>?)>(
            (0, nil, nil))

        init(reader: AVAssetReader, writer: AVAssetWriter, pumps: [Pump]) {
            self.reader = reader
            self.writer = writer
            self.pumps = pumps
        }

        func run() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.withLock { $0 = (pumps.count, nil, continuation) }
                for pump in pumps {
                    pump.input.requestMediaDataWhenReady(on: pump.queue) { [self] in
                        while !pump.isFinished, pump.input.isReadyForMoreMediaData {
                            guard let sample = pump.next() else {
                                pump.isFinished = true
                                pump.input.markAsFinished()
                                pumpFinished(failure: reader.status == .failed
                                    ? reader.error?.localizedDescription ?? "reading failed" : nil)
                                return
                            }
                            if !pump.input.append(sample) {
                                pump.isFinished = true
                                pumpFinished(failure: writer.error?.localizedDescription ?? "writing failed")
                                return
                            }
                        }
                    }
                }
            }
        }

        func cancel() {
            reader.cancelReading()
            writer.cancelWriting()
            let continuation = state.withLock { state -> CheckedContinuation<Void, Error>? in
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(throwing: CancellationError())
        }

        private func pumpFinished(failure: String?) {
            let (done, firstFailure) = state.withLock { state -> (Bool, String?) in
                state.remaining -= 1
                if state.failure == nil { state.failure = failure }
                return (state.remaining == 0, state.failure)
            }
            guard done else { return }
            if let firstFailure {
                writer.cancelWriting()
                resume(.failure(MovieTextTrackError.failed(firstFailure)))
                return
            }
            writer.finishWriting { [self] in
                if writer.status == .completed {
                    resume(.success(()))
                } else {
                    resume(.failure(MovieTextTrackError.failed(writer.error?.localizedDescription ?? "writing failed")))
                }
            }
        }

        private func resume(_ result: Result<Void, Error>) {
            let continuation = state.withLock { state -> CheckedContinuation<Void, Error>? in
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(with: result)
        }
    }

    // MARK: Samples

    /// A 3GPP timed text sample description ('tx3g'): white centred text at the bottom.
    static func textFormat(mediaType: CMMediaType) throws -> CMFormatDescription {
        var data = Data()
        func u8(_ value: UInt8) { data.append(value) }
        func u16(_ value: UInt16) { data.append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xFF)]) }
        func u32(_ value: UInt32) { u16(UInt16(value >> 16)); u16(UInt16(value & 0xFFFF)) }
        let fontName = Array("Sans-Serif".utf8)
        // Box header, font count, font id, name length, name.
        let fontTableSize = UInt32(13 + fontName.count)
        // Header 8, reserved 6, data reference 2, flags 4, justification 2, background 4,
        // text box 8, style 12.
        let entrySize: UInt32 = 46
        let size = entrySize + fontTableSize

        u32(size)
        data.append(contentsOf: Array("tx3g".utf8))
        data.append(contentsOf: [UInt8](repeating: 0, count: 6))   // reserved
        u16(1)                                                      // data reference index
        u32(0)                                                      // display flags
        u8(1)                                                       // horizontal: centre
        u8(0xFF)                                                    // vertical: bottom (-1)
        u32(0)                                                      // background RGBA
        u16(0); u16(0); u16(0); u16(0)                              // default text box
        u16(0); u16(0); u16(1); u8(0); u8(18); u32(0xFFFF_FFFF)     // default style: font 1, 18 pt, white
        u32(fontTableSize)
        data.append(contentsOf: Array("ftab".utf8))
        u16(1); u16(1); u8(UInt8(fontName.count))
        data.append(contentsOf: fontName)

        var format: CMFormatDescription?
        let status = data.withUnsafeBytes { bytes in
            CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
                allocator: kCFAllocatorDefault, bigEndianTextDescriptionData: bytes.bindMemory(to: UInt8.self).baseAddress!,
                size: bytes.count, flavor: nil, mediaType: mediaType, formatDescriptionOut: &format)
        }
        guard status == noErr, let format else { throw MovieTextTrackError.failed("text format (\(status))") }
        return format
    }

    /// A text sample: the UTF-8 text after its 16-bit big-endian length.
    static func sampleBuffer(_ sample: TextSample, format: CMFormatDescription) throws -> CMSampleBuffer {
        let utf8 = Array(sample.text.utf8.prefix(Int(UInt16.max)))
        let bytes = [UInt8(utf8.count >> 8), UInt8(utf8.count & 0xFF)] + utf8
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block)
        guard status == kCMBlockBufferNoErr, let block else { throw MovieTextTrackError.failed("text sample (\(status))") }
        status = bytes.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: bytes.count)
        }
        guard status == kCMBlockBufferNoErr else { throw MovieTextTrackError.failed("text sample (\(status))") }

        let start = Timecode.time(seconds: sample.start)
        var timing = CMSampleTimingInfo(duration: Timecode.time(seconds: sample.end) - start,
                                        presentationTimeStamp: start, decodeTimeStamp: .invalid)
        var size = bytes.count
        var buffer: CMSampleBuffer?
        status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer)
        guard status == noErr, let buffer else { throw MovieTextTrackError.failed("text sample (\(status))") }
        return buffer
    }
}
