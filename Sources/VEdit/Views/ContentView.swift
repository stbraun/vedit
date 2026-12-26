import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @State private var isDropTargeted = false
    @State private var playbackClipIDs: Set<Clip.ID> = []
    @State private var trimPreview = TrimPreview()
    @State private var sequence: JoinedSequence?
    @AppStorage("showInspector") private var showInspector = true
    @AppStorage(ScopesView.visibleKey) private var showScopes = false
    @AppStorage(MediaBinView.visibleKey) private var showMediaBin = false

    var body: some View {
        @Bindable var project = project

        content
            .environment(trimPreview)
            .overlay { loadingOverlay }
            .overlay { dropHighlight }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                Task { await ProjectDocument.receive(urls, into: project) }
                return true
            } isTargeted: { isDropTargeted = $0 }
            .fileImporter(isPresented: $project.isImporterPresented,
                          allowedContentTypes: importTypes,
                          allowsMultipleSelection: project.importMode != .music) { result in
                if case .success(let urls) = result {
                    Task { await project.importPicked(urls: urls) }
                }
            }
            .sheet(isPresented: $project.isExportPresented) {
                ExportSheet()
            }
            .sheet(isPresented: $project.isGIFExportPresented) {
                GIFExportSheet()
            }
            .alert("Something went wrong",
                   isPresented: Binding(get: { project.errorMessage != nil },
                                        set: { if !$0 { project.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(project.errorMessage ?? "")
            }
            // Files opened from Finder ("Open With", double-click, dock drop).
            .onOpenURL { url in
                Task { await ProjectDocument.receive([url], into: project) }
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
            .background(WindowDocumentState(project: project, url: project.projectURL, isEdited: project.hasUnsavedChanges))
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
            HStack(spacing: 0) {
                if showMediaBin {
                    MediaBinView()
                        .frame(width: 240)
                    Divider()
                }
                PlayerView(player: player.player)
                    .frame(minHeight: 200, maxHeight: .infinity)
                    .background(.black)
                    .overlay { trimOverlay }
                    .overlay {
                        if let target = project.followRequest {
                            SubjectPickerView(target: target, aspect: project.outputFormat.size.cgSize.width
                                              / max(project.outputFormat.size.cgSize.height, 1))
                        }
                    }
                if showScopes {
                    Divider()
                    ScopesView()
                        .frame(width: 280)
                }
            }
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
        project.isEmpty && project.projectURL == nil ? "VEdit" : project.displayName
    }

    /// Open… also opens projects; music and overlays take media only.
    private var importTypes: [UTType] {
        switch project.importMode {
        case .music, .voiceOver: MusicTrack.supportedTypes
        case .replace: [ProjectFile.contentType] + Clip.supportedTypes
        case .append, .overlay: Clip.supportedTypes
        case .bin: Clip.supportedTypes + MusicTrack.supportedTypes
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
            if let second = trimPreview.secondCaption {
                HStack(spacing: 2) {
                    trimFrame(trimPreview.image, caption: caption)
                    trimFrame(trimPreview.secondImage, caption: second)
                }
                .background(Color.black)
                .allowsHitTesting(false)
            } else {
                trimFrame(trimPreview.image, caption: caption)
                    .allowsHitTesting(false)
            }
        }
    }

    private func trimFrame(_ image: CGImage?, caption: String) -> some View {
        ZStack(alignment: .bottom) {
            Color.black
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            }
            Text(caption)
                .font(.system(trimPreview.isTwoUp ? .body : .title3, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                .padding(.bottom, 14)
        }
    }

    @ViewBuilder
    private var loadingOverlay: some View {
        if let activity = project.activity {
            VStack(spacing: 8) {
                if let progress = activity.progress {
                    ProgressView(value: progress) { Text(activity.message) }
                } else {
                    ProgressView(activity.message)
                }
            }
            .frame(width: 280)
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        } else if project.isLoading {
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
            Text("Open one or more movies (.mov, .mp4, .m4v) or images, or drop them here. They are joined in order.")
        } actions: {
            Button("Open…") { project.requestImport(.replace) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
