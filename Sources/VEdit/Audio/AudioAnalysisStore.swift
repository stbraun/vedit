import Foundation
import Observation

/// Runs and caches one audio analysis per file, in the background.
@MainActor
@Observable
final class AudioAnalysisStore {
    enum State: Equatable {
        case analyzing
        case ready(AudioAnalysis)
        case unavailable(String)
    }

    private(set) var states: [URL: State] = [:]
    /// Increases whenever an analysis finishes, so dependent values can be recomputed.
    private(set) var revision = 0

    @ObservationIgnored private var tasks: [URL: Task<Void, Never>] = [:]

    func state(for url: URL) -> State? { states[url] }

    func analysis(for url: URL) -> AudioAnalysis? {
        if case .ready(let analysis) = states[url] { analysis } else { nil }
    }

    /// Starts analyzing `url` unless it has been done or is in progress.
    func request(_ url: URL) {
        guard states[url] == nil else { return }
        states[url] = .analyzing
        tasks[url] = Task {
            do {
                states[url] = .ready(try await AudioAnalyzer.analyze(url: url))
            } catch {
                states[url] = .unavailable(error.localizedDescription)
            }
            tasks[url] = nil
            revision += 1
        }
    }

    /// Waits until all of `urls` are analyzed (or failed), starting any that weren't requested.
    func waitUntilAnalyzed(_ urls: [URL]) async {
        for url in urls {
            request(url)
            await tasks[url]?.value
        }
    }
}
