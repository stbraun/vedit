import SwiftUI

/// Histogram, waveform or vectorscope of the frame in the preview (View › Show Scopes).
struct ScopesView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case histogram, waveform, vectorscope
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    static let visibleKey = "showScopes"

    @Environment(PlayerController.self) private var player
    @State private var monitor = ScopeMonitor()
    @AppStorage("scopeKind") private var kind: Kind = .waveform
    @AppStorage("histogramShowsRGB") private var showsRGB = true

    var body: some View {
        VStack(spacing: 6) {
            Picker("Scope", selection: $kind) {
                ForEach(Kind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            Group {
                switch kind {
                case .histogram: histogram
                case .waveform: waveform
                case .vectorscope: vectorscope
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            if kind == .histogram {
                Toggle("RGB", isOn: $showsRGB).controlSize(.small).toggleStyle(.checkbox)
            }
        }
        .padding(8)
        .background(.background.secondary)
        .onAppear { monitor.start(player: player.player) }
        .onDisappear { monitor.stop() }
    }

    // MARK: Histogram

    private var histogram: some View {
        let data = monitor.data
        return Canvas { context, size in
            let channels: [([Int], Color)] = showsRGB
                ? [(data.red, .red), (data.green, .green), (data.blue, .blue)]
                : [(data.luma, .white)]
            // Ignore the extreme bins when scaling, so clipped blacks don't flatten the rest.
            let peak = channels.flatMap { $0.0.dropFirst().dropLast() }.max() ?? 0
            guard peak > 0 else { return }
            context.blendMode = .plusLighter
            for (counts, color) in channels {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (level, count) in counts.enumerated() {
                    let x = Double(level) / Double(ScopeData.levels - 1) * size.width
                    let y = size.height * (1 - min(Double(count) / Double(peak), 1))
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                context.fill(path, with: .color(color.opacity(0.55)))
            }
        }
        .help("Histogram: how many pixels have each brightness, from black (left) to white (right).")
    }

    // MARK: Waveform

    private var waveform: some View {
        ZStack {
            if let image = monitor.data.waveformImage() {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .colorMultiply(Color(red: 0.6, green: 1, blue: 0.6))
            }
            Canvas { context, size in
                for percent in stride(from: 0, through: 100, by: 25) {
                    let y = size.height * (1 - Double(percent) / 100)
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y))
                    line.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(line, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
                    context.draw(Text("\(percent)").font(.system(size: 8)).foregroundStyle(.white.opacity(0.45)),
                                 at: CGPoint(x: 3, y: min(max(y, 6), size.height - 6)), anchor: .leading)
                }
            }
        }
        .help("Waveform: brightness (0–100 %) of every column of the picture, left to right.")
    }

    // MARK: Vectorscope

    private var vectorscope: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ZStack {
                if let image = monitor.data.vectorscopeImage() {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .colorMultiply(Color(red: 0.6, green: 1, blue: 0.6))
                }
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    for radius in [0.25, 0.5] {
                        let r = radius * size.width
                        context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)),
                                       with: .color(.white.opacity(0.18)), lineWidth: 0.5)
                    }
                    // 75 % colour bars: where they should land.
                    let targets: [(String, Double, Double, Double)] = [
                        ("R", 0.75, 0, 0), ("Y", 0.75, 0.75, 0), ("G", 0, 0.75, 0),
                        ("C", 0, 0.75, 0.75), ("B", 0, 0, 0.75), ("M", 0.75, 0, 0.75),
                    ]
                    for (name, r, g, b) in targets {
                        let p = ScopeData.vectorPosition(red: r, green: g, blue: b)
                        let point = CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height)
                        context.stroke(Path(CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)),
                                       with: .color(.white.opacity(0.4)), lineWidth: 0.5)
                        context.draw(Text(name).font(.system(size: 8)).foregroundStyle(.white.opacity(0.55)),
                                     at: CGPoint(x: point.x + 9, y: point.y))
                    }
                    // Skin tone line (about 123°).
                    var skin = Path()
                    skin.move(to: center)
                    let angle = 123.0 * .pi / 180
                    skin.addLine(to: CGPoint(x: center.x + cos(angle) * size.width / 2,
                                             y: center.y - sin(angle) * size.height / 2))
                    context.stroke(skin, with: .color(.orange.opacity(0.35)), lineWidth: 0.5)
                }
            }
            .frame(width: side, height: side)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .help("Vectorscope: hue (angle) and saturation (distance from the centre) of the picture. The line marks skin tones.")
    }
}
