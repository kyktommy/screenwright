#!/usr/bin/env swift
// Generates a template menu bar icon (18x18 @1x, 36x36 @2x).
// K1 text smaller, dot smaller, viewfinder brackets fill the space.

import AppKit
import CoreGraphics
import CoreText

func renderMenuBarIcon(size: Int) -> NSImage {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s))
    image.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    let black = CGColor(gray: 0, alpha: 1)

    // --- Viewfinder bracket corners (fill the icon) ---
    let lw: CGFloat = 1.0
    let margin = s * 0.24
    let armLen = s * 0.22
    let cr = s * 0.03

    ctx.setStrokeColor(black)
    ctx.setLineWidth(lw)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    func bracket(corner: CGPoint, dx: CGFloat, dy: CGFloat) {
        ctx.move(to: CGPoint(x: corner.x + dx * armLen, y: corner.y))
        ctx.addLine(to: CGPoint(x: corner.x + dx * cr, y: corner.y))
        ctx.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * cr))
        ctx.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * armLen))
        ctx.strokePath()
    }

    let left   = margin
    let right  = s - margin
    let bottom = margin
    let top    = s - margin

    // Only 3 brackets — skip top-right corner
    bracket(corner: CGPoint(x: left,  y: top),    dx:  1, dy: -1)
    bracket(corner: CGPoint(x: left,  y: bottom), dx:  1, dy:  1)
    bracket(corner: CGPoint(x: right, y: bottom), dx: -1, dy:  1)

    // --- Recording icon (top-right): filled circle + ring ---
    let recR = s * 0.10                // inner filled dot
    let ringR = s * 0.15               // outer ring radius
    let ringLw = s * 0.025             // ring stroke width
    let recX = s * 0.65
    let recY = s * 0.65

    // Outer ring
    ctx.setStrokeColor(black)
    ctx.setLineWidth(ringLw)
    ctx.strokeEllipse(in: CGRect(x: recX - ringR, y: recY - ringR, width: ringR * 2, height: ringR * 2))

    // Inner filled circle
    ctx.setFillColor(black)
    ctx.fillEllipse(in: CGRect(x: recX - recR, y: recY - recR, width: recR * 2, height: recR * 2))

    // --- "K1" text overlapping rec icon with transparent gap ---
    let fontSize = s * 0.27
    let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.black,
    ]
    let attrStr = NSAttributedString(string: "K1", attributes: attrs)
    let textSize = attrStr.size()
    let textX = (s - textSize.width) / 2 - s * 0.04
    let textY = (s - textSize.height) / 2 - s * 0.04

    // Build text glyph path using CoreText
    let ctFont = CTFontCreateWithName(".AppleSystemUIFontHeavy" as CFString, fontSize, nil)
    let glyphs: [CGGlyph] = Array("K1").map { ch in
        var g: CGGlyph = 0
        var u = ch.utf16.first!
        CTFontGetGlyphsForCharacters(ctFont, &u, &g, 1)
        return g
    }
    var positions = [CGPoint]()
    var xOff: CGFloat = 0
    for g in glyphs {
        positions.append(CGPoint(x: xOff, y: 0))
        var advance = CGSize.zero
        var glyph = g
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyph, &advance, 1)
        xOff += advance.width
    }

    // Create combined glyph path
    let textPath = CGMutablePath()
    for (i, g) in glyphs.enumerated() {
        var glyph = g
        if let glyphPath = CTFontCreatePathForGlyph(ctFont, glyph, nil) {
            var t = CGAffineTransform(translationX: textX + positions[i].x, y: textY + fontSize * 0.18)
            textPath.addPath(glyphPath, transform: t)
        }
    }

    // Clear shaped gap around text outline (stroke the path with clear)
    let gap = s * 0.03
    ctx.setBlendMode(.clear)
    ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
    ctx.setLineWidth(gap * 2)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.addPath(textPath)
    ctx.strokePath()
    ctx.setBlendMode(.normal)

    // Fill the text glyphs
    ctx.setFillColor(black)
    ctx.addPath(textPath)
    ctx.fillPath()

    image.unlockFocus()
    image.isTemplate = true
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

let dir = "screenwright/Assets.xcassets/MenuBarIcon.imageset"
savePNG(renderMenuBarIcon(size: 18), to: "\(dir)/menubar_18.png")
savePNG(renderMenuBarIcon(size: 36), to: "\(dir)/menubar_36.png")
print("Done.")
