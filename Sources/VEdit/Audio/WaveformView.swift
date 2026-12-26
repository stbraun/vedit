import SwiftUI

/// Draws audio peaks on a dB scale (-48...0 dBFS), as they will sound: scaled by the source's
/// gain and fade envelope. Anything above 0 dBFS (clipping) is drawn in red.
struct WaveformView: View {
    let analysis: AudioAnalysis?
    let pixelsPerSecond: Double
    /// Maps seconds from the left edge to seconds in the source file.
    let sourceTime: (Double) -> Double
    /// Linear level at seconds from the left edge (gain × fades; 0 when muted).
    let level: (Double) -> Double
    var color: Color = .green

    private static let floorDB = -48.0

    var body: some View {
        Canvas { context, size in
            guard let analysis, !analysis.peaks.isEmpty, pixelsPerSecond > 0 else { return }
            let peaks = analysis.peaks
            let binDuration = analysis.peakBinDuration
            let middle = size.height / 2
            let step: CGFloat = 1
            var normal = Path()
            var clipped = Path()

            for x in stride(from: 0, to: size.width, by: step) {
                let localStart = x / pixelsPerSecond
                let sourceStart = sourceTime(localStart)
                let first = max(0, Int(sourceStart / binDuration))
                let last = min(peaks.count, max(first + 1, Int(((sourceStart + step / pixelsPerSecond) / binDuration).rounded(.up))))
                guard first < last else { continue }
                var peak: Float = 0
                for index in first..<last where peaks[index] > peak { peak = peaks[index] }
                let amplitude = Double(peak) * level(localStart)
                guard amplitude > 0 else { continue }
                let height = Self.scaled(amplitude) * middle
                let bar = CGRect(x: x, y: middle - height, width: step, height: max(2 * height, 1))
                if amplitude > 1 { clipped.addRect(bar) } else { normal.addRect(bar) }
            }
            context.fill(normal, with: .color(color.opacity(0.85)))
            context.fill(clipped, with: .color(.red))
        }
    }

    /// 0...1 display height for a linear amplitude.
    static func scaled(_ amplitude: Double) -> Double {
        guard amplitude > 0 else { return 0 }
        return min(max((20 * log10(amplitude) - floorDB) / -floorDB, 0), 1)
    }
}
