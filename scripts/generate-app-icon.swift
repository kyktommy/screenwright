#!/usr/bin/env swift
// Generates Screenwright app icon at all required macOS sizes.
// Design: A viewfinder/screen frame with a red record dot — clean, minimal.
// Run: swift scripts/generate-app-icon.swift

import AppKit
import CoreGraphics

func renderIcon(size: Int) -> NSImage {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s))
    image.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // --- Background: smooth dark-to-indigo gradient ---
    let bg0 = CGColor(colorSpace: cs, components: [0.08, 0.08, 0.14, 1])!
    let bg1 = CGColor(colorSpace: cs, components: [0.14, 0.10, 0.26, 1])!
    if let g = CGGradient(colorsSpace: cs, colors: [bg0, bg1] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }

    // --- Viewfinder bracket corners (screenshot) ---
    // Four L-shaped corners that suggest a screen selection / viewfinder
    let accent = CGColor(colorSpace: cs, components: [0.40, 0.65, 1.0, 1.0])!
    let lw = s * 0.035                // line width
    let margin = s * 0.20             // distance from icon edge
    let armLen = s * 0.18             // length of each arm
    let cr = s * 0.03                 // tiny corner rounding on arms

    ctx.setStrokeColor(accent)
    ctx.setLineWidth(lw)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Helper: draw one L-bracket
    func bracket(corner: CGPoint, dx: CGFloat, dy: CGFloat) {
        ctx.move(to: CGPoint(x: corner.x + dx * armLen, y: corner.y))
        ctx.addLine(to: CGPoint(x: corner.x + dx * cr, y: corner.y))
        ctx.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * cr))
        ctx.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * armLen))
        ctx.strokePath()
    }

    // Note: CG origin is bottom-left
    let left   = margin
    let right  = s - margin
    let bottom = margin
    let top    = s - margin

    bracket(corner: CGPoint(x: left,  y: top),    dx:  1, dy: -1)  // top-left
    bracket(corner: CGPoint(x: right, y: top),    dx: -1, dy: -1)  // top-right
    bracket(corner: CGPoint(x: left,  y: bottom), dx:  1, dy:  1)  // bottom-left
    bracket(corner: CGPoint(x: right, y: bottom), dx: -1, dy:  1)  // bottom-right

    // --- Red record dot (video recording) — center ---
    let dotR = s * 0.10
    let cx = s * 0.5
    let cy = s * 0.5

    // Subtle glow behind dot
    let glowR = dotR * 2.2
    let glowColor = CGColor(colorSpace: cs, components: [1.0, 0.20, 0.20, 0.25])!
    ctx.setFillColor(glowColor)
    ctx.fillEllipse(in: CGRect(x: cx - glowR, y: cy - glowR, width: glowR * 2, height: glowR * 2))

    // Solid red dot
    let red = CGColor(colorSpace: cs, components: [1.0, 0.25, 0.25, 1.0])!
    ctx.setFillColor(red)
    ctx.fillEllipse(in: CGRect(x: cx - dotR, y: cy - dotR, width: dotR * 2, height: dotR * 2))

    // Small white shine highlight on dot
    let shineR = dotR * 0.30
    let shineX = cx - dotR * 0.30
    let shineY = cy + dotR * 0.30
    let shine = CGColor(colorSpace: cs, components: [1, 1, 1, 0.45])!
    ctx.setFillColor(shine)
    ctx.fillEllipse(in: CGRect(x: shineX - shineR, y: shineY - shineR, width: shineR * 2, height: shineR * 2))

    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, to path: String) {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("Failed: \(path)"); return
    }
    try! png.write(to: URL(fileURLWithPath: path))
    print("Saved: \(path)")
}

let sizes = [16, 32, 64, 128, 256, 512, 1024]
let dir = "screenwright/Assets.xcassets/AppIcon.appiconset"
for size in sizes {
    savePNG(renderIcon(size: size), to: "\(dir)/icon_\(size)x\(size).png")
}
print("Done.")
