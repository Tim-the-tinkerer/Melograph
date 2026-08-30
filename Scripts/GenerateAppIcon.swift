#!/usr/bin/env swift
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

func renderIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let margin = s * 0.06
    let corner = s * 0.22
    let rect = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    let colors = [
        CGColor(srgbRed: 0.04, green: 0.10, blue: 0.12, alpha: 1),
        CGColor(srgbRed: 0.06, green: 0.22, blue: 0.24, alpha: 1),
        CGColor(srgbRed: 0.03, green: 0.08, blue: 0.10, alpha: 1),
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 0.45, 1]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            options: []
        )
    }

    if let highlight = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(srgbRed: 0.35, green: 0.92, blue: 0.84, alpha: 0.22),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
        ] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawLinearGradient(
            highlight,
            start: CGPoint(x: rect.midX, y: rect.maxY),
            end: CGPoint(x: rect.midX, y: rect.midY),
            options: []
        )
    }

    drawWave(in: ctx, size: s, bounds: rect)
    if size >= 32 {
        drawNotes(in: ctx, size: s, bounds: rect)
    }
    drawKeys(in: ctx, size: s, bounds: rect)
    ctx.restoreGState()

    ctx.setStrokeColor(CGColor(srgbRed: 0.40, green: 0.90, blue: 0.82, alpha: 0.55))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.addPath(path)
    ctx.strokePath()

    return ctx.makeImage()
}

func drawWave(in ctx: CGContext, size s: CGFloat, bounds: CGRect) {
    let y = bounds.minY + bounds.height * 0.62
    ctx.setStrokeColor(CGColor(srgbRed: 0.35, green: 0.92, blue: 0.84, alpha: 0.9))
    ctx.setLineWidth(max(1.2, s * 0.018))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let path = CGMutablePath()
    let left = bounds.minX + bounds.width * 0.12
    let right = bounds.maxX - bounds.width * 0.12
    let steps = 48
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let x = left + (right - left) * t
        let env = sin(t * .pi)
        let w = sin(t * .pi * 7.5) * bounds.height * 0.10 * env
        let p = CGPoint(x: x, y: y + w)
        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    ctx.addPath(path)
    ctx.strokePath()
}

func drawNotes(in ctx: CGContext, size s: CGFloat, bounds: CGRect) {
    let notes: [(CGFloat, CGFloat, CGFloat)] = [
        (0.22, 0.70, 0.18),
        (0.38, 0.78, 0.12),
        (0.52, 0.66, 0.22),
        (0.66, 0.74, 0.16),
        (0.78, 0.60, 0.20),
    ]
    for (fx, fy, fh) in notes {
        let w = bounds.width * 0.07
        let h = bounds.height * fh
        let x = bounds.minX + bounds.width * fx
        let y = bounds.minY + bounds.height * fy
        let r = CGRect(x: x, y: y, width: w, height: h)
        let path = CGPath(roundedRect: r, cornerWidth: s * 0.02, cornerHeight: s * 0.02, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.78, blue: 0.32, alpha: 0.92))
        ctx.addPath(path)
        ctx.fillPath()
    }
}

func drawKeys(in ctx: CGContext, size s: CGFloat, bounds: CGRect) {
    let keyCount = s >= 128 ? 7 : (s >= 32 ? 5 : 4)
    let insetX = bounds.width * 0.16
    let keyTop = bounds.minY + bounds.height * 0.14
    let keyHeight = bounds.height * 0.28
    let totalW = bounds.width - insetX * 2
    let gap = max(1, s * 0.008)
    let whiteW = (totalW - gap * CGFloat(keyCount - 1)) / CGFloat(keyCount)
    let originX = bounds.minX + insetX

    for i in 0..<keyCount {
        let x = originX + CGFloat(i) * (whiteW + gap)
        let lit = i == (keyCount == 7 ? 3 : 2)
        let white = CGRect(x: x, y: keyTop, width: whiteW, height: keyHeight)
        let path = CGPath(roundedRect: white, cornerWidth: s * 0.016, cornerHeight: s * 0.016, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let cols: [CGColor] = lit
            ? [
                CGColor(srgbRed: 0.45, green: 0.96, blue: 0.88, alpha: 1),
                CGColor(srgbRed: 0.18, green: 0.72, blue: 0.68, alpha: 1),
            ]
            : [
                CGColor(srgbRed: 0.96, green: 0.98, blue: 0.97, alpha: 1),
                CGColor(srgbRed: 0.80, green: 0.86, blue: 0.84, alpha: 1),
            ]
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cols as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: x, y: keyTop + keyHeight), end: CGPoint(x: x, y: keyTop), options: [])
        }
        ctx.restoreGState()
    }

    if s >= 32 {
        let blacks: [Int] = keyCount >= 7 ? [0, 1, 3, 4, 5] : (keyCount >= 5 ? [0, 1, 3] : [0, 2])
        let blackW = whiteW * 0.58
        let blackH = keyHeight * 0.62
        for i in blacks {
            let x = originX + CGFloat(i + 1) * (whiteW + gap) - blackW / 2 - gap / 2
            let y = keyTop + keyHeight - blackH
            let br = CGRect(x: x, y: y, width: blackW, height: blackH)
            let path = CGPath(roundedRect: br, cornerWidth: s * 0.01, cornerHeight: s * 0.01, transform: nil)
            ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.08, blue: 0.09, alpha: 1))
            ctx.addPath(path)
            ctx.fillPath()
        }
    }
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let assets = root.appendingPathComponent("Assets")
let iconset = assets.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

for (size, name) in sizes {
    guard let image = renderIcon(size: size) else {
        fputs("Failed to render \(size)px\n", stderr)
        exit(1)
    }
    let url = iconset.appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fputs("Failed to write \(name)\n", stderr)
        exit(1)
    }
}

if let master = renderIcon(size: 1024) {
    let url = assets.appendingPathComponent("AppIcon-1024.png")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, master, nil)
    CGImageDestinationFinalize(dest)
}

let icns = assets.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    fputs("iconutil failed\n", stderr)
    exit(1)
}

print("Wrote \(icns.path)")
