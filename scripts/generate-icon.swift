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

func makeContinuousRoundedRectPath(rect: CGRect, cornerRadius r: CGFloat) -> CGPath {
    // Smooth superellipse-like continuous corner path matching macOS icon geometry.
    let path = CGMutablePath()
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    let c = r * 1.28 // control extension for Apple-style continuous curvature
    let k = r * 0.52

    path.move(to: CGPoint(x: minX + c, y: minY))
    path.addLine(to: CGPoint(x: maxX - c, y: minY))
    path.addCurve(
        to: CGPoint(x: maxX, y: minY + c),
        control1: CGPoint(x: maxX - k, y: minY),
        control2: CGPoint(x: maxX, y: minY + k)
    )
    path.addLine(to: CGPoint(x: maxX, y: maxY - c))
    path.addCurve(
        to: CGPoint(x: maxX - c, y: maxY),
        control1: CGPoint(x: maxX, y: maxY - k),
        control2: CGPoint(x: maxX - k, y: maxY)
    )
    path.addLine(to: CGPoint(x: minX + c, y: maxY))
    path.addCurve(
        to: CGPoint(x: minX, y: maxY - c),
        control1: CGPoint(x: minX + k, y: maxY),
        control2: CGPoint(x: minX, y: maxY - k)
    )
    path.addLine(to: CGPoint(x: minX, y: minY + c))
    path.addCurve(
        to: CGPoint(x: minX + c, y: minY),
        control1: CGPoint(x: minX, y: minY + k),
        control2: CGPoint(x: minX + k, y: minY)
    )
    path.closeSubpath()
    return path
}

func renderIcon(pixelSize: Int, scaleFactor: Int = 1) -> Data? {
    let size = CGFloat(pixelSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Work in normalized 1024x1024 coordinates (origin at bottom-left).
    let scale = size / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // macOS HIG icon tile bounds: 824x824 centered inside 1024x1024 canvas.
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tileRadius: CGFloat = 186
    let tilePath = makeContinuousRoundedRectPath(rect: tileRect, cornerRadius: tileRadius)

    // 1. Outer ambient drop shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 32,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(red: 0.06, green: 0.08, blue: 0.11, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip to squircle tile and paint dark metallic slate gradient.
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.145, green: 0.175, blue: 0.220, alpha: 1.0), // Top graphite
        CGColor(red: 0.085, green: 0.105, blue: 0.135, alpha: 1.0), // Mid obsidian
        CGColor(red: 0.045, green: 0.060, blue: 0.082, alpha: 1.0)  // Bottom deep slate
    ] as CFArray
    if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            bgGradient,
            start: CGPoint(x: 512, y: tileRect.maxY),
            end: CGPoint(x: 512, y: tileRect.minY),
            options: []
        )
    }

    // Subtle radial emerald glow behind the centerpiece.
    let glowColors = [
        CGColor(red: 0.13, green: 0.84, blue: 0.56, alpha: 0.26),
        CGColor(red: 0.08, green: 0.65, blue: 0.48, alpha: 0.10),
        CGColor(red: 0.05, green: 0.30, blue: 0.25, alpha: 0.0)
    ] as CFArray
    if let glowGradient = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.45, 1.0]) {
        ctx.drawRadialGradient(
            glowGradient,
            startCenter: CGPoint(x: 512, y: 520),
            startRadius: 20,
            endCenter: CGPoint(x: 512, y: 512),
            endRadius: 410,
            options: []
        )
    }

    // Subtle top glossy sheen for native macOS depth.
    let sheenColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.11),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let sheenGradient = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            sheenGradient,
            start: CGPoint(x: 512, y: tileRect.maxY),
            end: CGPoint(x: 512, y: tileRect.maxY - 260),
            options: []
        )
    }

    // 3. Power gauge ring (270-degree open track + active emerald/cyan arc).
    let center = CGPoint(x: 512, y: 512)
    let ringRadius: CGFloat = 276
    let ringWidth: CGFloat = pixelSize <= 32 ? 64 : 52

    // Start at 225 deg (bottom-left) clockwise to -45 deg (bottom-right) = 270 deg gauge arc.
    let startAngle = CGFloat.pi * 1.25  // 225° (bottom-left)
    let endAngle = -CGFloat.pi * 0.25   // -45° (bottom-right)
    let activeEndAngle = CGFloat.pi * 0.02 // ~78% filled gauge

    // Gauge background arc (open at bottom like a speedometer/wattmeter)
    ctx.saveGState()
    ctx.addArc(center: center, radius: ringRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
    ctx.setLineCap(.round)
    ctx.setLineWidth(ringWidth)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.12))
    ctx.strokePath()
    ctx.restoreGState()

    // Glowing active arc with gradient stroke
    ctx.saveGState()
    let arcPath = CGMutablePath()
    arcPath.addArc(center: center, radius: ringRadius, startAngle: startAngle, endAngle: activeEndAngle, clockwise: true)
    let strokedArc = arcPath.copy(strokingWithWidth: ringWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)

    ctx.saveGState()
    ctx.setShadow(
        offset: .zero,
        blur: 28,
        color: CGColor(red: 0.16, green: 0.90, blue: 0.58, alpha: 0.55)
    )
    ctx.addPath(strokedArc)
    ctx.setFillColor(CGColor(red: 0.15, green: 0.85, blue: 0.55, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(strokedArc)
    ctx.clip()
    let arcColors = [
        CGColor(red: 0.06, green: 0.72, blue: 0.51, alpha: 1.0), // Emerald
        CGColor(red: 0.20, green: 0.88, blue: 0.63, alpha: 1.0), // Bright Mint
        CGColor(red: 0.38, green: 0.95, blue: 0.84, alpha: 1.0)  // Electric Cyan-Mint
    ] as CFArray
    if let arcGradient = CGGradient(colorsSpace: colorSpace, colors: arcColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            arcGradient,
            start: CGPoint(x: 240, y: 310),
            end: CGPoint(x: 790, y: 720),
            options: []
        )
    }
    ctx.restoreGState()

    // 4. Crisp Lightning Bolt centerpiece
    let boltPath = CGMutablePath()
    boltPath.move(to: CGPoint(x: 554, y: 718))
    boltPath.addLine(to: CGPoint(x: 382, y: 494))
    boltPath.addLine(to: CGPoint(x: 492, y: 494))
    boltPath.addLine(to: CGPoint(x: 454, y: 306))
    boltPath.addLine(to: CGPoint(x: 644, y: 534))
    boltPath.addLine(to: CGPoint(x: 530, y: 534))
    boltPath.closeSubpath()

    // Soft emerald bloom behind bolt
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -6),
        blur: 26,
        color: CGColor(red: 0.25, green: 0.95, blue: 0.65, alpha: 0.55)
    )
    ctx.addPath(boltPath)
    ctx.setFillColor(CGColor(red: 0.40, green: 0.96, blue: 0.72, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Luminous gradient fill for bolt
    ctx.saveGState()
    ctx.addPath(boltPath)
    ctx.clip()
    let boltColors = [
        CGColor(red: 0.95, green: 1.00, blue: 0.97, alpha: 1.0), // Crisp highlight white-mint
        CGColor(red: 0.52, green: 0.96, blue: 0.76, alpha: 1.0), // Electric mint
        CGColor(red: 0.16, green: 0.82, blue: 0.55, alpha: 1.0)  // Rich emerald base
    ] as CFArray
    if let boltGradient = CGGradient(colorsSpace: colorSpace, colors: boltColors, locations: [0.0, 0.45, 1.0]) {
        ctx.drawLinearGradient(
            boltGradient,
            start: CGPoint(x: 512, y: 720),
            end: CGPoint(x: 512, y: 306),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle specular stroke on the bolt
    ctx.saveGState()
    ctx.addPath(boltPath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.35))
    ctx.setLineWidth(5)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Crisp inner rim border around tile
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16))
    ctx.setLineWidth(6)
    ctx.strokePath()

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    let pointSize = pixelSize / scaleFactor
    rep.size = NSSize(width: pointSize, height: pointSize)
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

// Also export a preview PNG if requested via --preview <path>
if let previewIdx = CommandLine.arguments.firstIndex(of: "--preview"),
   previewIdx + 1 < CommandLine.arguments.count {
    let previewURL = URL(fileURLWithPath: CommandLine.arguments[previewIdx + 1])
    if let data = renderIcon(pixelSize: 512, scaleFactor: 1) {
        try data.write(to: previewURL)
    }
}

print("Generated \(outputICNS.path) (\(icnsData.count) bytes)")
