import AppKit
import CoreGraphics

func renderIcon(pixelSize: Int) -> Data {
    let size = CGFloat(pixelSize)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let scale = size / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let inset: CGFloat = 72
    let bgRect = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 205, cornerHeight: 205, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let space = CGColorSpaceCreateDeviceRGB()
    let colors = [
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.20, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.04, green: 0.06, blue: 0.11, alpha: 1.0).cgColor
    ] as CFArray
    let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

    let glowColors = [
        NSColor(calibratedRed: 0.25, green: 0.56, blue: 1.0, alpha: 0.24).cgColor,
        NSColor(calibratedRed: 0.25, green: 0.56, blue: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    let glow = CGGradient(colorsSpace: space, colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 340, y: 740), startRadius: 20, endCenter: CGPoint(x: 340, y: 740), endRadius: 520, options: [])
    ctx.restoreGState()

    ctx.addPath(bgPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    ctx.setLineWidth(6)
    ctx.strokePath()

    let center = CGPoint(x: 512, y: 524)

    // Outer track & Gemini blue arc
    let outerR: CGFloat = 295
    ctx.setLineCap(.round)
    ctx.setLineWidth(54)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.addArc(center: center, radius: outerR, startAngle: -.pi * 0.2, endAngle: .pi * 1.2, clockwise: false)
    ctx.strokePath()

    ctx.setStrokeColor(NSColor(calibratedRed: 0.27, green: 0.58, blue: 1.0, alpha: 1.0).cgColor)
    ctx.addArc(center: center, radius: outerR, startAngle: .pi * 1.2, endAngle: .pi * 0.05, clockwise: true)
    ctx.strokePath()

    // Inner track & Codex green arc
    let innerR: CGFloat = 205
    ctx.setLineWidth(50)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.addArc(center: center, radius: innerR, startAngle: -.pi * 0.2, endAngle: .pi * 1.2, clockwise: false)
    ctx.strokePath()

    ctx.setStrokeColor(NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.52, alpha: 1.0).cgColor)
    ctx.addArc(center: center, radius: innerR, startAngle: .pi * 1.2, endAngle: .pi * 0.32, clockwise: true)
    ctx.strokePath()

    // Center network pulse wave
    let pulse = CGMutablePath()
    pulse.move(to: CGPoint(x: center.x - 105, y: center.y - 10))
    pulse.addLine(to: CGPoint(x: center.x - 45, y: center.y - 10))
    pulse.addLine(to: CGPoint(x: center.x - 15, y: center.y + 68))
    pulse.addLine(to: CGPoint(x: center.x + 25, y: center.y - 68))
    pulse.addLine(to: CGPoint(x: center.x + 55, y: center.y - 10))
    pulse.addLine(to: CGPoint(x: center.x + 105, y: center.y - 10))
    ctx.addPath(pulse)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    ctx.setLineWidth(24)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let outIcns = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"

let specs: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]

var chunks = Data()
for (fourCC, px) in specs {
    let png = renderIcon(pixelSize: px)
    let typeBytes = Data(fourCC.utf8)
    var len = UInt32(8 + png.count).bigEndian
    chunks.append(typeBytes)
    withUnsafeBytes(of: &len) { chunks.append(contentsOf: $0) }
    chunks.append(png)
}

var icns = Data("icns".utf8)
var totalLen = UInt32(8 + chunks.count).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(chunks)

try icns.write(to: URL(fileURLWithPath: outIcns))
