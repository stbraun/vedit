import SwiftUI

/// The inspector panel: one tab each for picture, sound, titles and overlays.
struct InspectorView: View {
    @Environment(EditorProject.self) private var project

    var body: some View {
        @Bindable var project = project
        VStack(spacing: 0) {
            Picker("Inspector", selection: $project.inspectorTab) {
                ForEach(EditorProject.InspectorTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if project.selectedClipIDs.count > 1, project.inspectorTab == .video || project.inspectorTab == .audio,
               let clip = project.selectedClip {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "square.stack")
                    Text("\(project.selectedClipIDs.count) clips selected. Changes apply to all of them; the values shown are "
                         + "those of “\(clip.name)”. "
                         + (project.inspectorTab == .video
                            ? "Keyframes, stabilization, blur and playing backwards change only this clip."
                            : "Volume keyframes, split edit and Detach Audio change only this clip."))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            switch project.inspectorTab {
            case .video: VideoInspector()
            case .audio: AudioInspector()
            case .text: TextInspector()
            case .overlays: OverlayInspector()
            case .subtitles: SubtitleInspector()
            }
        }
    }
}

/// A labelled slider with its value, which can be typed too (see `NumericValue`).
/// `onBegin` runs once when a drag starts (to record undo); `onChange` gets the undo name for
/// discrete changes (typed, reset) and nil during drags.
struct InspectorSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var format: (Double) -> String = { String(format: "%.2f", $0) }
    var reset: Double?
    /// The values that can be typed, when they go beyond the slider's.
    var typedRange: ClosedRange<Double>?
    /// Runs when a drag ends.
    var onEnd: (() -> Void)?
    let onBegin: (String) -> Void
    let onChange: (String?, Double) -> Void

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) },
                                      set: { onChange(nil, $0) }),
                       in: range) { editing in
                    if editing { onBegin(title) } else { onEnd?() }
                }
                NumericValue(title: title, value: value, range: typedRange ?? range, format: format, reset: reset) {
                    onChange(title, $0)
                }
            }
        }
    }
}
