#!/usr/bin/env swift
// Generates Screenwright app icon at all required macOS sizes.
// Design: "K1" text centered, film strip frame around content, red record dot.
// Run: swift scripts/generate-app-icon.swift

import AppKit
import CoreGraphics
import CoreText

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

    // --- Viewfinder bracket corners (3 corners, skip top-right) ---
    let accent = CGColor(colorSpace: cs, components: [0.40, 0.65, 1.0, 1.0])!
    let lw = s * 0.035
    let margin = s * 0.12
    let armLen = s * 0.22

    ctx.setStrokeColor(accent)
    ctx.setLineWidth(lw)
    ctx.setLineCap(.square)
    ctx.setLineJoin(.miter)

    func bracket(corner: CGPoint, dx: CGFloat, dy: CGFloat) {
        ctx.move(to: CGPoint(x: corner.x + dx * armLen, y: corner.y))
        ctx.addLine(to: CGPoint(x: corner.x, y: corner.y))
        ctx.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * armLen))
        ctx.strokePath()
    }

    let left   = margin
    let right  = s - margin
    let bottom = margin
    let top    = s - margin

    // 3 brackets — skip top-right
    bracket(corner: CGPoint(x: left,  y: top),    dx:  1, dy: -1)
    bracket(corner: CGPoint(x: left,  y: bottom), dx:  1, dy:  1)
    bracket(corner: CGPoint(x: right, y: bottom), dx: -1, dy:  1)

    // --- Measure K1 text for positioning ---
    let fontSize = s * 0.42
    let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.white,
    ]
    let attrStr = NSAttributedString(string: "K1", attributes: attrs)
    let textSize = attrStr.size()
    let textX = (s - textSize.width) / 2 - s * 0.02
    let textY = (s - textSize.height) / 2 - s * 0.08

    // --- Recording icon (drawn BEFORE text, so text is on top) ---
    let ringLw = s * 0.025
    let recR = s * 0.135
    let ringR = s * 0.195
    let recX = right - ringR - s * 0.04
    let recY = (s - textSize.height) / 2 - s * 0.04 + textSize.height - ringR * 0.15 - s * 0.04

    // Outer ring (accent blue)
    ctx.setStrokeColor(accent)
    ctx.setLineWidth(ringLw)
    ctx.strokeEllipse(in: CGRect(x: recX - ringR, y: recY - ringR, width: ringR * 2, height: ringR * 2))

    // Glow
    let glowR = recR * 2.0
    let glowColor = CGColor(colorSpace: cs, components: [1.0, 0.20, 0.20, 0.25])!
    ctx.setFillColor(glowColor)
    ctx.fillEllipse(in: CGRect(x: recX - glowR, y: recY - glowR, width: glowR * 2, height: glowR * 2))

    // Inner red dot
    let red = CGColor(colorSpace: cs, components: [1.0, 0.25, 0.25, 1.0])!
    ctx.setFillColor(red)
    ctx.fillEllipse(in: CGRect(x: recX - recR, y: recY - recR, width: recR * 2, height: recR * 2))

    // --- Draw K1 text (on top of recording icon) ---
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.current = nsCtx
    attrStr.draw(at: NSPoint(x: textX, y: textY))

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
