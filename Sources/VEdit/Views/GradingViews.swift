import SwiftUI

/// Video inspector section: lift/gamma/gain wheels and RGB curves for the selected clips (`clip` is the one shown).
struct GradingSection: View {
    @Environment(EditorProject.self) private var project
    let clip: Clip
    let ids: Set<Clip.ID>
    @State private var channel: ColorGrade.Channel = .master

    private var grade: ColorGrade { clip.video.grade ?? ColorGrade() }

    var body: some View {
        Section("Color Grading") {
            HStack(alignment: .top, spacing: 8) {
                wheel("Lift", \.lift)
                wheel("Gamma", \.gamma)
                wheel("Gain", \.gain)
            }
            .frame(maxWidth: .infinity)
            Picker("Curve", selection: $channel) {
                ForEach(ColorGrade.Channel.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            CurveEditor(curve: grade.curves[channel], tint: channel.tint,
                        onBegin: { project.registerUndo("Curves") },
                        onChange: { curve in change(nil) { $0.curves[channel] = curve } })
                .frame(height: 180)
            Text("Click to add a point, drag to move it, double-click to remove it.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Reset Curve") { change("Reset Curve") { $0.curves[channel] = Curve() } }
                    .disabled(grade.curves[channel].isIdentity)
                Spacer()
                Button("Reset Grading") { change("Reset Grading") { $0 = ColorGrade() } }
                    .disabled(grade.isNeutral)
            }
        }
    }

    private func wheel(_ title: String, _ keyPath: WritableKeyPath<ColorGrade, ColorGrade.Wheel>) -> some View {
        ColorWheelControl(title: title, wheel: grade[keyPath: keyPath],
                          onBegin: { project.registerUndo(title) },
                          onChange: { name, wheel in change(name) { $0[keyPath: keyPath] = wheel } })
    }

    private func change(_ undoName: String?, _ apply: (inout ColorGrade) -> Void) {
        project.updateClips(ids, undoName: undoName) { settings in
            var grade = settings.video.grade ?? ColorGrade()
            apply(&grade)
            settings.video.grade = grade.isNeutral ? nil : grade
        }
    }
}

private extension ColorGrade.Channel {
    var tint: Color {
        switch self {
        case .master: .primary
        case .red: .red
        case .green: .green
        case .blue: .blue
        }
    }
}

/// A colour wheel (drag the puck towards a hue) with a level slider under it. Double-click resets.
struct ColorWheelControl: View {
    let title: String
    let wheel: ColorGrade.Wheel
    let onBegin: () -> Void
    /// Undo name for discrete changes (reset), nil during drags.
    let onChange: (String?, ColorGrade.Wheel) -> Void
    @State private var dragging = false

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            GeometryReader { geometry in
                let size = min(geometry.size.width, geometry.size.height)
                let radius = size / 2
                let puck = wheel.puck
                ZStack {
                    Circle().fill(AngularGradient(
                        colors: [.red, .purple, .blue, .cyan, .green, .yellow, .red], center: .center))
                        .opacity(0.8)
                    Circle().fill(RadialGradient(colors: [.gray, .gray.opacity(0)], center: .center,
                                                 startRadius: 0, endRadius: radius))
                    Circle().strokeBorder(.secondary.opacity(0.6))
                    Circle()
                        .fill(.white)
                        .stroke(.black.opacity(0.6))
                        .frame(width: 10, height: 10)
                        .offset(x: cos(puck.angle) * puck.distance * radius,
                                y: -sin(puck.angle) * puck.distance * radius)
                }
                .frame(width: size, height: size)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    if !dragging {
                        dragging = true
                        onBegin()
                    }
                    let x = value.location.x - geometry.size.width / 2
                    let y = geometry.size.height / 2 - value.location.y
                    let offsets = ColorGrade.Wheel.offsets(angle: atan2(y, x), distance: hypot(x, y) / radius)
                    var new = wheel
                    (new.red, new.green, new.blue) = offsets
                    onChange(nil, new)
                }.onEnded { _ in dragging = false })
                .onTapGesture(count: 2) {
                    var new = wheel
                    (new.red, new.green, new.blue) = (0, 0, 0)
                    onChange("Reset \(title)", new)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            Slider(value: Binding(get: { wheel.master }, set: { level in
                var new = wheel
                new.master = level
                onChange(nil, new)
            }), in: ColorGrade.Wheel.range) { editing in
                if editing { onBegin() }
            }
            .controlSize(.mini)
            NumericValue(title: title, value: wheel.master, range: ColorGrade.Wheel.range,
                         format: { String(format: "%+.2f", $0) }, reset: 0, width: 52, alignment: .center) { level in
                var new = wheel
                new.master = level
                onChange("\(title) Level", new)
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .help("\(title): drag in the wheel to shift the colour, the slider to change the level. Double-click to reset.")
    }
}

/// Edits one tone curve: click adds a point, drag moves it, double-click removes it.
struct CurveEditor: View {
    let curve: Curve
    let tint: Color
    let onBegin: () -> Void
    let onChange: (Curve) -> Void
    @State private var dragIndex: Int?
    @State private var working: Curve?
    /// Undo is recorded with the first real change of a drag.
    @State private var recordedUndo = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let shown = working ?? curve
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                context.fill(Path(rect), with: .color(.black.opacity(0.25)))
                for step in 1..<4 {
                    let f = CGFloat(step) / 4
                    var grid = Path()
                    grid.move(to: CGPoint(x: f * size.width, y: 0))
                    grid.addLine(to: CGPoint(x: f * size.width, y: size.height))
                    grid.move(to: CGPoint(x: 0, y: f * size.height))
                    grid.addLine(to: CGPoint(x: size.width, y: f * size.height))
                    context.stroke(grid, with: .color(.secondary.opacity(0.25)), lineWidth: 0.5)
                }
                var diagonal = Path()
                diagonal.move(to: CGPoint(x: 0, y: size.height))
                diagonal.addLine(to: CGPoint(x: size.width, y: 0))
                context.stroke(diagonal, with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 0.5, dash: [3]))
                var line = Path()
                let steps = 100
                for i in 0...steps {
                    let x = Double(i) / Double(steps)
                    let point = CGPoint(x: x * size.width, y: (1 - shown.value(at: x)) * size.height)
                    if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                context.stroke(line, with: .color(tint), lineWidth: 1.5)
                for point in shown.points {
                    let center = CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
                    let dot = Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
                    context.fill(dot, with: .color(.white))
                    context.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let point = Curve.Point(x: min(max(value.location.x / size.width, 0), 1),
                                        y: min(max(1 - value.location.y / size.height, 0), 1))
                var edited = working ?? curve
                if dragIndex == nil {
                    let start = Curve.Point(x: value.startLocation.x / size.width, y: 1 - value.startLocation.y / size.height)
                    let nearest = edited.nearest(to: start.x)
                    let p = edited.points[nearest]
                    if hypot((p.x - start.x) * size.width, (p.y - start.y) * size.height) < 10 {
                        dragIndex = nearest
                    } else {
                        dragIndex = edited.add(start)
                    }
                }
                if let dragIndex { edited.move(dragIndex, to: point) }
                working = edited
                guard edited != curve else { return }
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
                var edited = curve
                let x = value.location.x / size.width, y = 1 - value.location.y / size.height
                let nearest = edited.nearest(to: x)
                let p = edited.points[nearest]
                guard hypot((p.x - x) * size.width, (p.y - y) * size.height) < 12,
                      nearest > 0, nearest < edited.points.count - 1 else { return }
                onBegin()
                edited.remove(nearest)
                onChange(edited)
            })
        }
    }
}
