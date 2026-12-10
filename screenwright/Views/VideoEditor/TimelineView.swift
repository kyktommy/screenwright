import SwiftUI
import AVFoundation

struct TimelineView: View {
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    @Binding var currentTime: Double
    /// True while the playhead is being dragged — the ruler above shows the tooltip
    @Binding var isScrubbing: Bool
    let duration: Double
    let thumbnails: [CGImage?]
    let onSeek: (Double) -> Void

    @State private var dragMode: TimelineDragMode = .none
    @State private var dragInitialValue: Double = 0

    static let stripHeight: CGFloat = 56

    private enum TimelineDragMode {
        case none, playhead, trimLeft, trimRight
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            Canvas { context, size in
                let dur = max(duration, 0.001)

                // 1. Thumbnail strip
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(.controlBackgroundColor)))
                if let first = thumbnails.lazy.compactMap({ $0 }).first, first.height > 0, first.width > 0 {
                    // Filmstrip: tiles keep the video's aspect ratio (never stretched to fit);
                    // each tile shows the frame nearest its own time, the last one clips at the edge.
                    let tw = h * CGFloat(first.width) / CGFloat(first.height)
                    let last = thumbnails.count - 1
                    for i in 0..<Int((w / tw).rounded(.up)) {
                        let x = CGFloat(i) * tw
                        let frac = min((x + tw / 2) / w, 1)
                        guard let thumb = thumbnails[Int((frac * CGFloat(last)).rounded())] else { continue }
                        context.draw(Image(decorative: thumb, scale: 1.0), in: CGRect(x: x, y: 0, width: tw, height: h))
                    }
                }

                // 2. Rounded clip mask (draw filled rounded rect border later)
                let fullRect = CGRect(origin: .zero, size: size)

                // 3. Trimmed-out regions (darkened)
                if trimStart > 0 {
                    let leftW = CGFloat(trimStart / dur) * w
                    context.fill(Path(CGRect(x: 0, y: 0, width: leftW, height: h)), with: .color(.black.opacity(0.55)))
                }
                if trimEnd < duration {
                    let rightX = CGFloat(trimEnd / dur) * w
                    context.fill(Path(CGRect(x: rightX, y: 0, width: w - rightX, height: h)), with: .color(.black.opacity(0.55)))
                }

                // 4. Active region border
                let activeX = CGFloat(trimStart / dur) * w
                let activeW = CGFloat((trimEnd - trimStart) / dur) * w
                let activeRect = CGRect(x: activeX, y: 0, width: activeW, height: h)
                context.stroke(Path(roundedRect: activeRect, cornerRadius: 6), with: .color(.accentColor), lineWidth: 2)

                // 5. Trim handles (clamped inward so they stay fully visible at 0/duration)
                for side in [0, 1] {
                    let tx = min(max(side == 0 ? activeX : activeX + activeW, 4), w - 4)
                    let handleRect = CGRect(x: tx - 4, y: (h - 48) / 2, width: 8, height: 48)
                    context.fill(Path(roundedRect: handleRect, cornerRadius: 4), with: .color(.white))
                    // Grip lines
                    for j in 0..<3 {
                        let ly = handleRect.minY + 10 + CGFloat(j) * 13
                        let lineRect = CGRect(x: tx - 1, y: ly, width: 2, height: 10)
                        context.fill(Path(roundedRect: lineRect, cornerRadius: 1), with: .color(.gray.opacity(0.5)))
                    }
                }

                // 6. Playhead line (knob + scrub tooltip live in the ruler above)
                let phX = CGFloat(currentTime / dur) * w
                context.fill(Path(CGRect(x: phX - 1, y: 0, width: 2, height: h)), with: .color(.accentColor))
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let dur = max(duration, 0.001)
                        if dragMode == .none {
                            // Determine what was clicked (handle positions match the clamped drawing)
                            let x = value.startLocation.x
                            let trimLeftX = min(max(CGFloat(trimStart / dur) * w, 4), w - 4)
                            let trimRightX = min(max(CGFloat(trimEnd / dur) * w, 4), w - 4)
                            let phX = CGFloat(currentTime / dur) * w

                            let leftDist = abs(x - trimLeftX)
                            let rightDist = abs(x - trimRightX)
                            if value.startLocation.y < 12 && abs(x - phX) < 10 {
                                // Near the top, the playhead line wins even sitting on a trim handle
                                dragMode = .playhead
                            } else if min(leftDist, rightDist) < 16 {
                                if leftDist <= rightDist {
                                    dragMode = .trimLeft; dragInitialValue = trimStart
                                } else {
                                    dragMode = .trimRight; dragInitialValue = trimEnd
                                }
                            } else {
                                dragMode = .playhead
                            }
                        }

                        // Trim drags move by delta so the handle never jumps to the pointer
                        let delta = Double(value.translation.width / w) * dur
                        switch dragMode {
                        case .trimLeft:
                            trimStart = max(0, min(dragInitialValue + delta, trimEnd - 0.5))
                        case .trimRight:
                            trimEnd = min(duration, max(dragInitialValue + delta, trimStart + 0.5))
                        case .playhead:
                            let t = Double(value.location.x / w) * dur
                            let clamped = max(trimStart, min(trimEnd, t))
                            currentTime = clamped
                            onSeek(clamped)
                            isScrubbing = true
                        case .none: break
                        }
                    }
                    .onEnded { _ in
                        dragMode = .none
                        isScrubbing = false
                    }
            )
        }
        .frame(height: Self.stripHeight)
    }
}

// Keep these for any external usage
enum TrimSide { case left, right }

struct TrimHandleView: View {
    let side: TrimSide
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.white)
            .frame(width: 8, height: 48)
            .shadow(radius: 2)
    }
}

struct PlayheadView: View {
    let height: CGFloat
    var body: some View {
        VStack(spacing: 0) {
            Triangle().fill(Color.accentColor).frame(width: 12, height: 8)
            Rectangle().fill(Color.accentColor).frame(width: 2, height: height)
        }
    }
}

/// Downward-pointing triangle — playhead knob (also used by the time ruler)
struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.closeSubpath()
        }
    }
}
