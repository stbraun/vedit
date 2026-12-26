import SwiftUI

/// The popover for a marker's note and colour.
struct MarkerEditor: View {
    @Environment(EditorProject.self) private var project
    let marker: Marker
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Marker at \(Timecode.string(for: Timecode.time(seconds: marker.time), fps: project.outputFormat.frameRate))")
                .font(.headline)
            TextField("Note", text: $note, axis: .vertical)
                .lineLimit(2...5)
                .frame(width: 240)
                .onSubmit(save)
            Picker("Colour", selection: Binding(
                get: { marker.tint },
                set: { tint in project.updateMarker(marker.id, undoName: "Marker Colour") { $0.tint = tint } })) {
                ForEach(Marker.Tint.allCases, id: \.self) { tint in
                    Image(systemName: "circle.fill").foregroundStyle(tint.color).tag(tint)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Button("Remove", role: .destructive) { project.removeMarker(marker.id) }
                Spacer()
                Button("Done", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .onAppear { note = marker.note }
        .onDisappear(perform: save)
    }

    private func save() {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        project.updateMarker(marker.id, undoName: "Marker Note") { $0.note = trimmed }
    }
}

/// "Split at Beats" for the selected clips: every beat, every second beat or every bar.
struct BeatSplitMenu: View {
    @Environment(EditorProject.self) private var project

    var body: some View {
        Menu("Split Selected Clips at Beats") {
            Button("Every Beat") { split(every: 1) }
            Button("Every 2nd Beat") { split(every: 2) }
            Button("Every 4th Beat") { split(every: 4) }
        }
        .disabled(project.musicBeats.isEmpty || project.selectedClipIDs.isEmpty)
    }

    private func split(every: Int) {
        let ids = project.clips.map(\.id).filter { project.selectedClipIDs.contains($0) }
        for id in ids { project.splitAtBeats(id, every: every) }
    }
}
