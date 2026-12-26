// Draws the VEdit app icon (1024×1024 PNG): a play button on a screen above a
// timeline of clips with a playhead, on a violet squircle.
//
// Usage: swift scripts/make-icon.swift <output.png>
// or:    make icon   (also builds resrc/AppIcon.icns from it)

import AppKit
import CoreGraphics

let size = 1024.0
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.png>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])

let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { exit(1) }

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

func linearGradient(_ colors: [CGColor], from start: CGPoint, to end: CGPoint, in path: CGPath) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [])
    context.restoreGState()
}

// Squircle on Apple's icon grid: 824 pt body, 100 pt margin, with a soft shadow.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
context.addPath(squircle)
context.setFillColor(color(0x3A2F8F))
context.fillPath()
context.restoreGState()
linearGradient([color(0x8E4DF2), color(0x3B3AA8), color(0x1E2A6B)],
               from: CGPoint(x: 180, y: 924), to: CGPoint(x: 844, y: 100), in: squircle)

// Screen: dark panel with a light rim.
let screen = CGRect(x: 205, y: 430, width: 614, height: 390)
let screenPath = CGPath(roundedRect: screen, cornerWidth: 48, cornerHeight: 48, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.4))
context.addPath(screenPath)
context.setFillColor(color(0x12153A))
context.fillPath()
context.restoreGState()
linearGradient([color(0x23295E), color(0x0E1130)], from: CGPoint(x: 0, y: screen.maxY),
               to: CGPoint(x: 0, y: screen.minY), in: screenPath)
context.addPath(screenPath)
context.setStrokeColor(color(0xFFFFFF, 0.22))
context.setLineWidth(6)
context.strokePath()

// Play triangle, warm gradient.
let center = CGPoint(x: screen.midX + 12, y: screen.midY)
// Rounded corners: each corner is an arc tangent to its two edges.
let corners = [CGPoint(x: center.x - 88, y: center.y + 122), CGPoint(x: center.x + 122, y: center.y),
               CGPoint(x: center.x - 88, y: center.y - 122)]
let playShape = CGMutablePath()
playShape.move(to: CGPoint(x: (corners[0].x + corners[2].x) / 2, y: (corners[0].y + corners[2].y) / 2))
for index in 0..<3 {
    playShape.addArc(tangent1End: corners[index], tangent2End: corners[(index + 1) % 3], radius: 26)
}
playShape.closeSubpath()
linearGradient([color(0xFFB347), color(0xFF5E62)], from: CGPoint(x: center.x, y: center.y + 120),
               to: CGPoint(x: center.x, y: center.y - 120), in: playShape)

// Timeline: three clips of different colours and lengths.
let trackY = 250.0, trackHeight = 96.0
let clips: [(x: Double, width: Double, top: UInt32, bottom: UInt32)] = [
    (205, 230, 0x5BE3B0, 0x24A57E),
    (447, 150, 0x6FC3FF, 0x2F7FD8),
    (609, 210, 0xFFD166, 0xF09A2E),
]
for clip in clips {
    let rect = CGRect(x: clip.x, y: trackY, width: clip.width, height: trackHeight)
    let path = CGPath(roundedRect: rect, cornerWidth: 22, cornerHeight: 22, transform: nil)
    linearGradient([color(clip.top), color(clip.bottom)], from: CGPoint(x: 0, y: rect.maxY),
                   to: CGPoint(x: 0, y: rect.minY), in: path)
    context.addPath(path)
    context.setStrokeColor(color(0xFFFFFF, 0.35))
    context.setLineWidth(4)
    context.strokePath()
}

// Playhead across the timeline, with its handle.
let playheadX = 520.0
context.setFillColor(color(0xFF3B5C))
context.fill(CGRect(x: playheadX - 6, y: trackY - 34, width: 12, height: trackHeight + 68))
let handle = CGMutablePath()
handle.move(to: CGPoint(x: playheadX - 30, y: trackY + trackHeight + 64))
handle.addLine(to: CGPoint(x: playheadX + 30, y: trackY + trackHeight + 64))
handle.addLine(to: CGPoint(x: playheadX, y: trackY + trackHeight + 26))
handle.closeSubpath()
context.addPath(handle.copy(strokingWithWidth: 10, lineCap: .round, lineJoin: .round, miterLimit: 10))
context.addPath(handle)
context.fillPath()

guard let image = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
else { exit(1) }
try png.write(to: output)
print("Wrote \(output.path)")
