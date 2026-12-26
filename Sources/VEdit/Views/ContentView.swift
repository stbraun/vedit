import SwiftUI

struct ContentView: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @State private var isDropTargeted = false

    var body: some View {
        @Bindable var project = project

        Group {
            if let clip = project.selectedClip {
                VStack(spacing: 0) {
                    PlayerView(player: player.player)
                        .frame(minHeight: 200, maxHeight: .infinity)
                        .background(.black)
                    Divider()
                    TransportBar()
                    Divider()
                    TimelineView(clip: clip)
                        .id(clip.id)
                }
            } else {
                emptyState
            }
        }
        .overlay {
            if project.isLoading {
                ProgressView("Loading…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            Task { await project.open(url: url) }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .fileImporter(isPresented: $project.isImporterPresented, allowedContentTypes: Clip.supportedTypes) { result in
            if case .success(let url) = result {
                Task { await project.open(url: url) }
            }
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
            Task { await project.open(url: url) }
        }
        .onChange(of: project.selectedClipID, initial: true) {
            if let clip = project.selectedClip { player.load(clip) }
        }
        .navigationTitle(project.selectedClip?.name ?? "VEdit")
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Video", systemImage: "film.stack")
        } description: {
            Text("Open a QuickTime movie (.mov) or drop one here.")
        } actions: {
            Button("Open…") { project.isImporterPresented = true }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
