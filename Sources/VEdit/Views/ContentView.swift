import AVFoundation
import SwiftUI

struct ContentView: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @State private var isDropTargeted = false
    @State private var playbackClipIDs: Set<Clip.ID> = []
    @State private var trimPreview = TrimPreview()
    @State private var sequence: JoinedSequence?
    @AppStorage("showInspector") private var showInspector = true

    var body: some View {
        @Bindable var project = project

        content
            .environment(trimPreview)
            .overlay { loadingOverlay }
            .overlay { dropHighlight }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                Task { await project.receive(urls: urls) }
                return true
            } isTargeted: { isDropTargeted = $0 }
            .fileImporter(isPresented: $project.isImporterPresented,
                          allowedContentTypes: project.importMode == .music ? MusicTrack.supportedTypes : Clip.supportedTypes,
                          allowsMultipleSelection: project.importMode != .music) { result in
                if case .success(let urls) = result {
                    Task { await project.importPicked(urls: urls) }
                }
            }
            .sheet(isPresented: $project.isExportPresented) {
                ExportSheet()
            }
            .alert("Could not open video",
                   isPresented: Binding(get: { project.errorMessage != nil },
                                        set: { if !$0 { project.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(project.errorMessage ?? "")
            }
            // Files opened from Finder ("Open With", double-click, dock drop).
            .onOpenURL { url in
                Task { await project.receive(urls: [url]) }
            }
            .task(id: project.sequenceKey) {
                await rebuildPlayback()
            }
            .task(id: project.audioKey) {
                // Level changes only swap the audio mix; playback continues.
                if let sequence { player.setAudioMix(audioMix(for: sequence)) }
            }
            .task(id: project.videoKey) {
                // Picture settings and titles only swap the video composition.
                guard let current = sequence else { return }
                let updated = current.withVideoComposition(for: project.snapshot)
                sequence = updated
                player.setVideoComposition(updated.videoComposition)
            }
            .navigationTitle(title)
    }

    @ViewBuilder
    private var content: some View {
        if project.isEmpty {
            emptyState
        } else {
            editor
                .inspector(isPresented: $showInspector) {
                    InspectorView()
                        .inspectorColumnWidth(min: 300, ideal: 340, max: 440)
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button { showInspector.toggle() } label: {
                            Label("Inspector", systemImage: "slider.horizontal.3")
                        }
                        .help("Show or hide the inspector (⌥⌘I)")
                        .keyboardShortcut("i", modifiers: [.command, .option])
                    }
                }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            PlayerView(player: player.player)
                .frame(minHeight: 200, maxHeight: .infinity)
                .background(.black)
                .overlay { trimOverlay }
            Divider()
            TransportBar()
            Divider()
            TimelineView()
        }
    }

    private func audioMix(for sequence: JoinedSequence) -> AVAudioMix? {
        AudioMixBuilder.build(for: sequence, project: project.snapshot, analyses: project.analyses)
    }

    private var title: String {
        switch project.clips.count {
        case 0: "VEdit"
        case 1: project.clips[0].name
        default: "\(project.clips[0].name) + \(project.clips.count - 1) more"
        }
    }

    /// Re-joins the clips for playback whenever their order or ranges change. The playhead stays
    /// put when the project was edited, and starts at zero when it was replaced by new files.
    private func rebuildPlayback() async {
        let clips = project.clips
        guard !clips.isEmpty else {
            player.unload()
            playbackClipIDs = []
            sequence = nil
            return
        }
        let ids = Set(clips.map(\.id))
        let keepPosition = !ids.isDisjoint(with: playbackClipIDs)
        do {
            let sequence = try await SequenceBuilder.build(project.snapshot, format: project.outputFormat)
            guard !Task.isCancelled else { return }
            player.load(sequence, audioMix: audioMix(for: sequence), keepPosition: keepPosition)
            self.sequence = sequence
            playbackClipIDs = ids
            if let time = project.pendingPlayhead {
                project.pendingPlayhead = nil
                player.seek(to: time)
            }
        } catch {
            project.errorMessage = error.localizedDescription
        }
    }

    /// The frame at the trim point while a trim handle is dragged.
    @ViewBuilder
    private var trimOverlay: some View {
        if let caption = trimPreview.caption {
            ZStack(alignment: .bottom) {
                Color.black
                if let image = trimPreview.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                }
                Text(caption)
                    .font(.system(.title3, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                    .padding(.bottom, 14)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var loadingOverlay: some View {
        if project.isLoading {
            ProgressView("Loading…")
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private var dropHighlight: some View {
        if isDropTargeted {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .padding(4)
                .allowsHitTesting(false)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Video", systemImage: "film.stack")
        } description: {
            Text("Open one or more QuickTime movies (.mov) or drop them here. They are joined in order.")
        } actions: {
            Button("Open…") { project.requestImport(.replace) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
