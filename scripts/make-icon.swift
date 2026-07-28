#!/usr/bin/env swift
//
// Generates the macOS app icon as a set of PNGs into an .iconset directory.
//
// The icon *is* the app's signature element: the session ring gauge. Its arc
// sweeps through the app's own severity scale — emerald (plenty left) → amber
// (warming up) → coral (near the cap) — so the icon's color literally encodes
// what the app measures. It sits on a warm charcoal tile (not flat black), with
// the arc filled to a plausible mid-session value.
//
// Drawn with CoreGraphics so it renders headless and stays crisp at every size.
//
// Usage: swift make-icon.swift <output.iconset dir>

import CoreGraphics
import Foundation
import ImageIO

// MARK: - Color helpers

typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)

func hex(_ v: UInt32) -> RGB {
    (CGFloat((v >> 16) & 0xFF) / 255,
     CGFloat((v >> 8) & 0xFF) / 255,
     CGFloat(v & 0xFF) / 255)
}

func lerp(_ a: RGB, _ b: RGB, _ t: CGFloat) -> RGB {
    (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
}

// The severity scale, as three stops at 0.0 / 0.5 / 1.0 of the ring.
let sevLow  = hex(0x34D399)   // emerald  — plenty of session left
let sevMid  = hex(0xF5B33C)   // amber    — warming up
let sevHigh = hex(0xEF6C4D)   // coral    — near the cap (Claude-ish)

/// Color at fraction `f` (0…1) around the ring.
func severity(_ f: CGFloat) -> RGB {
    if f <= 0.5 { return lerp(sevLow, sevMid, f / 0.5) }
    return lerp(sevMid, sevHigh, (f - 0.5) / 0.5)
}

func cg(_ ctx: CGContext, fill c: RGB, alpha: CGFloat = 1) {
    ctx.setFillColor(CGColor(red: c.r, green: c.g, blue: c.b, alpha: alpha))
}
func cg(_ ctx: CGContext, stroke c: RGB, alpha: CGFloat = 1) {
    ctx.setStrokeColor(CGColor(red: c.r, green: c.g, blue: c.b, alpha: alpha))
}

// MARK: - Drawing

/// Draw the icon at `S` × `S` pixels into `ctx` (origin bottom-left, y-up).
func draw(_ ctx: CGContext, _ S: CGFloat) {
    let cx = S * 0.5, cy = S * 0.5

    // --- Tile (rounded-rect "squircle"), following Apple's icon grid ---
    let inset = S * 0.0977
    let tile = CGRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2)
    let cr = tile.width * 0.225
    let tilePath = CGPath(roundedRect: tile, cornerWidth: cr, cornerHeight: cr, transform: nil)

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    // Vertical charcoal gradient — warm, not flat black.
    let top = hex(0x2B2533), bot = hex(0x16121D)
    let space = CGColorSpaceCreateDeviceRGB()
    let bgGrad = CGGradient(colorsSpace: space, colors: [
        CGColor(red: top.r, green: top.g, blue: top.b, alpha: 1),
        CGColor(red: bot.r, green: bot.g, blue: bot.b, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bgGrad,
                           start: CGPoint(x: cx, y: tile.maxY),
                           end: CGPoint(x: cx, y: tile.minY),
                           options: [])

    // Soft sheen high on the tile for a little material depth.
    let sheen = CGGradient(colorsSpace: space, colors: [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.10),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0),
    ] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(sheen,
                           startCenter: CGPoint(x: cx, y: cy + S * 0.24), startRadius: 0,
                           endCenter: CGPoint(x: cx, y: cy + S * 0.24), endRadius: S * 0.55,
                           options: [])
    ctx.restoreGState()

    // Hairline inner edge to define the tile against dark backgrounds.
    ctx.addPath(tilePath)
    cg(ctx, stroke: (1, 1, 1), alpha: 0.06)
    ctx.setLineWidth(max(1, S * 0.004))
    ctx.strokePath()

    // --- Ring geometry ---
    let rc = S * 0.255          // centerline radius
    let lw = S * 0.084          // ring thickness
    let center = CGPoint(x: cx, y: cy)
    let progress: CGFloat = 0.72

    // Unfilled track — full circle, faint.
    ctx.addArc(center: center, radius: rc, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    cg(ctx, stroke: (1, 1, 1), alpha: 0.07)
    ctx.setLineWidth(lw)
    ctx.setLineCap(.round)
    ctx.strokePath()

    // Filled arc: many butt-capped segments, each colored by its position, so
    // the stroke reads as one smooth angular gradient through the severity scale.
    let startDeg: CGFloat = 90                     // 12 o'clock
    let sweep = 360 * progress
    let n = 220
    ctx.setLineCap(.butt)
    ctx.setLineWidth(lw)
    for i in 0..<n {
        let f0 = CGFloat(i) / CGFloat(n)
        let f1 = CGFloat(i + 1) / CGFloat(n)
        let a0 = (startDeg - sweep * f0) * .pi / 180
        let a1 = (startDeg - sweep * f1 - 0.6) * .pi / 180   // slight overlap hides seams
        let c = severity((f0 + f1) * 0.5 * progress)
        ctx.addArc(center: center, radius: rc, startAngle: a0, endAngle: a1, clockwise: true)
        cg(ctx, stroke: c)
        ctx.strokePath()
    }

    // Rounded ends: emerald dot at the start (top), coral cap at the leading tip.
    func dot(atDeg deg: CGFloat, radius: CGFloat, color: RGB, alpha: CGFloat = 1) {
        let a = deg * .pi / 180
        let p = CGPoint(x: center.x + rc * cos(a), y: center.y + rc * sin(a))
        cg(ctx, fill: color, alpha: alpha)
        ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
    }
    let tipDeg = startDeg - sweep
    dot(atDeg: startDeg, radius: lw * 0.5, color: severity(0))

    // Tip: clean rounded cap with a small bright core — the "live" leading edge.
    let tipColor = severity(progress)
    dot(atDeg: tipDeg, radius: lw * 0.5, color: tipColor)
    dot(atDeg: tipDeg, radius: lw * 0.15, color: (1, 1, 1), alpha: 0.85)
}

// MARK: - Output

func writePNG(_ ctx: CGContext, to url: URL) {
    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { fatalError("Failed to encode \(url.lastPathComponent)") }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

func render(size px: Int, to url: URL) {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fatalError("Could not create context at \(px)px") }
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high
    draw(ctx, CGFloat(px))
    writePNG(ctx, to: url)
}

// Canonical .iconset filenames → pixel size.
let variants: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.iconset dir>\n".utf8))
    exit(2)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

for (name, px) in variants {
    render(size: px, to: outDir.appendingPathComponent(name))
}
print("Wrote \(variants.count) PNGs to \(outDir.path)")
