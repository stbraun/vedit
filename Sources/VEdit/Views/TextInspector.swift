import AppKit
import SwiftUI

/// Titles: a list of all titles and an editor for the selected one.
struct TextInspector: View {
    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @FocusState private var isEditingText: Bool

    var body: some View {
        Form {
            Section("Titles") {
                if project.titles.isEmpty {
                    Text("Titles are text shown over the video for a while.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(project.titles.sorted { $0.start < $1.start }) { title in
                    Button {
                        project.selectedTitleID = title.id
                        player.seek(toSeconds: title.start + min(title.fadeIn, title.duration / 2))
                    } label: {
                        HStack {
                            Image(systemName: title.shape?.kind.systemImage ?? "textformat")
                            Text(title.displayName).lineLimit(1)
                            Spacer()
                            Text(Timecode.rulerLabel(seconds: title.start, showTenths: true))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                    .listRowBackground(title.id == project.selectedTitleID ? Color.accentColor.opacity(0.25) : nil)
                }
                HStack {
                    Button("Add Title at Playhead") { project.addTitle(at: player.currentTime.seconds) }
                    Menu("Add Shape") {
                        ForEach(ShapeGraphic.Kind.allCases) { kind in
                            Button { project.addShape(at: player.currentTime.seconds, kind: kind) } label: {
                                Label(kind.title, systemImage: kind.systemImage)
                            }
                        }
                    }
                    .fixedSize()
                }
                .disabled(project.isEmpty)
            }
            if let title = project.selectedTitle {
                editor(title)
            }
        }
        .formStyle(.grouped)
        .onChange(of: isEditingText) { _, editing in
            if editing { project.registerUndo("Edit Title") }
        }
    }

    @ViewBuilder
    private func editor(_ title: TitleOverlay) -> some View {
        let total = max(project.totalDuration.seconds, TitleOverlay.minDuration)
        let seconds = { (value: Double) in String(format: "%.1f s", value) }
        if let shape = title.shape {
            ShapeControls(title: title, shape: shape)
            Section("Animation") {
                Picker("Animation", selection: Binding(
                    get: { title.animation ?? .fade },
                    set: { animation in
                        project.updateTitle(title.id, undoName: "Animation") { $0.animation = animation == .fade ? nil : animation }
                    })) {
                    ForEach(TitleAnimation.allCases.filter { $0 != .typewriter }) { Text($0.title).tag($0) }
                }
            }
        } else {
        Section("Selected Title") {
            TextField("Text", text: Binding(
                get: { title.text },
                set: { text in project.updateTitle(title.id, undoName: nil) { $0.text = text } }),
                      axis: .vertical)
                .lineLimit(1...4)
                .focused($isEditingText)
            Picker("Position", selection: Binding(
                get: { title.position },
                set: { position in project.updateTitle(title.id, undoName: "Title Position") { $0.position = position } })) {
                ForEach(TitleOverlay.Position.allCases) { Text($0.title).tag($0) }
            }
            slider("Size", title.size, TitleOverlay.sizeRange, { String(format: "%.0f %%", $0 * 100) }, reset: 0.07, title) {
                $0.size = $1
            }
            ColorPicker("Color", selection: Binding(
                get: { Color(.sRGB, red: title.red, green: title.green, blue: title.blue) },
                set: { color in
                    let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .white
                    project.updateTitle(title.id, undoName: "Title Color") {
                        $0.red = rgb.redComponent
                        $0.green = rgb.greenComponent
                        $0.blue = rgb.blueComponent
                    }
                }), supportsOpacity: false)
            Toggle("Background box", isOn: Binding(
                get: { title.showsBackground },
                set: { shows in project.updateTitle(title.id, undoName: "Title Background") { $0.showsBackground = shows } }))
            TitleStyleControls(title: title)
            FollowControls(target: .title(title.id), isFollowing: title.follow != nil)
        }
        }
        Section("Timing") {
            slider("Start", title.start, 0...max(total - TitleOverlay.minDuration, 0.01), seconds, reset: nil, title) {
                $0.start = $1
            }
            slider("Duration", title.duration, TitleOverlay.minDuration...total, seconds, reset: 3, title) {
                $0.duration = $1
            }
            slider("Fade in", title.fadeIn, 0...2, seconds, reset: 0.3, title) { $0.fadeIn = $1 }
            slider("Fade out", title.fadeOut, 0...2, seconds, reset: 0.3, title) { $0.fadeOut = $1 }
            Button(title.isShape ? "Remove Shape" : "Remove Title", role: .destructive) { project.removeTitle(title.id) }
        }
    }

    private func slider(_ name: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        reset: Double?, _ title: TitleOverlay, apply: @escaping (inout TitleOverlay, Double) -> Void) -> some View {
        InspectorSlider(title: name, value: value, range: range, format: format, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { undoName, new in project.updateTitle(title.id, undoName: undoName) { apply(&$0, new) } })
    }
}
