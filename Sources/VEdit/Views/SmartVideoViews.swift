import SwiftUI

/// Inspector section: blur faces and regions of a clip's or overlay's picture.
struct PrivacyBlurSection: View {
    let video: VideoSettings
    let onBegin: (String) -> Void
    /// Undo name for discrete changes, nil during slider drags.
    let onChange: (String?, (inout VideoSettings) -> Void) -> Void
    /// Tracks a region from the playhead on (nil where tracking isn't offered).
    var onTrack: ((PrivacyBlur.Region.ID) -> Void)? = nil

    private var blur: PrivacyBlur { video.privacyBlur ?? PrivacyBlur() }

    var body: some View {
        Section("Blur Faces & Regions") {
            Toggle("Blur faces", isOn: Binding(
                get: { blur.blursFaces },
                set: { on in set(on ? "Blur Faces" : "Don't Blur Faces") { $0.blursFaces = on } }))
            if blur.isActive {
                Picker("Style", selection: Binding(get: { blur.style },
                                                   set: { style in set("Blur Style") { $0.style = style } })) {
                    ForEach(PrivacyBlur.Style.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                slider("Strength", blur.strength, 0...1, reset: PrivacyBlur().strength) { $0.strength = $1 }
            }
            ForEach(Array(blur.regions.enumerated()), id: \.element.id) { index, region in
                DisclosureGroup {
                    if region.track != nil {
                        Text("Follows what it covered, from where it was tracked.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Stop Tracking") { set("Stop Tracking") { $0.regions[index].track = nil } }
                    } else {
                        regionSlider("Left", region.x, 0...0.95, index) { $0.x = $1 }
                        regionSlider("Top", region.y, 0...0.95, index) { $0.y = $1 }
                        regionSlider("Width", region.width, 0.02...1, index) { $0.width = $1 }
                        regionSlider("Height", region.height, 0.02...1, index) { $0.height = $1 }
                        if let onTrack {
                            Button("Track from Playhead") { onTrack(region.id) }
                                .help("Place the region over the subject at the playhead first; it then follows the subject to the end of the clip.")
                        }
                    }
                } label: {
                    HStack {
                        if region.track != nil { Image(systemName: "scope") }
                        Text("Region \(index + 1)")
                        Spacer()
                        Button {
                            set("Remove Blur Region") { $0.regions.remove(at: index) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove the region")
                    }
                }
            }
            Button("Add Region") { set("Add Blur Region") { $0.regions.append(PrivacyBlur.Region()) } }
            Text("Faces are found in every frame; a face the detector misses for a moment shows briefly. "
                 + "Regions are fixed parts of the picture, such as a number plate; tracked regions follow a moving one.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func set(_ undoName: String?, _ change: (inout PrivacyBlur) -> Void) {
        onChange(undoName) { video in
            var blur = video.privacyBlur ?? PrivacyBlur()
            change(&blur)
            video.privacyBlur = blur.isActive ? blur : nil
        }
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, reset: Double,
                        apply: @escaping (inout PrivacyBlur, Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: range, format: { String(format: "%.0f %%", $0 * 100) },
                        reset: reset, onBegin: { onBegin("Blur \($0)") },
                        onChange: { undoName, new in set(undoName.map { "Blur \($0)" }) { apply(&$0, new) } })
    }

    private func regionSlider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ index: Int,
                              apply: @escaping (inout PrivacyBlur.Region, Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: range, format: { String(format: "%.0f %%", $0 * 100) },
                        reset: nil, onBegin: { _ in onBegin("Move Blur Region") },
                        onChange: { undoName, new in
                            set(undoName.map { _ in "Move Blur Region" }) { blur in
                                guard blur.regions.indices.contains(index) else { return }
                                apply(&blur.regions[index], new)
                                var region = blur.regions[index]
                                region.width = min(region.width, 1 - region.x)
                                region.height = min(region.height, 1 - region.y)
                                blur.regions[index] = region
                            }
                        })
    }
}
