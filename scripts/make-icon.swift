// Draws a PlanMeter app icon using AppKit and writes AppIcon.icns.
// Run via: swiftc scripts/make-icon.swift -o build/make-icon && ./build/make-icon
import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("build/AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let context = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    let inset = size * 0.055
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = rect.width * 0.225
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    context.saveGState()
    context.addPath(path)
    context.clip()

    let colors = [
        NSColor(srgbRed: 0.10, green: 0.10, blue: 0.16, alpha: 1).cgColor,
        NSColor(srgbRed: 0.17, green: 0.12, blue: 0.30, alpha: 1).cgColor,
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.maxY),
        end: CGPoint(x: rect.maxX, y: rect.minY),
        options: [])

    // Soft glow behind the gauge.
    let glow = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            NSColor(srgbRed: 0.55, green: 0.38, blue: 0.95, alpha: 0.55).cgColor,
            NSColor(srgbRed: 0.55, green: 0.38, blue: 0.95, alpha: 0).cgColor,
        ] as CFArray,
        locations: [0, 1])!
    context.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: rect.midX, y: rect.midY * 0.92),
        startRadius: 0,
        endCenter: CGPoint(x: rect.midX, y: rect.midY * 0.92),
        endRadius: rect.width * 0.52,
        options: [])

    // Gauge arc.
    let center = CGPoint(x: rect.midX, y: rect.midY * 0.90)
    let arcRadius = rect.width * 0.30
    let startAngle = CGFloat.pi * 1.17
    let endAngle = CGFloat.pi * 2.83 - CGFloat.pi * 0.34

    context.setLineCap(.round)
    context.setLineWidth(size * 0.052)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.13).cgColor)
    context.addArc(center: center, radius: arcRadius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
    context.strokePath()

    // Accent progress arc.
    let progressEnd = startAngle + (endAngle - startAngle) * 0.64
    let accentGradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            NSColor(srgbRed: 0.95, green: 0.47, blue: 0.34, alpha: 1).cgColor,
            NSColor(srgbRed: 0.67, green: 0.39, blue: 0.98, alpha: 1).cgColor,
        ] as CFArray,
        locations: [0, 1])!
    context.saveGState()
    context.addArc(center: center, radius: arcRadius, startAngle: startAngle, endAngle: progressEnd, clockwise: false)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(
        accentGradient,
        start: CGPoint(x: center.x - arcRadius, y: center.y + arcRadius),
        end: CGPoint(x: center.x + arcRadius, y: center.y + arcRadius),
        options: [])
    context.restoreGState()

    // Needle.
    let needleAngle = progressEnd
    let needleLength = arcRadius * 0.82
    let tip = CGPoint(
        x: center.x + cos(needleAngle) * needleLength,
        y: center.y + sin(needleAngle) * needleLength)
    context.setLineWidth(size * 0.030)
    context.setLineCap(.round)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    context.move(to: center)
    context.addLine(to: tip)
    context.strokePath()

    // Hub.
    let hubRadius = size * 0.045
    context.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    context.fillEllipse(in: CGRect(
        x: center.x - hubRadius,
        y: center.y - hubRadius,
        width: hubRadius * 2,
        height: hubRadius * 2))

    context.restoreGState()
    image.unlockFocus()
    return image
}

let base = drawIcon(size: 1024)
let targets: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, size) in targets {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    base.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    try! png.write(to: iconset.appendingPathComponent(name))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try! process.run()
process.waitUntilExit()
print("wrote Resources/AppIcon.icns")
