import SwiftUI

/// Speed controls for the selected clips (`clip` is the one shown): a constant speed, or a ramp edited as a graph.
struct SpeedControls: View {
    @Environment(EditorProject.self) private var project
    let clip: Clip
    let ids: Set<Clip.ID>

    var body: some View {
        Picker("Speed", selection: Binding(
            get: { clip.speedRamp == nil ? "constant" : "ramp" },
            set: { mode in
                change(mode == "ramp" ? "Speed Ramp" : "Constant Speed") { settings in
                    settings.speedRamp = mode == "ramp" ? SpeedRamp(speed: settings.speed) : nil
                }
            })) {
            Text("Constant").tag("constant")
            Text("Ramp").tag("ramp")
        }
        .pickerStyle(.segmented)
        if let ramp = clip.speedRamp {
            SpeedRampEditor(ramp: ramp,
                            onBegin: { project.registerUndo("Speed Ramp") },
                            onChange: { ramp in change(nil) { $0.speedRamp = ramp } })
                .frame(height: 140)
            Text("Click to add a speed point, drag it, double-click to remove it. Speed changes smoothly between points.")
                .font(.caption).foregroundStyle(.secondary)
            Menu("Presets") {
                ForEach(SpeedRamp.Preset.allCases) { preset in
                    Button(preset.title) {
                        change("Speed Ramp") { $0.speedRamp = SpeedRamp(preset) }
                    }
                }
            }
        } else {
            // nil ("Mixed") while the selected clips play at different speeds.
            let common = project.commonValue(of: ids) { $0.speedRamp == nil ? $0.speed : nil } ?? nil
            Picker("Speed", selection: Binding<Double?>(
                get: { common },
                set: { speed in
                    guard let speed else { return }
                    change("Speed") {
                        $0.speedRamp = nil
                        $0.speed = speed
                    }
                })) {
                if common == nil { Text("Mixed").tag(Double?.none) }
                ForEach(Speed.presets, id: \.self) { Text(Speed.label($0)).tag(Optional($0)) }
            }
        }
    }

    /// Freeze frames have no speed.
    private func change(_ undoName: String?, _ apply: (inout ClipSettings) -> Void) {
        project.updateClips(ids, undoName: undoName) { if $0.freezeDuration == nil { apply(&$0) } }
    }
}

/// The ramp as a graph: clip position left to right, speed up (logarithmic, ¼× to 4×).
struct SpeedRampEditor: View {
    let ramp: SpeedRamp
    let onBegin: () -> Void
    let onChange: (SpeedRamp) -> Void
    @State private var dragIndex: Int?
    @State private var working: SpeedRamp?
    @State private var recordedUndo = false

    private static let range = Speed.range
    private static func y(_ speed: Double) -> Double {
        (log2(speed) - log2(range.lowerBound)) / (log2(range.upperBound) - log2(range.lowerBound))
    }
    private static func speed(_ y: Double) -> Double {
        let value = pow(2, log2(range.lowerBound) + min(max(y, 0), 1) * (log2(range.upperBound) - log2(range.lowerBound)))
        // Snap near the common speeds.
        for common in [0.25, 0.5, 1, 2, 3, 4] where abs(log2(value / common)) < 0.06 { return common }
        return value
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let shown = working ?? ramp
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.25)))
                for speed in [0.25, 0.5, 1.0, 2.0, 4.0] {
                    let y = (1 - Self.y(speed)) * size.height
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(.secondary.opacity(speed == 1 ? 0.6 : 0.25)),
                                   style: StrokeStyle(lineWidth: 0.5, dash: speed == 1 ? [] : [3]))
                    context.draw(Text(Speed.label(speed)).font(.system(size: 8)).foregroundStyle(.secondary),
                                 at: CGPoint(x: 3, y: min(max(y, 6), size.height - 6)), anchor: .leading)
                }
                var curve = Path()
                for i in 0...100 {
                    let u = Double(i) / 100
                    let point = CGPoint(x: u * size.width, y: (1 - Self.y(shown.speed(at: u))) * size.height)
                    if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                context.stroke(curve, with: .color(.yellow), lineWidth: 1.5)
                for point in shown.points {
                    let center = CGPoint(x: point.position * size.width, y: (1 - Self.y(point.speed)) * size.height)
                    let dot = Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
                    context.fill(dot, with: .color(.white))
                    context.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                var edited = working ?? ramp
                let target = SpeedRamp.Point(position: min(max(value.location.x / size.width, 0), 1),
                                             speed: Self.speed(1 - value.location.y / size.height))
                if dragIndex == nil {
                    let start = value.startLocation
                    let nearest = edited.nearest(to: start.x / size.width)
                    let p = edited.points[nearest]
                    let distance = hypot(p.position * size.width - start.x, (1 - Self.y(p.speed)) * size.height - start.y)
                    dragIndex = distance < 10 ? nearest
                        : edited.add(.init(position: start.x / size.width, speed: Self.speed(1 - start.y / size.height)))
                }
                if let dragIndex { edited.move(dragIndex, to: target) }
                working = edited
                guard edited != ramp else { return }
                if !recordedUndo {
                    recordedUndo = true
                    onBegin()
                }
                onChange(edited)
            }.onEnded { _ in
                dragIndex = nil
                working = nil
                recordedUndo = false
            })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                var edited = ramp
                let nearest = edited.nearest(to: value.location.x / size.width)
                let p = edited.points[nearest]
                let distance = hypot(p.position * size.width - value.location.x,
                                     (1 - Self.y(p.speed)) * size.height - value.location.y)
                guard distance < 12, nearest > 0, nearest < edited.points.count - 1 else { return }
                onBegin()
                edited.remove(nearest)
                onChange(edited)
            })
        }
    }
}
