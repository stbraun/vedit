import Foundation
import Observation

/// The editing session: an ordered list of clips. Phase 1 holds a single clip;
/// joining (phase 2) builds a composition from `clips` in order.
@MainActor
@Observable
final class EditorProject {
    private(set) var clips: [Clip] = []
    var selectedClipID: Clip.ID?
    private(set) var isLoading = false
    var errorMessage: String?
    var isImporterPresented = false

    var selectedClip: Clip? {
        clips.first { $0.id == selectedClipID } ?? clips.first
    }

    /// Opens a video, replacing the current clip. Errors are reported through `errorMessage`.
    func open(url: URL) async {
        isLoading = true
        defer { isLoading = false }

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let clip = try await Clip.load(from: url)
            clips = [clip]
            selectedClipID = clip.id
            errorMessage = nil
        } catch {
            errorMessage = "“\(url.lastPathComponent)”: \(error.localizedDescription)"
        }
    }
}
