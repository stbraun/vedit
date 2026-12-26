import SwiftUI

/// Time scale above the thumbnail strip. Tick spacing adapts to the zoom level.
struct TimeRulerView: View {
    let duration: Double
    let pixelsPerSecond: Double

    private static let majorIntervals: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
    private static let minLabelSpacing: Double = 70

    var body: some View {
        Canvas { context, size in
            guard duration > 0, pixelsPerSecond > 0 else { return }
            let major = Self.majorIntervals.first { $0 * pixelsPerSecond >= Self.minLabelSpacing } ?? 3600
            let minor = major / 5
            let showTenths = major < 1
            let minorCount = Int((duration / minor).rounded(.down))

            var minorPath = Path()
            var majorPath = Path()
            for i in 0...minorCount {
                let t = Double(i) * minor
                let x = (t * pixelsPerSecond).rounded() + 0.5
                if i % 5 == 0 {
                    majorPath.move(to: CGPoint(x: x, y: 0))
                    majorPath.addLine(to: CGPoint(x: x, y: size.height))
                    let label = Text(Timecode.rulerLabel(seconds: t, showTenths: showTenths))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                    context.draw(label, at: CGPoint(x: x + 3, y: 1), anchor: .topLeading)
                } else {
                    minorPath.move(to: CGPoint(x: x, y: size.height - 5))
                    minorPath.addLine(to: CGPoint(x: x, y: size.height))
                }
            }
            context.stroke(majorPath, with: .color(.secondary.opacity(0.8)), lineWidth: 1)
            context.stroke(minorPath, with: .color(.secondary.opacity(0.5)), lineWidth: 1)
        }
    }
}
