import AppKit
import SwiftUI

/// Inspector section: noise reduction, sharpening and vignette.
struct PictureFinishSection: View {
    let video: VideoSettings
    let onBegin: (String) -> Void
    let onChange: (String?, (inout VideoSettings) -> Void) -> Void

    private var finish: PictureFinish { video.finish ?? PictureFinish() }

    var body: some View {
        Section("Finish") {
            slider("Noise reduction", finish.denoise) { $0.denoise = $1 }
            slider("Sharpen", finish.sharpen) { $0.sharpen = $1 }
            slider("Vignette", finish.vignette) { $0.vignette = $1 }
        }
    }

    private func slider(_ title: String, _ value: Double, apply: @escaping (inout PictureFinish, Double) -> Void) -> some View {
        InspectorSlider(title: title, value: value, range: 0...1, format: { String(format: "%.0f %%", $0 * 100) }, reset: 0,
                        onBegin: { _ in onBegin(title) },
                        onChange: { undoName, new in
                            onChange(undoName.map { _ in title }) { video in
                                var finish = video.finish ?? PictureFinish()
                                apply(&finish, new)
                                video.finish = finish.isNeutral ? nil : finish
                            }
                        })
    }
}

/// Title inspector parts: style, second line, animation and accent colour; and a shape's controls.
struct TitleStyleControls: View {
    @Environment(EditorProject.self) private var project
    let title: TitleOverlay

    var body: some View {
        LabeledContent("Template") {
            Menu("Apply") {
                ForEach(TitleOverlay.Template.allCases) { template in
                    Button(template.title) {
                        project.updateTitle(title.id, undoName: "Title Template") { template.apply(to: &$0) }
                    }
                }
            }
            .fixedSize()
        }
        Picker("Style", selection: Binding(
            get: { title.style ?? .plain },
            set: { style in project.updateTitle(title.id, undoName: "Title Style") { $0.style = style == .plain ? nil : style } })) {
            ForEach(TitleStyle.allCases) { Text($0.title).tag($0) }
        }
        TextField("Second line", text: Binding(
            get: { title.subtitle ?? "" },
            set: { text in project.updateTitle(title.id, undoName: nil) { $0.subtitle = text.isEmpty ? nil : text } }),
                  prompt: Text("optional, smaller"))
        Picker("Animation", selection: Binding(
            get: { title.animation ?? .fade },
            set: { animation in
                project.updateTitle(title.id, undoName: "Title Animation") { $0.animation = animation == .fade ? nil : animation }
            })) {
            ForEach(TitleAnimation.allCases) { Text($0.title).tag($0) }
        }
        if (title.style ?? .plain) != .plain {
            AccentPicker(title: title)
        }
    }
}

struct AccentPicker: View {
    @Environment(EditorProject.self) private var project
    let title: TitleOverlay
    var label = "Accent color"

    var body: some View {
        let accent = title.accent ?? .accentBlue
        ColorPicker(label, selection: Binding(
            get: { Color(.sRGB, red: accent.red, green: accent.green, blue: accent.blue) },
            set: { color in
                let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .systemBlue
                project.updateTitle(title.id, undoName: "Accent Color") {
                    $0.accent = RGBColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
                }
            }), supportsOpacity: false)
    }
}

/// Inspector section for a shape: kind, fill, placement and rotation.
struct ShapeControls: View {
    @Environment(EditorProject.self) private var project
    let title: TitleOverlay
    let shape: ShapeGraphic

    var body: some View {
        Section("Shape") {
            Picker("Shape", selection: binding(\.kind, "Shape")) {
                ForEach(ShapeGraphic.Kind.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
            }
            ColorPicker("Color", selection: Binding(
                get: { Color(.sRGB, red: title.red, green: title.green, blue: title.blue) },
                set: { color in
                    let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .white
                    project.updateTitle(title.id, undoName: "Shape Color") {
                        $0.red = rgb.redComponent
                        $0.green = rgb.greenComponent
                        $0.blue = rgb.blueComponent
                    }
                }), supportsOpacity: false)
            Toggle("Filled", isOn: binding(\.isFilled, "Fill Shape"))
            let percent = { (value: Double) in String(format: "%.0f %%", value * 100) }
            slider("Horizontal", shape.centerX, 0...1, percent, reset: 0.5) { $0.centerX = $1 }
            slider("Vertical", shape.centerY, 0...1, percent, reset: 0.5) { $0.centerY = $1 }
            slider("Width", shape.width, 0.02...1, percent, reset: 0.3) { $0.width = $1 }
            slider("Height", shape.height, 0.02...1, percent, reset: 0.2) { $0.height = $1 }
            if !shape.isFilled {
                slider("Line", shape.lineWidth, 0.002...0.03, { String(format: "%.1f %%", $0 * 100) }, reset: 0.008) {
                    $0.lineWidth = $1
                }
            }
            slider("Rotation", shape.rotation, -180...180, { String(format: "%.0f°", $0) }, reset: 0) { $0.rotation = $1 }
            FollowControls(target: .title(title.id), isFollowing: title.follow != nil)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ShapeGraphic, Value>, _ undoName: String) -> Binding<Value> {
        Binding(get: { shape[keyPath: keyPath] },
                set: { value in project.updateTitle(title.id, undoName: undoName) { $0.shape?[keyPath: keyPath] = value } })
    }

    private func slider(_ name: String, _ value: Double, _ range: ClosedRange<Double>, _ format: @escaping (Double) -> String,
                        reset: Double, apply: @escaping (inout ShapeGraphic, Double) -> Void) -> some View {
        InspectorSlider(title: name, value: value, range: range, format: format, reset: reset,
                        onBegin: { project.registerUndo($0) },
                        onChange: { undoName, new in
                            project.updateTitle(title.id, undoName: undoName) { title in
                                guard var shape = title.shape else { return }
                                apply(&shape, new)
                                title.shape = shape
                            }
                        })
    }
}
