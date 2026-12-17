#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a macOS HIG-aligned app icon for WattBar at every standard macOS icon resolution
// (16x16 through 512x512@2x) and writes Resources/AppIcon.icns directly.

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let rootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let resourcesURL = rootURL.appendingPathComponent("Resources", isDirectory: true)
let outputICNS = resourcesURL.appendingPathComponent("AppIcon.icns")

try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

func renderIcon(pixelSize size: Int, scaleFactor: Int) -> Data? {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let k = CGFloat(size) / 1024
    // Flip so the drawing uses top-left coordinates like the design file.
    ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)

    // macOS icon grid: 824 pt body centred on a 1024 canvas.
    let body = CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
    let tile = NSBezierPath(roundedRect: body, xRadius: 185 * k, yRadius: 185 * k)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 24 * k
    shadow.shadowOffset = NSSize(width: 0, height: -10 * k)
    shadow.set()
    NSColor.black.setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Black glass: a faint lift at the top, deep black at the bottom.
    NSGradient(starting: NSColor(white: 0.17, alpha: 1), ending: NSColor(white: 0.02, alpha: 1))!
        .draw(in: tile, angle: 90)
    // Glass rim: a thin light edge, plus a soft highlight.
    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    let rim = NSBezierPath(roundedRect: body.insetBy(dx: 2 * k, dy: 2 * k), xRadius: 183 * k, yRadius: 183 * k)
    rim.lineWidth = 4 * k
    NSColor(white: 1, alpha: 0.16).setStroke()
    rim.stroke()
    // Soft, edge-less highlight from the top-left, fading out by the middle.
    NSGradient(colors: [NSColor(white: 1, alpha: 0.10), NSColor(white: 1, alpha: 0.0)])!
        .draw(fromCenter: NSPoint(x: body.minX + body.width * 0.3, y: body.minY + body.height * 0.05), radius: 0,
              toCenter: NSPoint(x: body.minX + body.width * 0.3, y: body.minY + body.height * 0.05), radius: body.width * 0.75,
              options: [])
    NSGraphicsContext.restoreGraphicsState()

    // Open power gauge with rounded ends. Leave a clear gap around the bolt.
    let gauge = NSBezierPath()
    gauge.lineWidth = (size <= 32 ? 64 : 54) * k
    gauge.lineCapStyle = .round
    gauge.appendArc(withCenter: NSPoint(x: 512 * k, y: 512 * k),
                    radius: 239 * k, startAngle: 135, endAngle: 405)
    NSColor.white.setStroke()
    gauge.stroke()

    let bolt = NSBezierPath()
    bolt.move(to: NSPoint(x: 556 * k, y: 351 * k))
    for (x, y) in [(400, 553), (491, 553), (447, 746),
                   (624, 489), (529, 489)] {
        bolt.line(to: NSPoint(x: CGFloat(x) * k, y: CGFloat(y) * k))
    }
    bolt.close()
    bolt.lineJoinStyle = .round
    bolt.lineWidth = (size <= 32 ? 34 : 22) * k
    NSColor.white.setFill()
    bolt.fill()
    bolt.stroke()

    NSGraphicsContext.restoreGraphicsState()
    let points = size / scaleFactor
    rep.size = NSSize(width: points, height: points)
    return rep.representation(using: .png, properties: [:])
}

// Standard macOS PNG-in-ICNS chunks (16x16 through 512x512@2x / 1024x1024).
let specs: [(String, Int, Int)] = [
    ("icp4", 16, 1),   // 16x16 @1x
    ("ic11", 32, 2),   // 16x16 @2x
    ("icp5", 32, 1),   // 32x32 @1x
    ("ic12", 64, 2),   // 32x32 @2x
    ("ic07", 128, 1),  // 128x128 @1x
    ("ic13", 256, 2),  // 128x128 @2x
    ("ic08", 256, 1),  // 256x256 @1x
    ("ic14", 512, 2),  // 256x256 @2x
    ("ic09", 512, 1),  // 512x512 @1x
    ("ic10", 1024, 2), // 512x512 @2x
]

func appendBigEndian(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

var body = Data()
for (osType, px, scale) in specs {
    guard let pngData = renderIcon(pixelSize: px, scaleFactor: scale) else {
        fputs("Failed to render \(osType) (\(px)px)\n", stderr)
        exit(1)
    }
    body.append(contentsOf: osType.utf8)
    appendBigEndian(UInt32(8 + pngData.count), to: &body)
    body.append(pngData)
}

var icnsData = Data()
icnsData.append(contentsOf: "icns".utf8)
appendBigEndian(UInt32(8 + body.count), to: &icnsData)
icnsData.append(body)

try icnsData.write(to: outputICNS, options: .atomic)

let assets = rootURL.appendingPathComponent("assets")
try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
guard let preview = renderIcon(pixelSize: 512, scaleFactor: 1) else { exit(1) }
try preview.write(to: assets.appendingPathComponent("app-icon.png"), options: .atomic)

if let previewIdx = CommandLine.arguments.firstIndex(of: "--preview"),
   previewIdx + 1 < CommandLine.arguments.count {
    let previewURL = URL(fileURLWithPath: CommandLine.arguments[previewIdx + 1])
    try preview.write(to: previewURL)
}

print("Generated \(outputICNS.path) (\(icnsData.count) bytes)")
