import Foundation

/// Beats of a piece of music: a steady tempo, each beat placed on the onset nearest the grid.
struct BeatGrid: Sendable, Equatable {
    /// Beats per minute.
    var tempo: Double
    /// Seconds in the file.
    var times: [Double]
}

/// Finds the beat in an onset envelope (energy rises per 10 ms): the tempo from the
/// autocorrelation, the phase from the grid that hits the strongest onsets, then each beat moved
/// to the strongest onset close to the grid.
enum BeatDetector {
    static let hop = 0.01
    static let tempoRange = 60.0...200.0

    static func beats(onsets raw: [Float], hop: Double = hop) -> BeatGrid? {
        let count = raw.count
        let minLag = Int((60 / tempoRange.upperBound / hop).rounded(.down))
        let maxLag = Int((60 / tempoRange.lowerBound / hop).rounded(.up))
        guard count > maxLag * 4 else { return nil }

        // Only rises above the local average count (a crescendo is no beat).
        let window = max(1, Int(0.1 / hop))
        var prefix = [Double](repeating: 0, count: count + 1)
        for i in 0..<count { prefix[i + 1] = prefix[i] + Double(raw[i]) }
        var o = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let lo = max(0, i - window), hi = min(count, i + window + 1)
            o[i] = max(0, Double(raw[i]) - (prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        let total = o.reduce(0, +)
        guard total > 1e-6 else { return nil }

        // Tempo: autocorrelation, weighted towards 120 BPM so halves and doubles lose.
        var scores = [Double](repeating: 0, count: maxLag + 2)
        for lag in max(1, minLag - 1)...(maxLag + 1) where lag < count {
            var sum = 0.0
            for i in 0..<(count - lag) { sum += o[i] * o[i + lag] }
            let bpm = 60 / (Double(lag) * hop)
            let prior = exp(-0.5 * pow(log2(bpm / 120) / 1.0, 2))
            scores[lag] = sum / Double(count - lag) * prior
        }
        guard let best = (minLag...maxLag).max(by: { scores[$0] < scores[$1] }), scores[best] > 0 else { return nil }
        // Parabolic interpolation gives a fractional period.
        var period = Double(best)
        let (a, b, c) = (scores[best - 1], scores[best], scores[best + 1])
        let denominator = a - 2 * b + c
        if denominator < 0 { period += 0.5 * (a - c) / denominator }

        // Phase: the offset whose grid collects the most onset strength.
        func strength(around position: Double) -> (index: Int, value: Double) {
            let reach = max(1, Int(period * 0.08))
            let center = Int(position.rounded())
            var bestIndex = min(max(center, 0), count - 1), bestValue = -1.0
            for i in max(0, center - reach)...min(count - 1, center + reach) where o[i] > bestValue {
                bestIndex = i
                bestValue = o[i]
            }
            return (bestIndex, bestValue)
        }
        var bestPhase = 0.0, bestScore = -1.0
        for step in 0..<Int(period.rounded(.up)) {
            var score = 0.0
            var position = Double(step)
            while position < Double(count) {
                score += o[min(count - 1, Int(position.rounded()))]
                position += period
            }
            if score > bestScore { bestScore = score; bestPhase = Double(step) }
        }

        // Follow the grid, snapping each beat to the onset nearby.
        var found: [(time: Double, value: Double)] = []
        var predicted = bestPhase
        while predicted < Double(count) - 0.5 {
            let hit = strength(around: predicted)
            found.append((Double(hit.index) * hop, hit.value))
            predicted = 0.8 * predicted + 0.2 * Double(hit.index) + period
        }
        // Grid points in silence (an intro, an ending) are no beats.
        let typical = found.map(\.value).sorted()[found.count / 2]
        let times = found.filter { $0.value > typical * 0.1 }.map(\.time)
        guard times.count >= 2 else { return nil }
        return BeatGrid(tempo: 60 / (period * hop), times: times)
    }
}
