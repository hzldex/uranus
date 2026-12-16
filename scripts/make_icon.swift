#!/usr/bin/env swift
import AppKit
import CoreGraphics

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make_icon.swift <output_icns_path>\n", stderr)
    exit(1)
}

let outputIcnsPath = CommandLine.arguments[1]
let icnsEntries: [(osType: String, px: Int)] = [
    ("icp4", 16),
    ("ic11", 32),
    ("icp5", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

func renderIcon(px: Int) -> Data? {
    let size = CGFloat(px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Clean 3-color Alabaster Porcelain + Sovereign Indigo + Carbon Ink
    let mistTop = CGColor(red: 252/255, green: 252/255, blue: 254/255, alpha: 1.0)
    let mistBottom = CGColor(red: 238/255, green: 240/255, blue: 249/255, alpha: 1.0)
    let iceCyan = CGColor(red: 94/255, green: 106/255, blue: 210/255, alpha: 1.0)
    let slate = CGColor(red: 24/255, green: 24/255, blue: 27/255, alpha: 1.0)

    // macOS standard icon inset & rounded squircle
    let inset = size * 0.085
    let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Bright pearl-mist background gradient
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: [mistTop, mistBottom] as CFArray, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: size * 0.5, y: size),
            end: CGPoint(x: size * 0.5, y: 0),
            options: []
        )
    }

    // Soft atmospheric radial glacial halo behind planet
    let center = CGPoint(x: size * 0.5, y: size * 0.5)
    let haloColors = [
        iceCyan.copy(alpha: 0.22)!,
        iceCyan.copy(alpha: 0.07)!,
        iceCyan.copy(alpha: 0.0)!
    ] as CFArray
    if let halo = CGGradient(colorsSpace: colorSpace, colors: haloColors, locations: [0.0, 0.5, 1.0]) {
        ctx.drawRadialGradient(
            halo,
            startCenter: CGPoint(x: size * 0.5, y: size * 0.52),
            startRadius: 0,
            endCenter: CGPoint(x: size * 0.5, y: size * 0.5),
            endRadius: size * 0.44,
            options: []
        )
    }

    // Ring geometry
    let ringRx = size * 0.315
    let ringRy = size * 0.102
    let tilt: CGFloat = .pi * 0.32
    let planetR = size * 0.175

    func ringPoint(_ angle: CGFloat) -> CGPoint {
        let x0 = cos(angle) * ringRx
        let y0 = sin(angle) * ringRy
        let xr = x0 * cos(tilt) - y0 * sin(tilt)
        let yr = x0 * sin(tilt) + y0 * cos(tilt)
        return CGPoint(x: center.x + xr, y: center.y + yr)
    }

    // Full subtle ring behind planet
    let backRing = CGMutablePath()
    for i in 0...96 {
        let a = (CGFloat(i) / 96.0) * CGFloat.pi * 2.0
        let p = ringPoint(a)
        if i == 0 { backRing.move(to: p) } else { backRing.addLine(to: p) }
    }
    backRing.closeSubpath()
    ctx.addPath(backRing)
    ctx.setStrokeColor(iceCyan.copy(alpha: 0.42)!)
    ctx.setLineWidth(max(1.0, size * 0.025))
    ctx.strokePath()

    // Planet sphere with luminous soft glacial lighting
    let planetRect = CGRect(x: center.x - planetR, y: center.y - planetR, width: planetR * 2, height: planetR * 2)
    ctx.saveGState()
    ctx.addEllipse(in: planetRect)
    ctx.clip()

    let sphereColors = [
        mistTop,
        iceCyan.copy(alpha: 0.78)!,
        slate.copy(alpha: 0.72)!
    ] as CFArray
    if let sphereGrad = CGGradient(colorsSpace: colorSpace, colors: sphereColors, locations: [0.0, 0.48, 1.0]) {
        ctx.drawRadialGradient(
            sphereGrad,
            startCenter: CGPoint(x: center.x - planetR * 0.35, y: center.y + planetR * 0.35),
            startRadius: 0,
            endCenter: CGPoint(x: center.x + planetR * 0.16, y: center.y - planetR * 0.16),
            endRadius: planetR * 1.24,
            options: [.drawsAfterEndLocation]
        )
    }
    ctx.restoreGState()

    // Crisp planetary rim stroke
    ctx.addEllipse(in: planetRect)
    ctx.setStrokeColor(iceCyan.copy(alpha: 0.85)!)
    ctx.setLineWidth(max(0.8, size * 0.012))
    ctx.strokePath()

    // Front ring half sweeping smoothly across the planet
    let frontRing = CGMutablePath()
    for i in 0...64 {
        let a = -0.06 + (CGFloat(i) / 64.0) * (CGFloat.pi + 0.12)
        let p = ringPoint(a)
        if i == 0 { frontRing.move(to: p) } else { frontRing.addLine(to: p) }
    }
    ctx.addPath(frontRing)
    ctx.setStrokeColor(iceCyan)
    ctx.setLineWidth(max(1.2, size * 0.026))
    ctx.setLineCap(.round)
    ctx.strokePath()

    // Orbiting moon in deep slate
    let moonPos = ringPoint(0.55)
    let moonR = max(1.0, size * 0.025)
    ctx.setFillColor(slate.copy(alpha: 0.85)!)
    ctx.fillEllipse(in: CGRect(x: moonPos.x - moonR, y: moonPos.y - moonR, width: moonR * 2, height: moonR * 2))

    ctx.restoreGState()

    // Outer subtle slate hairline border
    ctx.addPath(cardPath)
    ctx.setStrokeColor(slate.copy(alpha: 0.12)!)
    ctx.setLineWidth(max(1.0, size * 0.008))
    ctx.strokePath()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])
}

var chunks = Data()
var cache: [Int: Data] = [:]

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

for entry in icnsEntries {
    let pngData: Data
    if let cached = cache[entry.px] {
        pngData = cached
    } else if let rendered = renderIcon(px: entry.px) {
        cache[entry.px] = rendered
        pngData = rendered
    } else {
        continue
    }
    chunks.append(contentsOf: entry.osType.utf8)
    appendUInt32BE(&chunks, UInt32(8 + pngData.count))
    chunks.append(pngData)
}

var icnsData = Data()
icnsData.append(contentsOf: "icns".utf8)
appendUInt32BE(&icnsData, UInt32(8 + chunks.count))
icnsData.append(chunks)

let destURL = URL(fileURLWithPath: outputIcnsPath)
try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icnsData.write(to: destURL)
print("Generated AppIcon.icns (\(icnsData.count) bytes) at \(outputIcnsPath)")
