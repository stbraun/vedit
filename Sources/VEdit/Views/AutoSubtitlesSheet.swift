import Speech
import SwiftUI

/// Chooses the language and starts speech recognition for subtitles. A missing speech model is
/// only downloaded (by macOS, once) when asked.
struct AutoSubtitlesSheet: View {
    @Environment(EditorProject.self) private var project
    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoSubtitlesLanguage") private var languageID = ""
    @State private var languages: [Locale] = []
    @State private var installed: Set<String> = []
    @State private var replacing = true
    @State private var download: Double?
    @State private var problem: String?

    private var language: Locale? { languages.first { $0.identifier == languageID } }
    private var isInstalled: Bool { installed.contains(languageID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Subtitles from Speech").font(.title2.weight(.semibold))
            Text("VEdit listens to the clips and voice-overs (not the music) and writes what is said as subtitles. "
                 + "Recognition runs on this Mac; check and correct the text afterwards.")
                .fixedSize(horizontal: false, vertical: true)
            if languages.isEmpty {
                ProgressView().controlSize(.small)
            } else {
                Picker("Language", selection: $languageID) {
                    ForEach(languages, id: \.identifier) { locale in
                        Text(AutoSubtitles.name(locale) + (installed.contains(locale.identifier) ? "" : " (download needed)"))
                            .tag(locale.identifier)
                    }
                }
                Toggle("Replace the existing subtitles", isOn: $replacing)
                    .disabled(project.subtitles.isEmpty)
                if !isInstalled, language != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("macOS needs to download the speech model for this language once (from Apple). "
                             + "After that, recognition works without a network connection.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let download {
                            ProgressView(value: download) { Text("Downloading… \(Int(download * 100)) %") }
                        } else {
                            Button("Download Speech Model") { Task { await downloadModel() } }
                        }
                    }
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Subtitles") {
                    guard let language else { return }
                    let replacing = replacing
                    dismiss()
                    Task {
                        await project.addAutoSubtitles(locale: language, replacing: replacing)
                        project.inspectorTab = .subtitles
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(language == nil || !isInstalled || download != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { await loadLanguages() }
    }

    private func loadLanguages() async {
        guard SpeechTranscriber.isAvailable else {
            problem = AutoSubtitles.TranscriptionError.unavailable.localizedDescription
            languages = []
            return
        }
        let result = await AutoSubtitles.languages()
        installed = result.installed
        languages = result.supported
        if language == nil {
            let preferred = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
            languageID = preferred?.identifier ?? languages.first?.identifier ?? ""
        }
    }

    private func downloadModel() async {
        guard let language else { return }
        problem = nil
        do {
            guard let request = try await AutoSubtitles.needsDownload(language) else {
                installed.insert(languageID)
                return
            }
            download = 0
            let monitor = Task {
                while !Task.isCancelled {
                    download = request.progress.fractionCompleted
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            defer {
                monitor.cancel()
                download = nil
            }
            try await request.downloadAndInstall()
            installed.insert(languageID)
        } catch {
            problem = error.localizedDescription
        }
    }
}
