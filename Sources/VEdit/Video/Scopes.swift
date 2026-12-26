import AVFoundation
import CoreImage
import Observation

/// Video scopes of one frame: RGB and luma histograms, a luma waveform and a vectorscope.
/// Computed from a small copy of the frame (Rec. 709 encoded values).
struct ScopeData: Sendable {
    static let levels = 256
    static let vectorSize = 128

    /// Pixel counts per level (0...255) for red, green, blue and luma (Rec. 709).
    var red = [Int](repeating: 0, count: levels)
    var green = [Int](repeating: 0, count: levels)
    var blue = [Int](repeating: 0, count: levels)
    var luma = [Int](repeating: 0, count: levels)
    /// Waveform: for each column of the frame, counts per luma level (`columns` × `levels`,
    /// column-major).
    var columns = 0
    var waveform: [Int] = []
    /// Vectorscope: counts on a `vectorSize`² grid of Cb (x) and Cr (y, up), centred on grey.
    var vectorscope = [Int](repeating: 0, count: vectorSize * vectorSize)

    /// Analyzes RGBA8 pixels (rows top to bottom).
    init(rgba pixels: [UInt8], width: Int, height: Int) {
        columns = width
        waveform = [Int](repeating: 0, count: width * Self.levels)
        let size = Self.vectorSize
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                red[r] += 1
                green[g] += 1
                blue[b] += 1
                let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
                let yf = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf
                let level = min(Int((yf * 255).rounded()), 255)
                luma[level] += 1
                waveform[x * Self.levels + level] += 1
                // Cb, Cr in -0.5...0.5 (Rec. 709).
                let cb = (bf - yf) / 1.8556, cr = (rf - yf) / 1.5748
                let vx = min(max(Int(((cb + 0.5) * Double(size)).rounded(.down)), 0), size - 1)
                let vy = min(max(Int(((cr + 0.5) * Double(size)).rounded(.down)), 0), size - 1)
                vectorscope[vy * size + vx] += 1
            }
        }
    }

    init() {}

    /// A grey image of the waveform (bright where many pixels have that level), top = white.
    func waveformImage() -> CGImage? {
        guard columns > 0 else { return nil }
        let height = Self.levels
        var bytes = [UInt8](repeating: 0, count: columns * height)
        let peak = Double(max(waveform.max() ?? 1, 1))
        for x in 0..<columns {
            for level in 0..<height {
                let count = waveform[x * Self.levels + level]
                guard count > 0 else { continue }
                // Square root, so sparse levels stay visible.
                bytes[(height - 1 - level) * columns + x] = UInt8(min(255, 40 + 215 * sqrt(Double(count) / peak)))
            }
        }
        return Self.grayImage(bytes, width: columns, height: height)
    }

    /// A grey image of the vectorscope (Cr up), with a faint target.
    func vectorscopeImage() -> CGImage? {
        let size = Self.vectorSize
        var bytes = [UInt8](repeating: 0, count: size * size)
        let peak = Double(max(vectorscope.max() ?? 1, 1))
        for y in 0..<size {
            for x in 0..<size {
                let count = vectorscope[y * size + x]
                guard count > 0 else { continue }
                bytes[(size - 1 - y) * size + x] = UInt8(min(255, 50 + 205 * sqrt(Double(count) / peak)))
            }
        }
        return Self.grayImage(bytes, width: size, height: size)
    }

    private static func grayImage(_ bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Where a fully saturated colour (Rec. 709 RGB) lands on the vectorscope (0...1, y up).
    static func vectorPosition(red: Double, green: Double, blue: Double) -> CGPoint {
        let y = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return CGPoint(x: (blue - y) / 1.8556 + 0.5, y: (red - y) / 1.5748 + 0.5)
    }
}

/// Watches the frames the player shows and keeps `data` up to date while scopes are visible.
@MainActor
@Observable
final class ScopeMonitor {
    private(set) var data = ScopeData()
    /// Scopes analyze a frame this wide (and proportionally high).
    nonisolated static let analysisWidth = 256

    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private weak var item: AVPlayerItem?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "VEdit.Scopes"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private nonisolated static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.itur_709)!, .cacheIntermediates: false,
    ])

    /// Starts sampling the player's frames (about 10 per second).
    func start(player: AVPlayer) {
        stop()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.sample(player)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        detach()
    }

    private func detach() {
        if let output, let item { item.remove(output) }
        output = nil
        item = nil
    }

    private func sample(_ player: AVPlayer) {
        guard let current = player.currentItem else {
            detach()
            return
        }
        if current !== item {
            detach()
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            current.add(output)
            self.output = output
            item = current
            // Paused, the shown frame is only delivered again after a seek.
            if player.timeControlStatus == .paused {
                player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        guard !busy, let output else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        busy = true
        let box = PixelBufferBox(buffer)
        queue.addOperation { [weak self] in
            let data = Self.analyze(box.buffer)
            Task { @MainActor in
                guard let self else { return }
                self.busy = false
                if let data { self.data = data }
            }
        }
    }

    private struct PixelBufferBox: @unchecked Sendable {
        let buffer: CVPixelBuffer
        init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
    }

    /// Scales the frame down and analyzes it.
    nonisolated static func analyze(_ buffer: CVPixelBuffer) -> ScopeData? {
        analyze(CIImage(cvPixelBuffer: buffer))
    }

    nonisolated static func analyze(_ image: CIImage) -> ScopeData? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let width = analysisWidth
        let height = max(1, Int((Double(width) * extent.height / extent.width).rounded()))
        let scaled = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(scaled, toBitmap: &pixels, rowBytes: width * 4,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
        return ScopeData(rgba: pixels, width: width, height: height)
    }
}
