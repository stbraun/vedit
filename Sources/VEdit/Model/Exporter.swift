import AVFoundation
import Observation
import UniformTypeIdentifiers

enum ExportPreset: String, CaseIterable, Identifiable {
    case passthrough
    case h264
    case hevc
    case prores

    var id: String { rawValue }

    var title: String {
        switch self {
        case .passthrough: "Original quality (no re-encoding)"
        case .h264: "H.264, highest quality"
        case .hevc: "HEVC (H.265), highest quality"
        case .prores: "Apple ProRes 422 (large files, for further editing)"
        }
    }

    /// ProRes only goes into QuickTime movies.
    func supports(_ container: ExportContainer) -> Bool {
        self != .prores || container == .mov
    }

    var avPreset: String {
        switch self {
        case .passthrough: AVAssetExportPresetPassthrough
        case .h264: AVAssetExportPresetHighestQuality
        case .hevc: AVAssetExportPresetHEVCHighestQuality
        case .prores: AVAssetExportPresetAppleProRes422LPCM
        }
    }
}

/// The file the export is written to.
enum ExportContainer: String, CaseIterable, Identifiable {
    case mov, mp4

    var id: String { rawValue }
    var title: String { self == .mov ? "QuickTime (.mov)" : "MPEG-4 (.mp4)" }
    var fileExtension: String { rawValue }
    var fileType: AVFileType { self == .mov ? .mov : .mp4 }
    var contentType: UTType { self == .mov ? .quickTimeMovie : .mpeg4Movie }
}

enum ExportError: LocalizedError {
    case cannotCreateSession
    case passthroughNotPossible
    case audioNeedsReencoding
    case videoNeedsReencoding
    case unsupportedContainer(ExportContainer)

    var errorDescription: String? {
        switch self {
        case .cannotCreateSession: "The export could not be started with the chosen format."
        case .passthroughNotPossible:
            "The clips differ from each other or from the chosen output format, so they must be re-encoded."
        case .unsupportedContainer(let container):
            "This encoding can't be written to \(container.title). Choose QuickTime (.mov) or another encoding."
        case .videoNeedsReencoding:
            "The picture has been changed (processing, speed, transitions or titles), so the video must be re-encoded."
        case .audioNeedsReencoding:
            "The audio has been changed (levels, fades, normalization or music), so the video must be re-encoded."
        }
    }
}

/// Writes a joined sequence to a .mov file and publishes progress.
@MainActor
@Observable
final class Exporter {
    enum State: Equatable {
        case idle
        case exporting(progress: Double)
        case finished(URL)
        case failed(String)
        case cancelled
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var task: Task<Void, Never>?

    var isExporting: Bool {
        if case .exporting = state { true } else { false }
    }

    func start(_ project: ProjectSnapshot, analyses: AudioAnalysisStore, format: OutputFormat,
               preset: ExportPreset, container: ExportContainer = .mov, extras: MovieExtras = MovieExtras(),
               to url: URL) {
        task?.cancel()
        state = .exporting(progress: 0)
        task = Task {
            do {
                try await Self.export(project, analyses: analyses, format: format, preset: preset,
                                      container: container, extras: extras, to: url) { [weak self] progress in
                    self?.state = .exporting(progress: progress)
                }
                state = .finished(url)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: url)
                state = .cancelled
            } catch {
                try? FileManager.default.removeItem(at: url)
                state = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func reset() {
        task?.cancel()
        task = nil
        state = .idle
    }

    static func export(
        clips: [Clip], format: OutputFormat? = nil, preset: ExportPreset, to url: URL,
        progress: @escaping @MainActor (Double) -> Void = { _ in }
    ) async throws {
        try await export(ProjectSnapshot(clips: clips), format: format, preset: preset, to: url, progress: progress)
    }

    /// Joins the project at `format` (default: the largest clip's) with its audio mix and writes
    /// it to `url`, replacing any existing file. Waits for loudness analysis if normalization is on.
    static func export(
        _ project: ProjectSnapshot, analyses: AudioAnalysisStore = AudioAnalysisStore(),
        format: OutputFormat? = nil, preset: ExportPreset, container: ExportContainer = .mov,
        extras: MovieExtras = MovieExtras(), to url: URL,
        progress: @escaping @MainActor (Double) -> Void = { _ in }
    ) async throws {
        guard preset.supports(container) else { throw ExportError.unsupportedContainer(container) }
        let sequence = try await SequenceBuilder.build(project, format: format)
        if preset == .passthrough {
            guard sequence.isPassthroughCompatible else { throw ExportError.passthroughNotPossible }
            guard !project.hasVideoChanges else { throw ExportError.videoNeedsReencoding }
            guard !project.hasAudioChanges else { throw ExportError.audioNeedsReencoding }
        }
        if project.normalization.isEnabled {
            await analyses.waitUntilAnalyzed(AudioMixBuilder.analyzedURLs(project))
            try Task.checkCancellation()
        }
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset.avPreset, with: sequence.composition,
                                                       outputFileType: container.fileType)
        else { throw ExportError.unsupportedContainer(container) }
        guard let session = AVAssetExportSession(asset: sequence.composition, presetName: preset.avPreset) else {
            throw ExportError.cannotCreateSession
        }
        if preset != .passthrough {
            session.videoComposition = sequence.videoComposition
            session.audioMix = AudioMixBuilder.build(for: sequence, project: project, analyses: analyses)
            session.audioTimePitchAlgorithm = .spectral
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }

        // Adding subtitles and chapters rewrites the file afterwards: the last few percent.
        let share = extras.isEmpty ? 1.0 : 0.95
        let states = session.states(updateInterval: 0.1)
        let monitor = Task { @MainActor in
            for await state in states {
                if case .exporting(let p) = state { progress(p.fractionCompleted * share) }
            }
        }
        defer { monitor.cancel() }
        try await session.export(to: url, as: container.fileType)
        monitor.cancel()
        if !extras.isEmpty {
            try await MovieTextTracks.add(extras, to: url, fileType: container.fileType)
        }
        progress(1)
    }
}
