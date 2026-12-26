import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Subtitles (list, editor, SRT import and export, burn-in) and chapter markers.
struct SubtitleInspector: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @FocusState private var editingField: Field?
    @State private var isTranscribing = false

    private enum Field: Hashable {
        case subtitle
        case chapter(Chapter.ID)
    }

    var body: some View {
        Form {
            subtitleList
            if let subtitle = project.selectedSubtitle {
                editor(subtitle)
            }
            burnInSection
            chapterSection
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isTranscribing) { AutoSubtitlesSheet() }
        .onChange(of: editingField) { _, field in
            switch field {
            case .subtitle: project.registerUndo("Edit Subtitle")
            case .chapter: project.registerUndo("Rename Chapter")
            case nil: break
            }
        }
    }

    private var playhead: Double { player.currentTime.seconds }

    // MARK: Subtitles

    private var subtitleList: some View {
        Section("Subtitles") {
            if project.subtitles.isEmpty {
                Text("Subtitles show dialogue at the bottom of the picture. Add them at the playhead, import an SRT file, "
                     + "or let VEdit write them from the speech (More › Subtitles from Speech…).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(project.subtitles) { subtitle in
                Button {
                    project.selectedSubtitleID = subtitle.id
                    player.seek(toSeconds: subtitle.start)
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Timecode.rulerLabel(seconds: subtitle.start, showTenths: true))
                            .monospacedDigit().foregroundStyle(.secondary)
                        Text(subtitle.text.isEmpty ? "(empty)" : subtitle.text).lineLimit(2)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
                .listRowBackground(subtitle.id == project.selectedSubtitleID ? Color.accentColor.opacity(0.25) : nil)
            }
            HStack {
                Button("Add at Playhead") { project.addSubtitle(at: playhead) }
                    .disabled(project.isEmpty)
                Spacer()
                Menu("More") {
                    Button("Subtitles from Speech…") { isTranscribing = true }
                        .disabled(project.isEmpty || project.activity != nil)
                    Divider()
                    Button("Import SRT…") { importSRT() }
                        .disabled(project.isEmpty)
                    Button("Export SRT…") { exportSRT() }
                        .disabled(project.subtitles.isEmpty)
                    Divider()
                    Button("Remove All Subtitles", role: .destructive) { project.removeAllSubtitles() }
                        .disabled(project.subtitles.isEmpty)
                }
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func editor(_ subtitle: Subtitle) -> some View {
        let total = max(project.totalDuration.seconds, Subtitle.minDuration)
        let seconds = { (value: Double) in String(format: "%.2f s", value) }
        Section("Selected Subtitle") {
            TextField("Text", text: Binding(
                get: { subtitle.text },
                set: { text in project.updateSubtitle(subtitle.id, undoName: nil) { $0.text = text } }),
                      axis: .vertical)
                .lineLimit(1...4)
                .focused($editingField, equals: .subtitle)
            slider("Start", subtitle.start, 0...max(total - Subtitle.minDuration, 0.01), seconds, subtitle) {
                $0.start = $1
            }
            slider("Duration", subtitle.duration, Subtitle.minDuration...min(total, 15), seconds, subtitle) {
                $0.duration = $1
            }
            HStack {
                Button("Start at Playhead") {
                    let end = subtitle.end
                    project.updateSubtitle(subtitle.id, undoName: "Subtitle Start") {
                        $0.start = playhead
                        if end > playhead + Subtitle.minDuration { $0.duration = end - playhead }
                    }
                }
                Button("End at Playhead") {
                    project.updateSubtitle(subtitle.id, undoName: "Subtitle End") {
                        $0.duration = playhead - $0.start
                    }
                }
                .disabled(playhead <= subtitle.start)
            }
            Button("Remove Subtitle", role: .destructive) { project.removeSubtitle(subtitle.id) }
        }
    }

    private var burnInSection: some View {
        let style = project.captions.style
        return Section("Burnt-in Subtitles") {
            Toggle("Draw subtitles into the picture", isOn: Binding(
                get: { style.burnIn },
                set: { on in
                    var new = style
                    new.burnIn = on
                    project.setSubtitleStyle(new, undoName: on ? "Burn In Subtitles" : "Don't Burn In Subtitles")
                }))
            if style.burnIn {
                InspectorSlider(title: "Size", value: style.size, range: SubtitleStyle.sizeRange,
                                format: { String(format: "%.0f %%", $0 * 100) }, reset: SubtitleStyle().size,
                                onBegin: { project.registerUndo("Subtitle \($0)") },
                                onChange: { undoName, size in
                                    var new = style
                                    new.size = size
                                    project.setSubtitleStyle(new, undoName: undoName.map { "Subtitle \($0)" })
                                })
            }
            Text(style.burnIn
                 ? "Everyone sees burnt-in subtitles; they can't be switched off."
                 : "Export can add the subtitles as a track that viewers switch on and off.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Chapters

    private var chapterSection: some View {
        Section("Chapters") {
            if project.chapters.isEmpty {
                Text("Chapter markers let viewers jump through the exported movie.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(project.chapters) { chapter in
                HStack {
                    Button(Timecode.rulerLabel(seconds: chapter.time, showTenths: true)) {
                        player.seek(toSeconds: chapter.time)
                    }
                    .buttonStyle(.plain)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("Go to the chapter")
                    TextField("Title", text: Binding(
                        get: { chapter.title },
                        set: { title in project.updateChapter(chapter.id, undoName: nil) { $0.title = title } }))
                        .labelsHidden()
                        .focused($editingField, equals: .chapter(chapter.id))
                    Button {
                        project.removeChapter(chapter.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove the chapter")
                }
            }
            Button("Add Chapter at Playhead") { project.addChapter(at: playhead) }
                .disabled(project.isEmpty)
        }
    }

    // MARK: Helpers

    private func slider(_ name: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        _ subtitle: Subtitle, apply: @escaping (inout Subtitle, Double) -> Void) -> some View {
        InspectorSlider(title: name, value: value, range: range, format: format, reset: nil,
                        onBegin: { project.registerUndo("Subtitle \($0)") },
                        onChange: { undoName, new in
                            project.updateSubtitle(subtitle.id, undoName: undoName) { apply(&$0, new) }
                        })
    }

    static let srtType = UTType(filenameExtension: "srt", conformingTo: .plainText) ?? .plainText

    private func importSRT() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.srtType]
        panel.message = "Choose a SubRip (.srt) subtitle file. Its times count from the start of the video."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        project.importSubtitles(from: url)
    }

    private func exportSRT() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.srtType]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = project.displayName + ".srt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SRT.string(project.subtitles).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            project.errorMessage = "The subtitles could not be saved: \(error.localizedDescription)"
        }
    }
}
